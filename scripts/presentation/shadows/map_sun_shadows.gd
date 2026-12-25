extends Node
## Attach the blob hook before converting materials to live sun receivers and detach it
## after release. Receivers layer over that hook, which also covers missing sun shadows.

const Builder = preload("res://scripts/adapters/maps/sun_split_builder.gd")
const Cache = preload("res://scripts/adapters/maps/sun_split_cache.gd")
const Table = preload("res://scripts/domain/maps/sun_edge_table.gd")
const TableFile = preload("res://scripts/adapters/maps/sun_edge_table_file.gd")
const SunShadowPass = preload("res://scripts/presentation/shadows/sun_shadow_pass.gd")
const SunShadowShader = preload("res://scripts/presentation/shadows/sun_shadow_shader.gd")
const WorldSunShadows = preload("res://scripts/presentation/shadows/world_sun_shadows.gd")

const STATE_OFF := "off"
const STATE_NOT_ADMITTED := "not_admitted"
const STATE_CACHE := "cache"
const STATE_BUILDING := "building"
const STATE_STAGING := "staging"
const STATE_READY := "ready"
const STATE_WEAK_SUN := "weak_sun"
const STATE_FAILED := "failed"
const STATE_CANCELLED := "cancelled"
const POLL_INTERVAL := 0.25  # seconds between looks at a running build
## Per frame in play, for making a finished build's textures; at least one page a frame whatever the budget.
const STAGE_BUDGET_USEC := 4000
const PASS_NAME := "SunShadowPass"
const GUARD_NAME := "HookGuard"

## Also emitted inside `begin`, before a caller can have connected: read `state()` after `begin` too.
signal state_changed(state: String)

var _state: String = STATE_OFF
## "cache" or "build" once the map is admitted; "" before.
var _source: String = ""
## "live" or "weak_sun" once known.
var _verdict: String = ""
var _map_id: String = ""
var _bsp_sha256: String = ""
var _key: String = ""
var _path: String = ""
var _cache_dir: String = Cache.DIRECTORY
var _error: String = ""
var _emulate_cull: bool = false
var _stage_budget_usec: int = STAGE_BUDGET_USEC
var _released: bool = false
## {material, page} per lightmapped material, and the pages' keys in order.
var _bindings: Array[Dictionary] = []
var _page_keys: Array[String] = []
var _hook: WorldSunShadows = null
var _pass: SunShadowPass = null
var _guard: Node = null
var _builder: Builder = null
var _sun_direction: Vector3 = Vector3.ZERO
var _deviance: float = SunShadowPass.DEFAULT_DEVIANCE_DEGREES
var _extent: float = SunShadowPass.DEFAULT_EXTENT
var _resolution: int = SunShadowPass.DEFAULT_RESOLUTION
var _camera_id: int = 0
## Root instance id -> {"root": Node3D, "exclude": {instance id: true}, "on_exit": Callable}.
var _roots: Dictionary = {}
## Followed node instance id -> {"node": Node, "root": root instance id}.
var _followed: Dictionary = {}
## Instance id -> the GeometryInstance3D, untyped because it may be freed.
var _casters: Dictionary = {}
var _sun_only_roots: Dictionary = {}
## A non-caster VisualInstance3D under a sun-only root: instance id -> [node (untyped: it may be
## freed), the layers it had].
var _unlayered: Dictionary = {}
var _timings: Dictionary = {}
var _notes: Dictionary = {}


