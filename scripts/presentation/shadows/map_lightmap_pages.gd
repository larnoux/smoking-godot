extends Node
## Validate replacement lightmaps and the light grid together. Only ready may change
## the loaded map, leaving every old page intact on failure.

const Gather = preload("res://scripts/adapters/maps/sun/sun_page_gather.gd")
const WorldLightmapPages = preload("res://scripts/presentation/shadows/world_lightmap_pages.gd")
const MapLightGrid = preload("res://scripts/adapters/maps/map_light_grid.gd")
const MapLoadProfile = preload("res://scripts/adapters/maps/map_load_profile.gd")

const STATE_OFF := "off"
const STATE_MISSING := "missing"
const STATE_MISMATCH := "mismatch"
const STATE_READY := "ready"
const STATE_FAILED := "failed"
const SCHEMA := 1
const INDEX_FILE := "bake.json"
## Anything that does not start with these bytes is refused before the decoder sees it.
const PNG_SIGNATURE := "89504e470d0a1a0a"
const GRID_NONE := "none"
const GRID_READY := "ready"
const GRID_BYTES_PER_CELL: int = 8
## Where holders of the live grid keep it: weapon_view_lighting.gd `GRID_META` on the owner's camera, and
## these properties (match presenter, impact view, capsule shadows, map_model_lighting.gd).
const GRID_META: StringName = &"map_light_grid_source"
const GRID_PROPERTIES: Array[StringName] = [&"grid", &"light_grid", &"_options_light_grid"]

var _state: String = STATE_OFF
var _dir: String = ""
var _source: String = ""
var _map_id: String = ""
var _pages: int = 0
var _applied: int = 0
var _error: String = ""
var _released: bool = false
var _hook: WorldLightmapPages = null
var _timings: Dictionary = {}
## Kept after `release`, as `_state` is.
var _grid_state: String = GRID_NONE
var _grid_cells: int = 0
## The bake's grid and the live one it replaced, both null when no grid is swapped in.
var _grid: RefCounted = null
var _grid_original: RefCounted = null
## {"ref": WeakRef, "kind": "property" | "meta", "name": StringName, "label": String}.
var _grid_holders: Array[Dictionary] = []
## Scanned again on release, for holders made since.
var _grid_root: WeakRef = null


