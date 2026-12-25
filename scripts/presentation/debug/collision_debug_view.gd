extends Node3D
## Draw nearby physics shapes as one line mesh per category. Avoid whole-map debug meshes
## because the renderer retains them even after the overlay closes.

const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")
const MapMaterialsScript = preload("res://scripts/presentation/maps/map_materials.gd")

const CATEGORY_WORLD := 0
const CATEGORY_PATCH := 1
const CATEGORY_ENTITY := 2
const CATEGORY_TRIGGER := 3
const CATEGORY_LIQUID := 4
const CATEGORY_CLIP := 5
const CATEGORY_WEAPCLIP := 6
const CATEGORY_LADDER := 7
const CATEGORY_HULL := 8
const CATEGORY_PLAYER := 9
const CATEGORY_COUNT := 10

const CATEGORY_NAMES: Array[String] = [
	"world brush",
	"patch",
	"entity / mover",
	"trigger (non-solid)",
	"liquid",
	"clip",
	"weapclip",
	"ladder",
	"hull (unsurfaced)",
	"player box",
]

const CATEGORY_COLOURS: Array[Color] = [
	Color(0.78, 0.82, 0.88),
	Color(0.20, 0.90, 0.95),
	Color(1.00, 0.55, 0.10),
	Color(0.85, 0.25, 0.95),
	Color(0.25, 0.50, 1.00),
	Color(1.00, 0.20, 0.25),
	Color(1.00, 0.90, 0.20),
	Color(0.30, 1.00, 0.35),
	Color(1.00, 0.10, 0.70),
	Color(1.00, 1.00, 1.00),
]

const DEFAULT_RADIUS: float = 40.0
## A quarter of the radius keeps rebuilds off most frames before the edge comes into view.
const REBUILD_FRACTION: float = 0.25
## Metres.
const CELL_SIZE: float = 32.0
## Wider shapes (terrain spanning hundreds of buckets) go in no bucket and are tested on
## every rebuild: they are few, and inserting them everywhere costs more.
const LARGE_SHAPE_RADIUS: float = 48.0
## A brush is fifteen triangles, so this reaches every corner of one.
const BOUNDS_SAMPLES: int = 12
## Only the radius filter reads the bounds, so erring wide is free.
const BOUNDS_PADDING: float = 0.25
const BOUNDS_MARGIN: float = 0.5

## Once per process: the shader catalogue behind `classify` is hundreds of files.
static var _shared_materials: RefCounted = null

## -1 for everything.
var only_category: int = -1
var radius: float = DEFAULT_RADIUS
## Asked whenever the view has no body: a host has none until the player spawns, and a new
## one on every respawn.
var player_source: Callable = Callable()
## F12 and Shift+F12 handled here, for a tool with no other switch. A game host turns it
## off and drives `toggle`/`cycle` from its debug panel, whose own key is F12.
var own_keys: bool = true

var _enabled: bool = false
var _world_root: Node3D = null
var _player_body: CollisionObject3D = null
var _scanned: bool = false
var _shapes: Array[CollisionShape3D] = []
var _shape_category := PackedInt32Array()
var _shape_centre := PackedVector3Array()
var _shape_radius := PackedFloat32Array()
## Bucket key -> shape indices, in plain `Array`s: a packed array in a dictionary is
## copied on every append, which makes building the grid quadratic.
var _buckets: Dictionary = {}
var _large := PackedInt32Array()
## Per category, drawn or not.
var _totals := PackedInt32Array()
var _drawn := PackedInt32Array()
## Movers and trigger volumes, drawn whole and followed:
## {"body": Node3D, "entries": Array[Dictionary{category:int, vertices:PackedVector3Array}]}
var _dynamic: Array[Dictionary] = []

var _static_instances: Array[MeshInstance3D] = []
var _dynamic_instances: Array[MeshInstance3D] = []
var _player_instance: MeshInstance3D = null
var _legend_layer: CanvasLayer = null
var _legend_rows: Array[Label] = []
var _legend_title: Label = null
var _built_at := Vector3.INF
var _scan_msec: int = 0
var _build_msec: int = 0


func _ready() -> void:
	name = "CollisionDebugView"
	set_process(false)
	set_process_input(true)


## Everything with a collision shape under `world_root` is drawn. The radius follows
## `player`, whose own box is drawn in its own colour.
func configure(world_root: Node3D, player: CollisionObject3D = null) -> void:
	if world_root != _world_root:
		release()
	_world_root = world_root
	_player_body = player