## `options.run_sync` builds on the calling thread inside `begin`, so the first poll finds it done.
## `extent` is in metres and `resolution` in texels.
func begin(arena: RefCounted, options: Dictionary = {}) -> Dictionary:
	var started: int = Time.get_ticks_usec()
	_released = false
	_cache_dir = str(options.get("cache_dir", Cache.DIRECTORY))
	_emulate_cull = bool(options.get("emulate_cull", false))
	_stage_budget_usec = maxi(0, int(options.get("stage_budget_usec", STAGE_BUDGET_USEC)))
	_extent = float(options.get("extent", SunShadowPass.DEFAULT_EXTENT))
	_resolution = int(options.get("resolution", SunShadowPass.DEFAULT_RESOLUTION))
	var thread_count: int = maxi(1, int(options.get("thread_count", 1)))
	var run_sync: bool = bool(options.get("run_sync", false))
	if DisplayServer.get_name() == "headless" and not bool(options.get("allow_headless", false)):
		return _off("headless")
	if arena == null:
		return _off("no arena")
	var geometry_value: Variant = arena.get("geometry")
	if not (geometry_value is Node3D) or not is_instance_valid(geometry_value as Node3D):
		return _off("no geometry")
	var geometry: Node3D = geometry_value as Node3D
	var id_value: Variant = arena.get("map_id")
	_map_id = str(id_value) if id_value != null else ""
	var metadata_value: Variant = arena.get("map_metadata")
	var metadata: Dictionary = metadata_value as Dictionary if metadata_value is Dictionary else {}
	_bsp_sha256 = str(metadata.get("bsp_sha256", "")).to_lower()

	var table: Dictionary = TableFile.load_table(str(options.get("table_path", Table.PATH)))
	var sun: Dictionary = Table.lookup(table, _bsp_sha256)
	_timings["table_us"] = Time.get_ticks_usec() - started
	if not bool(table.get("ok", false)):
		_notes["table_error"] = str(table.get("error", ""))
		push_warning("SUN_SHADOWS the sun table did not load: %s" % str(table.get("error", "")))
	if sun.is_empty():
		_set_state(STATE_NOT_ADMITTED)
		print("SUN_SHADOWS map=%s state=not_admitted" % _map_id)
		return status()
	if not is_inside_tree():
		return _off("not in the tree")

	# The main thread, during the loading screen: the pages and the materials, not the faces.
	var gather_started: int = Time.get_ticks_usec()
	var gathered: Dictionary = Builder.gather(geometry, false)
	_timings["gather_us"] = Time.get_ticks_usec() - gather_started
	_bindings.assign(gathered["materials"] as Array)
	var pages: Array = gathered["pages"]
	if pages.is_empty() or _bindings.is_empty():
		return _fail("the map has no lightmapped material")
	var world_bounds_value: Variant = arena.get("world_bounds")
	var world_bounds: AABB = world_bounds_value as AABB if world_bounds_value is AABB else AABB()
	var reach: float = Builder.reach_for(world_bounds)
	var digest_started: int = Time.get_ticks_usec()
	var inputs: Dictionary = Builder.cache_inputs(_bsp_sha256, sun, reach, gathered)
	_key = Cache.key_for(inputs)
	_path = Cache.path_for(_key, _bsp_sha256, _cache_dir)
	_timings["digest_us"] = Time.get_ticks_usec() - digest_started
	var expected_pages: Array = []
	_page_keys.clear()
	for page_value: Variant in pages:
		var page: Dictionary = page_value
		expected_pages.append({"key": page["key"], "w": page["w"], "h": page["h"]})
		_page_keys.append(str(page["key"]))

	_sun_direction = Builder.sun_vector(float(sun["degrees"]), float(sun["elevation"]))
	_deviance = float(sun["deviance"])
	# The pass first: the hook may convert only while its globals exist.
	_make_pass(false)
	_hook = WorldSunShadows.new()

	var read_started: int = Time.get_ticks_usec()
	var read: Dictionary = Cache.read(_path, {"key": _key, "inputs": inputs, "pages": expected_pages})
	_timings["cache_read_us"] = Time.get_ticks_usec() - read_started
	if bool(read.get("ok", false)):
		_source = "cache"
		var product: Dictionary = read["result"]
		_verdict = str(product.get("verdict", ""))
		if _verdict == SunShadowShader.VERDICT_WEAK_SUN:
			_weak_sun()
			return status()
		var apply_started: int = Time.get_ticks_usec()
		var result: Dictionary = _hook.apply(_bindings, product, _emulate_cull, _page_keys)
		_timings["apply_us"] = Time.get_ticks_usec() - apply_started
		if not _take_result(result, "apply"):
			return status()
		_set_state(STATE_CACHE)
		_pass.set_enabled(true)
		_timings["begin_us"] = Time.get_ticks_usec() - started
		print("SUN_SHADOWS map=%s state=cache applied=%d texture_bytes=%d gather_ms=%.1f read_ms=%.1f apply_ms=%.1f" % [
			_map_id, int(_notes.get("applied", 0)), int(_notes.get("texture_bytes", 0)),
			_ms("gather_us"), _ms("cache_read_us"), _ms("apply_us")])
		return status()

	if str(read.get("error", "")) != "no file":
		_notes["cache_rejected"] = str(read.get("error", ""))
	_source = "build"
	var faces_started: int = Time.get_ticks_usec()
	Builder.add_faces(geometry, gathered)
	_timings["faces_us"] = Time.get_ticks_usec() - faces_started
	var builder := Builder.new()
	builder.configure(gathered, sun, reach)
	builder.split_cache_path = _path
	builder.split_cache_header = {"key": _key, "inputs": inputs}
	var prepare_started: int = Time.get_ticks_usec()
	var failure: String = builder.prepare()
	_timings["prepare_us"] = Time.get_ticks_usec() - prepare_started
	if not failure.is_empty():
		builder.release()
		return _fail("prepare: " + failure)
	_builder = builder
	_set_state(STATE_BUILDING)
	if run_sync:
		builder.run_sync()
	else:
		builder.start(thread_count)
	_timings["begin_us"] = Time.get_ticks_usec() - started
	_schedule_poll()
	print("SUN_SHADOWS map=%s state=building pages=%d threads=%d sync=%s gather_ms=%.1f faces_ms=%.1f prepare_ms=%.1f" % [
		_map_id, pages.size(), thread_count, str(run_sync), _ms("gather_us"), _ms("faces_us"), _ms("prepare_us")])
	return status()