## Reads `arena`'s `geometry`, `map_id`, `map_metadata.bsp_sha256` and, for a bake with a light grid,
## `model_lighting`. Holders of the live grid under `options.root` (default: the parent) take the bake's
## too. A second `begin` releases the first.
func begin(arena: RefCounted, options: Dictionary = {}) -> Dictionary:
	release()
	var started: int = Time.get_ticks_usec()
	_released = false
	_state = STATE_OFF
	_source = ""
	_map_id = ""
	_pages = 0
	_applied = 0
	_error = ""
	_timings = {}
	_grid_state = GRID_NONE
	_grid_cells = 0
	# FileAccess takes a Windows path as the launcher passes it (backslashes) as it is.
	_dir = str(options.get("dir", "")).strip_edges()
	if _dir.is_empty():
		return _off("no directory")
	if arena == null:
		return _off("no arena")
	var geometry_value: Variant = arena.get("geometry")
	if not (geometry_value is Node3D) or not is_instance_valid(geometry_value as Node3D):
		return _off("no geometry")
	var id_value: Variant = arena.get("map_id")
	_map_id = str(id_value) if id_value != null else ""
	var metadata_value: Variant = arena.get("map_metadata")
	var metadata: Dictionary = metadata_value as Dictionary if metadata_value is Dictionary else {}
	var bsp_sha256: String = str(metadata.get("bsp_sha256", "")).to_lower()

	var index_path: String = _dir.path_join(INDEX_FILE)
	if not FileAccess.file_exists(index_path):
		return _stop(STATE_MISSING, "%s does not exist" % index_path)
	var text: String = FileAccess.get_file_as_string(index_path)
	if text.is_empty():
		return _stop(STATE_MISSING, "%s cannot be read (%s)" % [index_path, error_string(FileAccess.get_open_error())])
	var json := JSON.new()
	if json.parse(text) != OK or not (json.data is Dictionary):
		return _stop(STATE_MISSING, "%s is not a JSON object (%s)" % [index_path, json.get_error_message()])
	var bake: Dictionary = json.data
	_source = str(bake.get("source", ""))
	var listed: Variant = bake.get("pages")
	if not (listed is Array):
		return _stop(STATE_MISSING, "%s has no page list" % index_path)
	var entries: Array = listed
	_pages = entries.size()
	if int(bake.get("schema", 0)) != SCHEMA:
		return _stop(STATE_MISMATCH, "schema %s, this loader reads %d" % [str(bake.get("schema")), SCHEMA])
	var bake_map: String = str(bake.get("map_id", ""))
	if not _map_id.is_empty() and bake_map != _map_id:
		return _stop(STATE_MISMATCH, "the bake is for %s, the map is %s" % [bake_map, _map_id])
	var bake_sha: String = str(bake.get("bsp_sha256", "")).to_lower()
	if not bsp_sha256.is_empty() and not bake_sha.is_empty() and bake_sha != bsp_sha256:
		return _stop(STATE_MISMATCH, "the bake's bsp_sha256 %s is not the map's %s" % [bake_sha.substr(0, 12), bsp_sha256.substr(0, 12)])

	var gather_started: int = Time.get_ticks_usec()
	var gathered: Dictionary = Gather.gather(geometry_value as Node3D, false)
	_timings["gather_us"] = Time.get_ticks_usec() - gather_started
	var live: Array = gathered["pages"]
	var bindings: Array[Dictionary] = []
	bindings.assign(gathered["materials"] as Array)
	if live.is_empty() or bindings.is_empty():
		return _stop(STATE_MISMATCH, "the map has no lightmapped material")
	if entries.size() != live.size():
		return _stop(STATE_MISMATCH, "the bake has %d pages, the map %d" % [entries.size(), live.size()])
	var by_index: Dictionary = {}
	for value: Variant in entries:
		if not (value is Dictionary):
			return _stop(STATE_MISSING, "%s lists a page that is not an object" % index_path)
		var entry: Dictionary = value
		var index: int = int(entry.get("index", -1))
		if by_index.has(index):
			return _stop(STATE_MISMATCH, "page %d is listed twice" % index)
		by_index[index] = entry
	for index: int in live.size():
		if not by_index.has(index):
			return _stop(STATE_MISMATCH, "page %d: not in the bake" % index)
		var entry: Dictionary = by_index[index]
		var page: Dictionary = live[index]
		if str(entry.get("key", "")) != str(page["key"]):
			return _stop(STATE_MISMATCH, "page %d: key %s, the map's is %s" % [index, str(entry.get("key", "")).substr(0, 12), str(page["key"]).substr(0, 12)])
		if int(entry.get("w", -1)) != int(page["w"]) or int(entry.get("h", -1)) != int(page["h"]):
			return _stop(STATE_MISMATCH, "page %d: %dx%d, the map's is %dx%d" % [index, int(entry.get("w", -1)), int(entry.get("h", -1)), int(page["w"]), int(page["h"])])

	var read_started: int = Time.get_ticks_usec()
	var textures: Array[Dictionary] = []
	for index: int in live.size():
		var entry: Dictionary = by_index[index]
		var file: String = str(entry.get("file", ""))
		if file.is_empty() or file.contains("/") or file.contains("\\") or file.contains(".."):
			return _stop(STATE_MISSING, "page %d: file '%s' is not a file name in the directory" % [index, file])
		var path: String = _dir.path_join(file)
		if not FileAccess.file_exists(path):
			return _stop(STATE_MISSING, "page %d: %s does not exist" % [index, path])
		var bytes: PackedByteArray = FileAccess.get_file_as_bytes(path)
		if bytes.is_empty():
			return _stop(STATE_MISSING, "page %d: %s cannot be read (%s)" % [index, path, error_string(FileAccess.get_open_error())])
		var image := Image.new()
		if bytes.slice(0, 8).hex_encode() != PNG_SIGNATURE or image.load_png_from_buffer(bytes) != OK:
			return _stop(STATE_MISSING, "page %d: %s is not a PNG" % [index, path])
		var page: Dictionary = live[index]
		if image.get_width() != int(page["w"]) or image.get_height() != int(page["h"]):
			return _stop(STATE_MISMATCH, "page %d: %s is %dx%d, the map's page is %dx%d" % [index, path, image.get_width(), image.get_height(), int(page["w"]), int(page["h"])])
		image.clear_mipmaps()
		image.convert(Image.FORMAT_RGB8)
		textures.append({"index": index, "w": image.get_width(), "h": image.get_height(), "texture": ImageTexture.create_from_image(image)})
	_timings["read_us"] = Time.get_ticks_usec() - read_started

	var bake_grid: RefCounted = null
	var live_grid: RefCounted = null
	var grid_cells: int = 0
	var grid_entry: Variant = bake.get("light_grid")
	if grid_entry != null:
		var grid_started: int = Time.get_ticks_usec()
		var checked: Dictionary = _read_grid(arena, grid_entry)
		_timings["grid_read_us"] = Time.get_ticks_usec() - grid_started
		if checked.has("error"):
			return _stop(str(checked["state"]), "light grid: %s" % str(checked["error"]))
		bake_grid = checked["grid"]
		live_grid = checked["live"]
		grid_cells = int(checked["cells"])

	var apply_started: int = Time.get_ticks_usec()
	_hook = WorldLightmapPages.new()
	var result: Dictionary = _hook.apply(bindings, textures)
	_timings["apply_us"] = Time.get_ticks_usec() - apply_started
	_applied = int(result.get("applied", 0))
	if not str(result.get("error", "")).is_empty():
		return _stop(STATE_FAILED, "apply: %s" % str(result["error"]))
	if _applied == 0:
		return _stop(STATE_FAILED, "apply converted no material: %s" % str(result.get("skipped", {})))
	if bake_grid != null:
		var swap_started: int = Time.get_ticks_usec()
		_swap_grid(arena, live_grid, bake_grid, _holder_root(options))
		_timings["grid_swap_us"] = Time.get_ticks_usec() - swap_started
		_grid_state = GRID_READY
		_grid_cells = grid_cells
	_state = STATE_READY
	_timings["begin_us"] = Time.get_ticks_usec() - started
	return status()