## Keeps the scan.
func set_player(player: CollisionObject3D) -> void:
	_player_body = player
	_built_at = Vector3.INF


func is_enabled() -> bool:
	return _enabled


func set_enabled(on: bool) -> void:
	if on == _enabled:
		return
	_enabled = on
	if not on:
		_clear_instances()
		set_process(false)
		return
	set_process(true)
	_built_at = Vector3.INF
	_build_dynamic()
	_rebuild()


## For a tool timing a rebuild; play rebuilds by itself.
func rebuild() -> void:
	if _enabled:
		_rebuild()


func toggle() -> bool:
	set_enabled(not _enabled)
	return _enabled


## Everything, then each category the map has, then everything again.
func cycle() -> String:
	if not _scanned:
		_scan()
	var next := only_category
	while true:
		next += 1
		if next >= CATEGORY_COUNT:
			only_category = -1
			break
		if next == CATEGORY_PLAYER or _totals[next] > 0:
			only_category = next
			break
	_built_at = Vector3.INF
	if _enabled:
		_rebuild()
	return shown_category()


func shown_category() -> String:
	return "all" if only_category < 0 else CATEGORY_NAMES[only_category]


## Per category name, drawn or not.
func totals() -> Dictionary:
	if not _scanned:
		_scan()
	var result: Dictionary = {}
	for category in range(CATEGORY_COUNT):
		result[CATEGORY_NAMES[category]] = _totals[category]
	return result


func timings() -> Dictionary:
	return {"scan_msec": _scan_msec, "build_msec": _build_msec}


## Also forgets the map, unlike switching off; a new map calls it.
func release() -> void:
	_clear_instances()
	_shapes.clear()
	_shape_category = PackedInt32Array()
	_shape_centre = PackedVector3Array()
	_shape_radius = PackedFloat32Array()
	_buckets.clear()
	_large = PackedInt32Array()
	_dynamic.clear()
	_scanned = false
	_enabled = false
	set_process(false)


func _input(event: InputEvent) -> void:
	if not own_keys:
		return
	var key := event as InputEventKey
	if key == null or not key.pressed or key.echo:
		return
	if key.physical_keycode != KEY_F12:
		return
	if key.shift_pressed:
		if not _enabled:
			set_enabled(true)
		print("[collision-debug] showing %s" % cycle())
		return
	print("[collision-debug] %s" % ("on" if toggle() else "off"))


func _process(_delta: float) -> void:
	if not _enabled:
		return
	if not is_instance_valid(_player_body) and player_source.is_valid():
		var found := player_source.call() as CollisionObject3D
		if found != null:
			_player_body = found
			_built_at = Vector3.INF
	for index in range(_dynamic_instances.size()):
		var instance := _dynamic_instances[index]
		var body := instance.get_meta("collision_debug_body") as Node3D
		if is_instance_valid(body):
			instance.global_transform = body.global_transform
		else:
			instance.visible = false
	if is_instance_valid(_player_body) and _player_instance != null:
		_player_instance.global_transform = _player_body.global_transform
	var here := _player_position()
	if here.distance_to(_built_at) > radius * REBUILD_FRACTION:
		_rebuild()


func _player_position() -> Vector3:
	if is_instance_valid(_player_body):
		return _player_body.global_position
	var camera := get_viewport().get_camera_3d() if is_inside_tree() else null
	return camera.global_position if camera != null else Vector3.ZERO