## Cheap enough for every frame, unlike `status`.
func state() -> String:
	return _state


func is_drawing() -> bool:
	return _state == STATE_CACHE or _state == STATE_READY


## "progress" is [pages done, pages, seconds] while there is a build; "stage_progress" is
## [pages made, pages] while staging.
func status() -> Dictionary:
	var progress: Array = []
	if _builder != null:
		progress = _builder.progress()
	var stage_progress: Array = []
	if _state == STATE_STAGING and _hook != null:
		stage_progress = _hook.staged_progress()
	return {
		"state": _state, "source": _source, "verdict": _verdict, "progress": progress, "stage_progress": stage_progress,
		"map_id": _map_id, "key": _key, "path": _path,
		"error": _error, "timings": _timings.duplicate(), "notes": _notes.duplicate(), "released": _released,
		"roots": _roots.size(), "followed": _followed.size(), "casters": _casters.size(),
		"sun_only_roots": _sun_only_roots.size(), "unlayered": _unlayered.size(),
		"pass": _pass.diagnostics() if _pass != null else {},
		"hook": _hook.status() if _hook != null else {},
	}


func shadow_pass() -> SunShadowPass:
	return _pass if is_instance_valid(_pass) else null


func world_hook() -> WorldSunShadows:
	return _hook


## Registers every GeometryInstance3D under `root`, itself included, and follows the subtree as nodes
## enter and leave. `exclude`: subtrees not followed (their own root, or drawn in another world).
## False without a pass or for an invalid root.
func add_caster_root(root: Node3D, exclude: Array = []) -> bool:
	if _released or _pass == null or not is_instance_valid(root):
		return false
	var root_id: int = root.get_instance_id()
	if _roots.has(root_id):
		return true
	var excluded: Dictionary = {}
	for item: Variant in exclude:
		if item is Node and is_instance_valid(item as Node):
			excluded[(item as Node).get_instance_id()] = true
	var on_exit: Callable = _on_root_exiting.bind(root_id)
	_roots[root_id] = {"root": root, "exclude": excluded, "on_exit": on_exit}
	root.tree_exiting.connect(on_exit)
	_follow(root, root_id)
	return true


## Untyped, so a freed root can be passed; it then changes nothing.
func remove_caster_root(root: Variant) -> void:
	if not is_instance_valid(root):
		return
	_drop_root((root as Object).get_instance_id())


func has_caster_root(root: Node3D) -> bool:
	return is_instance_valid(root) and _roots.has(root.get_instance_id())


## Makes a followed `root` drawn by the sun camera alone, or gives every node under it its layers back.
## False, changing nothing, for a root that is not followed.
func set_sun_only_root(root: Node3D, on: bool) -> bool:
	if _released or _pass == null or not is_instance_valid(root):
		return false
	var root_id: int = root.get_instance_id()
	if not _roots.has(root_id):
		return false
	if on == _sun_only_roots.has(root_id):
		return true
	if on:
		_sun_only_roots[root_id] = true
	else:
		_sun_only_roots.erase(root_id)
	for id: int in _followed:
		var record: Dictionary = _followed[id]
		if int(record["root"]) == root_id and is_instance_valid(record["node"]):
			_mark_sun_only(record["node"] as Node, on)
	return true