## "pages" are listed in bake.json, "applied" materials were swapped, "active" ones still hold a bake
## page; "grid_held" counts holders still holding the bake's grid (0 after `release`).
func status() -> Dictionary:
	var held: int = 0
	for record: Dictionary in _grid_holders:
		var holder: Object = (record["ref"] as WeakRef).get_ref()
		if holder != null and is_same(_held_by(holder, record), _grid):
			held += 1
	var labels: Array[String] = []
	for record: Dictionary in _grid_holders:
		labels.append(str(record["label"]))
	return {
		"state": _state, "dir": _dir, "pages": _pages, "applied": _applied, "error": _error, "source": _source,
		"map_id": _map_id, "active": int(_hook.status()["active"]) if _hook != null else 0,
		"timings": _timings.duplicate(), "released": _released,
		"grid": _grid_state, "grid_cells": _grid_cells, "grid_holders": labels, "grid_held": held,
	}


## Safe to call twice.
func release() -> void:
	if _hook != null:
		_hook.detach()
		_hook = null
	_restore_grid()
	_released = true


func _exit_tree() -> void:
	release()


func _off(reason: String) -> Dictionary:
	_state = STATE_OFF
	_error = reason
	return status()


func _stop(state: String, reason: String) -> Dictionary:
	if _hook != null:
		_hook.detach()
		_hook = null
	_restore_grid()
	_grid_state = GRID_NONE
	_grid_cells = 0
	_state = state
	_error = reason
	push_warning("RT_LIGHTMAPS map=%s state=%s: %s" % [_map_id, state, reason])
	return status()