## The only full pass. Movers and trigger volumes, few and moving, are set aside whole.
func _scan() -> void:
	var started := Time.get_ticks_msec()
	_shapes.clear()
	_shape_category = PackedInt32Array()
	_shape_centre = PackedVector3Array()
	_shape_radius = PackedFloat32Array()
	_buckets.clear()
	_large = PackedInt32Array()
	_dynamic.clear()
	_totals = PackedInt32Array()
	_totals.resize(CATEGORY_COUNT)
	_scanned = true
	if not is_instance_valid(_world_root):
		_scan_msec = Time.get_ticks_msec() - started
		return
	# A body with a map entity id moves with its entity: grouped and followed, not baked.
	var dynamic_by_body: Dictionary = {}
	var pending: Array[Node] = [_world_root]
	while not pending.is_empty():
		var node: Node = pending.pop_back()
		for child: Node in node.get_children():
			pending.append(child)
		if node.has_method(&"simulated_transform"):
			var triggers: Variant = node.get(&"trigger_shapes")
			if triggers is Array and not (triggers as Array).is_empty():
				_collect_trigger_body(node as Node3D, triggers as Array)
			continue
		var collision := node as CollisionShape3D
		if collision == null or collision.shape == null:
			continue
		var owner_body := _owner_body(collision)
		# The player's box is drawn on its own, and a bot's is not the world.
		if owner_body is CharacterBody3D:
			continue
		var category := _classify(collision, owner_body)
		_totals[category] = _totals[category] + 1
		if owner_body != null and owner_body.has_meta("map_entity_id"):
			if not dynamic_by_body.has(owner_body):
				dynamic_by_body[owner_body] = []
			(dynamic_by_body[owner_body] as Array).append([collision, category])
			continue
		var sphere := _bounding_sphere(collision)
		var index := _shapes.size()
		_shapes.append(collision)
		_shape_category.append(category)
		_shape_centre.append(sphere[0] as Vector3)
		_shape_radius.append(sphere[1] as float)
		_bucket(index, sphere[0] as Vector3, sphere[1] as float)
	for body: Variant in dynamic_by_body:
		_collect_dynamic_body(body as Node3D, dynamic_by_body[body] as Array)
	_scan_msec = Time.get_ticks_msec() - started


## A `trigger_multiple` holds bare `Shape3D`s that never enter the physics world.
func _collect_trigger_body(body: Node3D, shapes: Array) -> void:
	if body == null:
		return
	var vertices := PackedVector3Array()
	for entry: Variant in shapes:
		var shape := entry as Shape3D
		if shape == null:
			continue
		_totals[CATEGORY_TRIGGER] = _totals[CATEGORY_TRIGGER] + 1
		vertices.append_array(_line_vertices(shape))
	if vertices.is_empty():
		return
	_dynamic.append({"body": body, "entries": [{"category": CATEGORY_TRIGGER, "vertices": vertices}]})


func _collect_dynamic_body(body: Node3D, shapes: Array) -> void:
	var by_category: Dictionary = {}
	var to_body := body.global_transform.affine_inverse()
	for entry: Variant in shapes:
		var pair := entry as Array
		var collision := pair[0] as CollisionShape3D
		var category := int(pair[1])
		if not by_category.has(category):
			by_category[category] = []
		(by_category[category] as Array).append(_placed(_line_vertices(collision.shape), to_body * collision.global_transform))
	var entries: Array[Dictionary] = []
	for category: Variant in by_category:
		var vertices := _joined(by_category[category] as Array)
		if not vertices.is_empty():
			entries.append({"category": int(category), "vertices": vertices})
	if not entries.is_empty():
		_dynamic.append({"body": body, "entries": entries})


func _bucket(index: int, centre: Vector3, sphere_radius: float) -> void:
	if sphere_radius > LARGE_SHAPE_RADIUS:
		_large.append(index)
		return
	var low := Vector3i(((centre - Vector3.ONE * sphere_radius) / CELL_SIZE).floor())
	var high := Vector3i(((centre + Vector3.ONE * sphere_radius) / CELL_SIZE).floor())
	for x in range(low.x, high.x + 1):
		for y in range(low.y, high.y + 1):
			for z in range(low.z, high.z + 1):
				var key := Vector3i(x, y, z)
				if not _buckets.has(key):
					_buckets[key] = []
				(_buckets[key] as Array).append(index)