func is_sun_only_root(root: Node3D) -> bool:
	return is_instance_valid(root) and _sun_only_roots.has(root.get_instance_id())


## A caster is marked on the pass; any other VisualInstance3D is put on no layer, which no camera
## draws or is lit by.
func _mark_sun_only(node: Node, on: bool) -> void:
	var id: int = node.get_instance_id()
	if _casters.has(id):
		if _pass != null:
			_pass.set_sun_only(node as GeometryInstance3D, on)
		return
	if not (node is VisualInstance3D):
		return
	var instance := node as VisualInstance3D
	if on and not _unlayered.has(id):
		_unlayered[id] = [instance, instance.layers]
		instance.layers = 0
	elif not on:
		_give_layers_back(id)


func _give_layers_back(id: int) -> void:
	if not _unlayered.has(id):
		return
	var held: Array = _unlayered[id]
	_unlayered.erase(id)
	if is_instance_valid(held[0]):
		(held[0] as VisualInstance3D).layers = int(held[1])


## Never blocks: a running build's thread is reaped from a timer, so this is safe from `_exit_tree`.
## `exiting` leaves the pass and the guard to be freed with this node. Safe to call twice.
func release(exiting: bool = false) -> void:
	if _builder != null:
		var builder: Builder = _builder
		_builder = null
		builder.cancel()
		builder.reap_later(_tree())
	if _state == STATE_BUILDING or _state == STATE_STAGING:
		_set_state(STATE_CANCELLED)
	# The hook before the pass: no receiver variant may outlive the globals it reads.
	_release_hook()
	_drop_roots()
	_drop_pass(exiting)
	_bindings.clear()
	if not _released:
		_notes["released_exiting"] = exiting
	_released = true


func _exit_tree() -> void:
	release(true)


func _process(_delta: float) -> void:
	if _pass == null:
		return
	var viewport: Viewport = get_viewport()
	var camera: Camera3D = viewport.get_camera_3d() if viewport != null else null
	var id: int = camera.get_instance_id() if camera != null else 0
	if id != _camera_id:
		_camera_id = id
		_pass.set_follow(camera)


## The guard is added after the pass so that it leaves the tree first (the design document, Children).
func _make_pass(enabled: bool) -> void:
	_pass = SunShadowPass.new()
	_pass.name = PASS_NAME
	_pass.set_resolution(_resolution)
	_pass.set_extent(_extent)
	_pass.set_sun(_sun_direction)
	_pass.set_deviance(_deviance)
	_pass.set_enabled(enabled)
	add_child(_pass)
	_guard = Node.new()
	_guard.name = GUARD_NAME
	add_child(_guard)
	_guard.tree_exiting.connect(_on_guard_exiting)
	_camera_id = 0
	set_process(true)


func _drop_pass(exiting: bool) -> void:
	if is_instance_valid(_guard):
		if _guard.tree_exiting.is_connected(_on_guard_exiting):
			_guard.tree_exiting.disconnect(_on_guard_exiting)
		if not exiting:
			if _guard.get_parent() == self:
				remove_child(_guard)
			_guard.queue_free()
	_guard = null
	if is_instance_valid(_pass):
		_pass.release(exiting)
		if not exiting:
			if _pass.get_parent() == self:
				remove_child(_pass)
			_pass.queue_free()
	_pass = null
	_camera_id = 0
	set_process(false)


## The guard leaves just before the pass when this node leaves with its parent.
func _on_guard_exiting() -> void:
	_release_hook()


func _release_hook() -> void:
	if _hook != null:
		_hook.release()
		_hook = null


func _follow(node: Node, root_id: int) -> void:
	var id: int = node.get_instance_id()
	if _followed.has(id) or not _roots.has(root_id):
		return
	var excluded: Dictionary = (_roots[root_id] as Dictionary)["exclude"]
	if excluded.has(id):
		return
	_followed[id] = {"node": node, "root": root_id}
	node.child_entered_tree.connect(_on_child_entered)
	node.child_exiting_tree.connect(_on_child_exiting)
	if node is GeometryInstance3D and _pass != null:
		_casters[id] = node
		_pass.register_caster(node as GeometryInstance3D)
	if _sun_only_roots.has(root_id):
		_mark_sun_only(node, true)
	for child: Node in node.get_children():
		_follow(child, root_id)