## {"grid", "live", "cells"}, or {"state", "error"} for the first problem found.
func _read_grid(arena: RefCounted, value: Variant) -> Dictionary:
	if not (value is Dictionary):
		return _grid_refusal(STATE_MISSING, "the entry in %s is not an object" % INDEX_FILE)
	var entry: Dictionary = value
	var file: String = str(entry.get("file", ""))
	if file.is_empty() or file.contains("/") or file.contains("\\") or file.contains(".."):
		return _grid_refusal(STATE_MISSING, "file '%s' is not a file name in the directory" % file)
	var path: String = _dir.path_join(file)
	if not FileAccess.file_exists(path):
		return _grid_refusal(STATE_MISSING, "%s does not exist" % path)
	var listed_sha: String = str(entry.get("sha256", "")).strip_edges().to_lower()
	if listed_sha.is_empty():
		return _grid_refusal(STATE_MISSING, "%s lists no sha256 for %s" % [INDEX_FILE, file])
	var bytes: PackedByteArray = FileAccess.get_file_as_bytes(path)
	if bytes.is_empty():
		return _grid_refusal(STATE_MISSING, "%s cannot be read (%s)" % [path, error_string(FileAccess.get_open_error())])
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	hashing.update(bytes)
	var sha: String = hashing.finish().hex_encode()
	if sha != listed_sha:
		return _grid_refusal(STATE_MISMATCH, "%s has sha256 %s, %s lists %s" % [path, sha.substr(0, 12), INDEX_FILE, listed_sha.substr(0, 12)])
	var grid := MapLightGrid.new()
	var problem: String = grid.load_sidecar(path, MapLoadProfile.SOURCE_UNITS_PER_METRE)
	if not problem.is_empty() or not grid.is_valid():
		return _grid_refusal(STATE_MISSING, "%s is not a valid light grid (%s)" % [path, problem if not problem.is_empty() else "no data"])

	var lighting_value: Variant = arena.get("model_lighting")
	var lighting: Node = lighting_value as Node if lighting_value is Node and is_instance_valid(lighting_value as Node) else null
	if lighting == null:
		return _grid_refusal(STATE_MISMATCH, "the map has no model lighting to take it")
	var live_value: Variant = lighting.get("grid")
	if not (live_value is MapLightGrid) or not (live_value as MapLightGrid).is_valid():
		return _grid_refusal(STATE_MISMATCH, "the map has no valid grid of its own to compare it with")
	var live: MapLightGrid = live_value
	if grid.grid_size != live.grid_size:
		return _grid_refusal(STATE_MISMATCH, "grid_size %s, the map's is %s" % [str(grid.grid_size), str(live.grid_size)])
	if grid.grid_origin != live.grid_origin:
		return _grid_refusal(STATE_MISMATCH, "origin %s, the map's is %s" % [str(grid.grid_origin), str(live.grid_origin)])
	if grid.bounds != live.bounds:
		return _grid_refusal(STATE_MISMATCH, "bounds %s, the map's are %s" % [str(grid.bounds), str(live.bounds)])
	if not is_equal_approx(grid.unit_scale, live.unit_scale):
		return _grid_refusal(STATE_MISMATCH, "unit scale %s, the map's is %s" % [str(grid.unit_scale), str(live.unit_scale)])
	var cells: int = grid.bounds.x * grid.bounds.y * grid.bounds.z
	if int(entry.get("cells", -1)) != cells:
		return _grid_refusal(STATE_MISMATCH, "%s lists %d cells, the grid has %d" % [INDEX_FILE, int(entry.get("cells", -1)), cells])
	if grid.data.size() != cells * GRID_BYTES_PER_CELL or live.data.size() != grid.data.size():
		return _grid_refusal(STATE_MISMATCH, "%d bytes of cells, %d expected, the map's grid has %d" % [grid.data.size(), cells * GRID_BYTES_PER_CELL, live.data.size()])
	for key: String in ["bounds", "grid_size", "origin"]:
		var held: Vector3 = Vector3(grid.bounds) if key == "bounds" else (grid.grid_size if key == "grid_size" else grid.grid_origin)
		if entry.has(key) and not _listed_is(entry[key], held):
			return _grid_refusal(STATE_MISMATCH, "%s lists %s %s, the file holds %s" % [INDEX_FILE, key, str(entry[key]), str(held)])
	return {"grid": grid, "live": live, "cells": cells}