## From the shape's own points, never its debug mesh: the engine keeps each debug mesh
## for the rest of the process.
func _bounding_sphere(collision: CollisionShape3D) -> Array:
	var transform := collision.global_transform
	var shape := collision.shape
	var box := shape as BoxShape3D
	if box != null:
		return [transform.origin, box.size.length() * 0.5 * _largest_scale(transform) + BOUNDS_MARGIN]
	var sphere := shape as SphereShape3D
	if sphere != null:
		return [transform.origin, sphere.radius * _largest_scale(transform) + BOUNDS_MARGIN]
	var capsule := shape as CapsuleShape3D
	if capsule != null:
		return [transform.origin, (capsule.height * 0.5 + capsule.radius) * _largest_scale(transform) + BOUNDS_MARGIN]
	var points := PackedVector3Array()
	var convex := shape as ConvexPolygonShape3D
	if convex != null:
		points = convex.points
	else:
		var concave := shape as ConcavePolygonShape3D
		if concave != null:
			points = concave.get_faces()
	if points.is_empty():
		return [transform.origin, BOUNDS_MARGIN]
	var stride := maxi(1, points.size() / BOUNDS_SAMPLES)
	var low := points[0]
	var high := points[0]
	var at := 0
	while at < points.size():
		var point := points[at]
		low = low.min(point)
		high = high.max(point)
		at += stride
	var last := points[points.size() - 1]
	low = low.min(last)
	high = high.max(last)
	var centre := transform * ((low + high) * 0.5)
	var reach := (high - low).length() * 0.5 * _largest_scale(transform)
	return [centre, reach * (1.0 + BOUNDS_PADDING) + BOUNDS_MARGIN]


static func _largest_scale(transform: Transform3D) -> float:
	var scale := transform.basis.get_scale()
	return maxf(absf(scale.x), maxf(absf(scale.y), absf(scale.z)))


static func _owner_body(collision: CollisionShape3D) -> CollisionObject3D:
	var cursor: Node = collision.get_parent()
	while cursor != null:
		var body := cursor as CollisionObject3D
		if body != null:
			return body
		cursor = cursor.get_parent()
	return null


## The order decides ties: an invisible blocker outranks its body, and an unsurfaced
## hull, the shape class the solver is known to lose, outranks an ordinary brush.
func _classify(collision: CollisionShape3D, owner_body: CollisionObject3D) -> int:
	if owner_body is Area3D:
		if owner_body.is_in_group(&"liquid_volume"):
			return CATEGORY_LIQUID
		return CATEGORY_TRIGGER
	var surfaces := _surface_metadata(collision)
	var contents := 0
	for entry: Variant in surfaces:
		var record := entry as Dictionary
		if record == null:
			continue
		contents |= int(record.get("content_flags", 0))
		match _classify_texture(str(record.get("texture_name", ""))):
			"ladder":
				return CATEGORY_LADDER
			"weaponclip":
				return CATEGORY_WEAPCLIP
			"playerclip":
				return CATEGORY_CLIP
			"trigger":
				return CATEGORY_TRIGGER
	# CONTENTS_WATER | CONTENTS_LAVA | CONTENTS_SLIME, for a brush not under a liquid scene.
	if contents & 0x38 != 0:
		return CATEGORY_LIQUID
	if owner_body != null and owner_body.has_meta("map_entity_id"):
		return CATEGORY_ENTITY
	if collision.shape is ConvexPolygonShape3D:
		return CATEGORY_HULL
	if collision.has_meta("patch"):
		return CATEGORY_PATCH
	return CATEGORY_WORLD


## The `{texture_name, flags, content_flags}` records the reader leaves on a shape:
## one per brush side under `planes`, one for a patch under `patch`.
static func _surface_metadata(collision: CollisionShape3D) -> Array:
	if collision.has_meta("patch"):
		return [collision.get_meta("patch")]
	if not collision.has_meta("planes"):
		return []
	var planes: Variant = collision.get_meta("planes")
	if planes is Dictionary:
		return (planes as Dictionary).values()
	return []


## `map_materials.gd` is the authority (a custom shader can declare any of these). The
## literal names serve a process with no shader catalogue: every headless suite.
static func _classify_texture(texture_name: String) -> String:
	if texture_name.is_empty():
		return ""
	var materials := _materials()
	if materials != null:
		return str(materials.call("classify", texture_name))
	var key := texture_name.to_lower().replace("\\", "/").trim_prefix("textures/")
	match key:
		"common/ladder":
			return "ladder"
		"common/weapclip":
			return "weaponclip"
		"common/clip":
			return "playerclip"
		"common/trigger":
			return "trigger"
	return ""


static func _materials() -> RefCounted:
	if _shared_materials == null and MapMaterialsScript != null:
		_shared_materials = MapMaterialsScript.new()
	return _shared_materials