func _unfollow(node: Node) -> void:
	var id: int = node.get_instance_id()
	if not _followed.has(id):
		return
	_followed.erase(id)
	if node.child_entered_tree.is_connected(_on_child_entered):
		node.child_entered_tree.disconnect(_on_child_entered)
	if node.child_exiting_tree.is_connected(_on_child_exiting):
		node.child_exiting_tree.disconnect(_on_child_exiting)
	if _casters.has(id):
		_casters.erase(id)
		if _pass != null:
			_pass.unregister_caster(node)
	_give_layers_back(id)
	for child: Node in node.get_children():
		_unfollow(child)


func _on_child_entered(child: Node) -> void:
	var parent: Node = child.get_parent()
	if parent == null or not _followed.has(parent.get_instance_id()):
		return
	_follow(child, int((_followed[parent.get_instance_id()] as Dictionary)["root"]))


func _on_child_exiting(child: Node) -> void:
	_unfollow(child)


func _on_root_exiting(root_id: int) -> void:
	_drop_root(root_id)


func _drop_root(root_id: int) -> void:
	if not _roots.has(root_id):
		return
	var record: Dictionary = _roots[root_id]
	_roots.erase(root_id)
	_sun_only_roots.erase(root_id)
	var raw_root: Variant = record["root"]
	if is_instance_valid(raw_root):
		var root := raw_root as Node
		var on_exit: Callable = record["on_exit"]
		if root.tree_exiting.is_connected(on_exit):
			root.tree_exiting.disconnect(on_exit)
	var leaving: Array[int] = []
	for id: int in _followed:
		if int((_followed[id] as Dictionary)["root"]) == root_id:
			leaving.append(id)
	for id: int in leaving:
		_forget(id)


## Works whether or not the node is still a valid object.
func _forget(id: int) -> void:
	if not _followed.has(id):
		return
	var raw: Variant = (_followed[id] as Dictionary)["node"]
	_followed.erase(id)
	if is_instance_valid(raw):
		var node := raw as Node
		if node.child_entered_tree.is_connected(_on_child_entered):
			node.child_entered_tree.disconnect(_on_child_entered)
		if node.child_exiting_tree.is_connected(_on_child_exiting):
			node.child_exiting_tree.disconnect(_on_child_exiting)
	if _casters.has(id):
		var caster: Variant = _casters[id]
		_casters.erase(id)
		if _pass != null:
			_pass.unregister_caster(caster)
	_give_layers_back(id)


func _drop_roots() -> void:
	for root_id: int in _roots.keys():
		_drop_root(root_id)
	for id: int in _followed.keys():
		_forget(id)
	_casters.clear()
	_sun_only_roots.clear()
	for id: int in _unlayered.keys():
		_give_layers_back(id)


func _set_state(value: String) -> void:
	if value == _state:
		return
	_state = value
	state_changed.emit(value)


func _off(reason: String) -> Dictionary:
	_set_state(STATE_OFF)
	_notes["off"] = reason
	return status()


func _fail(reason: String) -> Dictionary:
	_set_state(STATE_FAILED)
	_error = reason
	_release_hook()
	_drop_roots()
	_drop_pass(false)
	_bindings.clear()
	push_warning("SUN_SHADOWS map=%s state=failed: %s" % [_map_id, reason])
	return status()


## The original lighting stays and nothing is held.
func _weak_sun() -> void:
	_set_state(STATE_WEAK_SUN)
	_verdict = SunShadowShader.VERDICT_WEAK_SUN
	_release_hook()
	_drop_roots()
	_drop_pass(false)
	_bindings.clear()
	print("SUN_SHADOWS map=%s state=weak_sun source=%s" % [_map_id, _source])


func _ms(key: String) -> float:
	return float(_timings.get(key, 0)) / 1000.0


func _tree() -> SceneTree:
	if is_inside_tree():
		return get_tree()
	return Engine.get_main_loop() as SceneTree


func _schedule_poll() -> void:
	var tree: SceneTree = _tree()
	if tree == null:
		return
	var timer: SceneTreeTimer = tree.create_timer(POLL_INTERVAL, true, false, true)
	timer.timeout.connect(_poll)