func _grid_refusal(state: String, reason: String) -> Dictionary:
	return {"state": state, "error": reason}


static func _listed_is(value: Variant, held: Vector3) -> bool:
	if not (value is Array) or (value as Array).size() != 3:
		return false
	for axis: int in 3:
		var number: Variant = (value as Array)[axis]
		if not (number is float or number is int) or absf(float(number) - held[axis]) > 0.001:
			return false
	return true


func _holder_root(options: Dictionary) -> Node:
	var given: Variant = options.get("root")
	if given is Node and is_instance_valid(given as Node):
		return given as Node
	return get_parent()


func _swap_grid(arena: RefCounted, live: RefCounted, bake: RefCounted, root: Node) -> void:
	_grid = bake
	_grid_original = live
	_grid_holders.clear()
	_grid_root = weakref(root) if root != null else null
	# The models' own grid first: the setter forgets every answer the model cache holds.
	var lighting: Node = arena.get("model_lighting") as Node
	_retarget(lighting, live, bake, true)
	if root != null:
		_retarget_tree(root, live, bake, true)


## Also restores holders made since under the root (a capsule hook built from the presenter's swapped
## option grid). A holder that now holds a third object is left alone.
func _restore_grid() -> void:
	if _grid == null:
		return
	for record: Dictionary in _grid_holders:
		var holder: Object = (record["ref"] as WeakRef).get_ref()
		if holder == null or not is_same(_held_by(holder, record), _grid):
			continue
		if str(record["kind"]) == "meta":
			holder.set_meta(record["name"] as StringName, _grid_original)
		else:
			holder.set(record["name"] as StringName, _grid_original)
	var root: Node = _grid_root.get_ref() as Node if _grid_root != null else null
	if root != null and is_instance_valid(root):
		_retarget_tree(root, _grid, _grid_original, false)
	_grid = null
	_grid_original = null
	_grid_root = null


static func _held_by(holder: Object, record: Dictionary) -> Variant:
	if str(record["kind"]) == "meta":
		return holder.get_meta(record["name"] as StringName) if holder.has_meta(record["name"] as StringName) else null
	return holder.get(record["name"] as StringName)


func _retarget_tree(root: Node, from: RefCounted, to: RefCounted, record: bool) -> void:
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node != self:
			_retarget(node, from, to, record)
		stack.append_array(node.get_children(true))


## Only a scripted node can carry one of the GRID_PROPERTIES.
func _retarget(node: Node, from: RefCounted, to: RefCounted, record: bool) -> void:
	if node == null or not is_instance_valid(node):
		return
	if node.get_script() != null:
		for name: StringName in GRID_PROPERTIES:
			if is_same(node.get(name), from):
				node.set(name, to)
				if record:
					_record(node, "property", name)
	if node.has_meta(GRID_META) and is_same(node.get_meta(GRID_META), from):
		node.set_meta(GRID_META, to)
		if record:
			_record(node, "meta", GRID_META)


func _record(node: Node, kind: String, name: StringName) -> void:
	for existing: Dictionary in _grid_holders:
		if (existing["ref"] as WeakRef).get_ref() == node and existing["name"] == name and existing["kind"] == kind:
			return
	_grid_holders.append({"ref": weakref(node), "kind": kind, "name": name,
		"label": "%s.%s" % [node.name, name] if kind == "property" else "%s meta %s" % [node.name, name]})