func _rebuild() -> void:
	if not _scanned:
		_scan()
	var started := Time.get_ticks_msec()
	_clear_static()
	var here := _player_position()
	_drawn = PackedInt32Array()
	_drawn.resize(CATEGORY_COUNT)
	# Joined once at the end: appending to a shared packed array copies it every time.
	var chunks: Array = []
	for category in range(CATEGORY_COUNT):
		chunks.append([])
	for index: int in _near_indices(here):
		var category := _shape_category[index]
		if only_category >= 0 and category != only_category:
			continue
		var collision := _shapes[index]
		if not is_instance_valid(collision) or collision.shape == null:
			continue
		(chunks[category] as Array).append(_placed(_line_vertices(collision.shape), collision.global_transform))
		_drawn[category] = _drawn[category] + 1
	for category in range(CATEGORY_COUNT):
		var merged := _joined(chunks[category] as Array)
		if merged.is_empty():
			continue
		var instance := _line_instance(merged, category)
		add_child(instance)
		_static_instances.append(instance)
	_show_dynamic(here)
	_build_player()
	_build_legend()
	_built_at = here
	_build_msec = Time.get_ticks_msec() - started


func _near_indices(here: Vector3) -> PackedInt32Array:
	var result := PackedInt32Array()
	var seen: Dictionary = {}
	var low := Vector3i(((here - Vector3.ONE * radius) / CELL_SIZE).floor())
	var high := Vector3i(((here + Vector3.ONE * radius) / CELL_SIZE).floor())
	for x in range(low.x, high.x + 1):
		for y in range(low.y, high.y + 1):
			for z in range(low.z, high.z + 1):
				var slot: Variant = _buckets.get(Vector3i(x, y, z))
				if slot == null:
					continue
				for index: int in slot as Array:
					if seen.has(index):
						continue
					seen[index] = true
					if _shape_centre[index].distance_to(here) <= radius + _shape_radius[index]:
						result.append(index)
	for index: int in _large:
		if _shape_centre[index].distance_to(here) <= radius + _shape_radius[index]:
			result.append(index)
	return result


## Once per switch-on: a rebuild only shows and hides them, as rebuilding hundreds of
## mover meshes was a visible hitch.
func _build_dynamic() -> void:
	if not _dynamic_instances.is_empty():
		return
	if not _scanned:
		_scan()
	for record: Dictionary in _dynamic:
		var body := record["body"] as Node3D
		if not is_instance_valid(body):
			continue
		for entry: Variant in record["entries"] as Array:
			var item := entry as Dictionary
			var instance := _line_instance(item["vertices"] as PackedVector3Array, int(item["category"]))
			instance.set_meta("collision_debug_body", body)
			instance.set_meta("collision_debug_category", int(item["category"]))
			instance.visible = false
			add_child(instance)
			instance.global_transform = body.global_transform
			_dynamic_instances.append(instance)


func _show_dynamic(here: Vector3) -> void:
	for instance: MeshInstance3D in _dynamic_instances:
		var body := instance.get_meta("collision_debug_body") as Node3D
		var category := int(instance.get_meta("collision_debug_category"))
		var shown := is_instance_valid(body) \
			and (only_category < 0 or category == only_category) \
			and body.global_position.distance_to(here) <= radius * 2.0
		instance.visible = shown
		if shown:
			_drawn[category] = _drawn[category] + 1


func _build_player() -> void:
	if not is_instance_valid(_player_body):
		return
	if only_category >= 0 and only_category != CATEGORY_PLAYER:
		return
	var vertices := PackedVector3Array()
	var to_body := _player_body.global_transform.affine_inverse()
	var pending: Array[Node] = [_player_body]
	var count := 0
	while not pending.is_empty():
		var node: Node = pending.pop_back()
		for child: Node in node.get_children():
			pending.append(child)
		var collision := node as CollisionShape3D
		if collision == null or collision.shape == null:
			continue
		vertices.append_array(_placed(_line_vertices(collision.shape), to_body * collision.global_transform))
		count += 1
	if vertices.is_empty():
		return
	_player_instance = _line_instance(vertices, CATEGORY_PLAYER)
	add_child(_player_instance)
	_player_instance.global_transform = _player_body.global_transform
	_totals[CATEGORY_PLAYER] = count
	_drawn[CATEGORY_PLAYER] = count


func _line_instance(vertices: PackedVector3Array, category: int) -> MeshInstance3D:
	var mesh := ArrayMesh.new()
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_LINES, arrays)
	var instance := MeshInstance3D.new()
	instance.name = "CollisionDebug_%d" % category
	instance.mesh = mesh
	instance.material_override = _material(category)
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	instance.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	# A merged mesh of spread-out shapes must not be culled as the camera turns.
	instance.extra_cull_margin = 16384.0
	return instance