func _poll() -> void:
	if _builder == null or _state != STATE_BUILDING:
		return
	if not _builder.is_done():
		_schedule_poll()
		return
	var builder: Builder = _builder
	_builder = null
	builder.join()
	var result: Dictionary = builder.result()
	builder.release()
	_timings["build"] = builder.report.duplicate()
	if builder.report.has("cache_error"):
		_notes["cache_write_error"] = str(builder.report["cache_error"])
		push_warning("SUN_SHADOWS map=%s: the cache was not written: %s" % [_map_id, str(builder.report["cache_error"])])
	if not builder.error.is_empty():
		_fail("build: " + builder.error)
		return
	if result.is_empty():
		_fail("build: no result")
		return
	_verdict = str(result.get("verdict", ""))
	if _verdict == SunShadowShader.VERDICT_WEAK_SUN:
		_notes["pruned"] = Cache.prune(_cache_dir, _path, _bsp_sha256.substr(0, 12))
		_weak_sun()
		return
	# In play: the textures a few pages a frame, nothing changed until the commit.
	var stage_started: int = Time.get_ticks_usec()
	var problem: String = _hook.stage(_bindings, result, _page_keys)
	_timings["stage_check_us"] = Time.get_ticks_usec() - stage_started
	if not problem.is_empty():
		_fail("stage: " + problem)
		return
	_set_state(STATE_STAGING)
	_timings["stage_frames"] = 0
	_timings["stage_us"] = 0
	_timings["stage_max_us"] = 0
	_schedule_frame(_stage_frame)


## One budget of texture work a frame; the commit runs on the frame after the last page.
func _stage_frame() -> void:
	if _state != STATE_STAGING or _hook == null:
		return
	var started: int = Time.get_ticks_usec()
	var done: bool = _hook.stage_step(_stage_budget_usec)
	var spent: int = Time.get_ticks_usec() - started
	_timings["stage_frames"] = int(_timings["stage_frames"]) + 1
	_timings["stage_us"] = int(_timings["stage_us"]) + spent
	_timings["stage_max_us"] = maxi(int(_timings["stage_max_us"]), spent)
	_schedule_frame(_commit_frame if done else _stage_frame)


func _commit_frame() -> void:
	if _state != STATE_STAGING or _hook == null:
		return
	var started: int = Time.get_ticks_usec()
	var result: Dictionary = _hook.commit_staged(_emulate_cull)
	_timings["commit_us"] = Time.get_ticks_usec() - started
	if not _take_result(result, "commit"):
		return
	_set_state(STATE_READY)
	if _pass != null:
		_pass.set_enabled(true)
	_notes["pruned"] = Cache.prune(_cache_dir, _path, _bsp_sha256.substr(0, 12))
	var build: Dictionary = _timings.get("build", {})
	print("SUN_SHADOWS map=%s state=ready applied=%d texture_bytes=%d build_s=%.1f stage_frames=%d stage_max_ms=%.1f commit_ms=%.1f cache_bytes=%d" % [
		_map_id, int(_notes.get("applied", 0)), int(_notes.get("texture_bytes", 0)), float(build.get("total_us", 0)) / 1e6,
		int(_timings["stage_frames"]), _ms("stage_max_us"), _ms("commit_us"), int(build.get("cache_bytes", 0))])


## A 0 s SceneTreeTimer: the node's `_process` only follows the camera.
func _schedule_frame(callback: Callable) -> void:
	var tree: SceneTree = _tree()
	if tree == null:
		return
	var timer: SceneTreeTimer = tree.create_timer(0.0, true, false, true)
	timer.timeout.connect(callback)


## The verdict is read before the count: a weak_sun product converts nothing by design.
func _take_result(result: Dictionary, step: String) -> bool:
	_notes["applied"] = int(result.get("applied", 0))
	_notes["skipped"] = (result.get("skipped", {}) as Dictionary).duplicate()
	_notes["texture_bytes"] = int(_hook.status().get("texture_bytes", 0)) if _hook != null else 0
	if not str(result.get("error", "")).is_empty():
		_fail("%s: %s" % [step, str(result["error"])])
		return false
	if str(result.get("verdict", "")) == SunShadowShader.VERDICT_WEAK_SUN:
		_weak_sun()
		return false
	if int(result.get("applied", 0)) == 0:
		_fail("%s converted no material: %s" % [step, str(result.get("skipped", {}))])
		return false
	return true