static func _material(category: int) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = CATEGORY_COLOURS[category]
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.vertex_color_use_as_albedo = false
	# Otherwise the floor the player stands on hides their box.
	if category == CATEGORY_PLAYER:
		material.no_depth_test = true
		material.render_priority = 1
	return material


static func _line_vertices(shape: Shape3D) -> PackedVector3Array:
	if shape == null:
		return PackedVector3Array()
	var mesh := shape.get_debug_mesh()
	if mesh == null or mesh.get_surface_count() == 0:
		return PackedVector3Array()
	var arrays: Array = mesh.surface_get_arrays(0)
	if arrays.size() <= Mesh.ARRAY_VERTEX:
		return PackedVector3Array()
	var vertices: Variant = arrays[Mesh.ARRAY_VERTEX]
	if vertices is PackedVector3Array:
		return vertices as PackedVector3Array
	return PackedVector3Array()


## Every worldspawn brush surface is already in world coordinates: the identity hands
## the array back unwalked.
static func _placed(vertices: PackedVector3Array, transform: Transform3D) -> PackedVector3Array:
	if vertices.is_empty() or transform.is_equal_approx(Transform3D.IDENTITY):
		return vertices
	var placed := PackedVector3Array()
	placed.resize(vertices.size())
	for offset in range(vertices.size()):
		placed[offset] = transform * vertices[offset]
	return placed


static func _joined(runs: Array) -> PackedVector3Array:
	var merged := PackedVector3Array()
	for run: Variant in runs:
		merged.append_array(run as PackedVector3Array)
	return merged


func _build_legend() -> void:
	if _legend_layer == null:
		_legend_layer = CanvasLayer.new()
		_legend_layer.name = "CollisionDebugLegend"
		_legend_layer.layer = 64
		add_child(_legend_layer)
		var panel := PanelContainer.new()
		panel.name = "CollisionDebugPanel"
		panel.position = Vector2(UiScale.space(20.0), UiScale.space(320.0))
		panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
		# The rows keep their category colours: they are the key to the shapes drawn.
		MenuLook.dress_readout(panel)
		_legend_layer.add_child(panel)
		var column := VBoxContainer.new()
		column.name = "CollisionDebugRows"
		column.add_theme_constant_override("separation", UiScale.gap(2))
		panel.add_child(column)
		_legend_title = _legend_label("", Color(1, 1, 1))
		_legend_title.name = "CollisionDebugTitle"
		column.add_child(_legend_title)
		_legend_rows.clear()
		for category in range(CATEGORY_COUNT):
			var row := _legend_label("", CATEGORY_COLOURS[category])
			row.name = "CollisionDebugRow%d" % category
			column.add_child(row)
			_legend_rows.append(row)
	_refresh_legend()


func _legend_label(text: String, colour: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", UiScale.font(14))
	label.add_theme_color_override("font_color", colour)
	label.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	label.add_theme_constant_override("outline_size", 4)
	return label


func _refresh_legend() -> void:
	if _legend_title == null:
		return
	var shown := "all" if only_category < 0 else CATEGORY_NAMES[only_category]
	_legend_title.text = "Collision shapes — %s within %d m (F12 off, Shift+F12 next)" % [shown, int(radius)]
	for category in range(CATEGORY_COUNT):
		var row := _legend_rows[category]
		var total := _totals[category] if category < _totals.size() else 0
		var drawn := _drawn[category] if category < _drawn.size() else 0
		row.visible = total > 0
		row.text = "%s  %d drawn / %d" % [CATEGORY_NAMES[category], drawn, total]


## What a rebuild replaces; the movers keep their meshes.
func _clear_static() -> void:
	for instance: MeshInstance3D in _static_instances:
		if is_instance_valid(instance):
			instance.queue_free()
	_static_instances.clear()
	if is_instance_valid(_player_instance):
		_player_instance.queue_free()
	_player_instance = null
	_built_at = Vector3.INF


func _clear_instances() -> void:
	_clear_static()
	for instance: MeshInstance3D in _dynamic_instances:
		if is_instance_valid(instance):
			instance.queue_free()
	_dynamic_instances.clear()
	if is_instance_valid(_legend_layer):
		_legend_layer.queue_free()
	_legend_layer = null
	_legend_rows.clear()
	_legend_title = null
