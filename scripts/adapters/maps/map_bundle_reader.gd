extends Node
## The reader a bundle load leaves on the arena instead of the BSP reader. It answers
## every consumer of the live reader from baked facts; a null reader would pass their
## `is_instance_valid` guards and silently drop doors and breakables. It parses nothing
## and `models` is empty, which is why a capture never takes a bundle.

const MapVisibility = preload("res://scripts/adapters/maps/map_visibility.gd")

## Opened only when the file exists; a package carries no BSP. Nothing reads through it:
## entity ids are spelled from `bsp_path`.
var bsp_file: FileAccess = null
## The path the bundle was baked from, whether or not that file is reachable now.
var bsp_path: String = ""
var entities: Array[Dictionary] = []
var entity_records: Array[Dictionary] = []
var entity_nodes: Array[Node3D] = []
## `TextureRow`s, because consumers use property access a `Dictionary` does not answer.
var textures: Array = []
var models: Array = []
## Only the source-space boxes used by func_smoke; never a partial BSP model table.
## Absent in older bundles, which retain the legacy sidecar fallback.
var smoke_model_bounds: Dictionary = {}
## Null when the bundle does not cull, as on a live load that does not cull.
var visibility: Variant = null
var vis_culler: Variant = null

## Built on first access only: servers, bots and headless tests never read it, and
## building it parses the roots' `.shader` files. Null when the load named no bridge.
var resolver: Object:
	get:
		if _resolver == null and not _resolver_failed:
			_resolver = _build_resolver()
			_resolver_failed = _resolver == null
		return _resolver

var _resolver: Object = null
var _resolver_failed: bool = false
var _material_bridge: Script = null
var _material_roots: Array[String] = []
var _picmip: int = -1
var _texture_filter: String = ""


## The three fields of the live reader's `BSPTexture` that every consumer reads.
class TextureRow extends RefCounted:
	var name: String
	var flags: int
	var content_flags: int

	func _init(row_name: String = "", row_flags: int = 0, row_content_flags: int = 0) -> void:
		name = row_name
		flags = row_flags
		content_flags = row_content_flags


## `config` carries what the arena knows and a bundle does not: `bsp_path`,
## `material_roots`, `material_bridge` (a `Script` or null), `picmip` and
## `texture_filter`. Returns a refusal reason, or "".
func adopt(derived: Dictionary, scene: Node3D, config: Dictionary) -> String:
	name = "MapBSPReader"
	var offered: Variant = config.get("material_bridge", null)
	_material_bridge = offered as Script if offered is Script else null
	for root: Variant in config.get("material_roots", []):
		_material_roots.append(str(root))
	_picmip = int(config.get("picmip", -1))
	_texture_filter = str(config.get("texture_filter", ""))
	bsp_path = str(config.get("bsp_path", ""))
	# The file is optional, the path is not: without it every entity id would be ":N".
	if bsp_path.is_empty():
		return "mapbundle_bsp_path_missing"
	bsp_file = FileAccess.open(bsp_path, FileAccess.READ)
	for raw: Variant in derived.get("entity_records", []):
		entity_records.append(raw as Dictionary)
	var smoke_failure := _restore_smoke_bounds(derived)
	if not smoke_failure.is_empty():
		return smoke_failure
	_rebuild_textures(derived.get("textures", []))
	var failure := _restore_entity_bodies(derived.get("entity_bodies", []), scene)
	if not failure.is_empty():
		return failure
	failure = _restore_flares(derived.get("flares", {}) as Dictionary, scene)
	if not failure.is_empty():
		return failure
	return _restore_culler(derived.get("vis_culling", {}) as Dictionary, scene)


## Optional additive bundle fact. When offered it must cover exactly the smoke models,
## with native, finite, ordered vectors. A malformed fact must not silently drop smoke.
func _restore_smoke_bounds(derived: Dictionary) -> String:
	smoke_model_bounds = {}
	if not derived.has("smoke_model_bounds"):
		return ""
	var offered: Variant = derived["smoke_model_bounds"]
	if not offered is Dictionary:
		return "mapbundle_smoke_bounds_invalid"
	var wanted: Dictionary = {}
	for record: Dictionary in entity_records:
		var fields: Dictionary = record.get("fields", {})
		if _smoke_field(fields, "classname").to_lower() != "func_smoke":
			continue
		var model := _smoke_field(fields, "model")
		if model.begins_with("*") and model.substr(1).is_valid_int() and model.substr(1).to_int() >= 1:
			wanted[model.substr(1).to_int()] = true
	if (offered as Dictionary).size() != wanted.size():
		return "mapbundle_smoke_bounds_invalid"
	for key: Variant in offered:
		var box: Variant = offered[key]
		if not key is int or not wanted.has(key) or not box is Array or (box as Array).size() != 2:
			return "mapbundle_smoke_bounds_invalid"
		if not box[0] is Vector3 or not box[1] is Vector3:
			return "mapbundle_smoke_bounds_invalid"
		var low: Vector3 = box[0]
		var high: Vector3 = box[1]
		if not low.is_finite() or not high.is_finite() or low.x > high.x or low.y > high.y or low.z > high.z:
			return "mapbundle_smoke_bounds_invalid"
	smoke_model_bounds = (offered as Dictionary).duplicate(true)
	return ""


## Match the source entity reader and smoke baker's case-insensitive field lookup.
static func _smoke_field(fields: Dictionary, key: String) -> String:
	if fields.has(key):
		return str(fields[key])
	for field: Variant in fields:
		if str(field).to_lower() == key:
			return str(fields[field])
	return ""


## The culler's state is plain `var`s, lost by packing; left empty it would silently
## draw the whole map. A node or holder the tree lacks refuses the bundle.
func _restore_culler(baked: Dictionary, scene: Node3D) -> String:
	if baked.is_empty():
		return ""
	var node := scene.get_node_or_null(NodePath(str(baked.get("path", "")))) as Node3D
	if node == null or not node.has_method(&"restore_registration"):
		return "mapbundle_vis_culler_missing"
	var tables := MapVisibility.new()
	var reason := tables.from_facts(baked.get("visibility", {}) as Dictionary)
	if not reason.is_empty():
		return "mapbundle_vis_tables_invalid_%s" % reason
	node.call("configure", tables, scene, float(baked.get("unit_scale", 32.0)))
	var missing := str(node.call("restore_registration", baked.get("registration", {}), scene))
	if not missing.is_empty():
		return "mapbundle_%s" % missing
	visibility = tables
	vis_culler = node
	return ""


## `map_flares.gd` keeps its state in plain `var`s, lost by packing. The sprites are
## already in the tree, so the settings are relinked to them; `add_flare` would double them.
func _restore_flares(baked: Dictionary, scene: Node3D) -> String:
	if baked.is_empty():
		return ""
	var node := scene.get_node_or_null(NodePath(str(baked.get("path", "")))) as Node3D
	if node == null:
		return "mapbundle_flare_node_missing"
	node.set("unit_scale", float(baked.get("unit_scale", 32.0)))
	node.set("texture_filter", str(baked.get("texture_filter", "filter_linear_mipmap")))
	var settings: Array = baked.get("flares", [])
	var restored: Array[Dictionary] = []
	for index: int in settings.size():
		var sprite := node.get_node_or_null(NodePath("FlareGlow%d" % index)) as MeshInstance3D
		if sprite == null:
			return "mapbundle_flare_sprite_missing_%d" % index
		var row: Dictionary = (settings[index] as Dictionary).duplicate()
		row["sprite"] = sprite
		row["material"] = sprite.material_override
		restored.append(row)
		if index == 0 and sprite.material_override is ShaderMaterial:
			var material := sprite.material_override as ShaderMaterial
			node.set("flare_texture", material.get_shader_parameter("flare_texture"))
			# The cached sprite shader `add_flare` would have filled.
			node.set("_shader", material.shader)
	node.set("_flares", restored)
	node.call("set_occluders", baked.get("occluders", []))
	return ""


func _build_resolver() -> Object:
	if _material_bridge == null:
		# Once: the getter remembers the failure.
		push_warning("map_bundle_reader: a resolver was asked of a bundle load whose extension named no material bridge")
		return null
	var made: Object = _material_bridge.new(_material_roots)
	if made == null:
		return null
	if _picmip >= 0:
		made.set("picmip", _picmip)
	if not _texture_filter.is_empty():
		made.set("texture_filter", _texture_filter)
	return made


## In table order. A missing field reads as an empty name or zero flags.
func _rebuild_textures(rows: Array) -> void:
	for raw: Variant in rows:
		var row := raw as Dictionary
		textures.append(TextureRow.new(str(row.get("name", "")), int(row.get("flags", 0)),
			int(row.get("content_flags", 0))))


## `map_entity_body.gd`'s fields are plain `var`s, lost by packing; they go back through
## the body's own `configure`, which also re-tags the colliders.
func _restore_entity_bodies(rows: Array, scene: Node3D) -> String:
	for raw: Variant in rows:
		var row := raw as Dictionary
		var node := scene.get_node_or_null(NodePath(str(row.get("path", "")))) as Node3D
		if node == null:
			return "mapbundle_entity_body_missing_%s" % str(row.get("path", ""))
		if not node.has_method(&"configure"):
			return "mapbundle_entity_body_unscripted_%s" % str(row.get("path", ""))
		var hulls: Array[Shape3D] = []
		for raw_points: Variant in row.get("trigger_hulls", []):
			var shape := ConvexPolygonShape3D.new()
			var points: PackedVector3Array = raw_points
			shape.points = points
			hulls.append(shape)
		node.set("trigger_shapes", hulls)
		node.set("material_hint", str(row.get("material_hint", "unknown")))
		var fields: Dictionary = row.get("source_fields", {})
		var bounds: AABB = row.get("bounds_source", AABB())
		node.call("configure", str(row.get("entity_id", "")), fields, bounds)
		# `configure` resets the hint it does not know about, so it goes back afterwards.
		node.set("material_hint", str(row.get("material_hint", "unknown")))
		entity_nodes.append(node)
	return ""


## What a bake must write down for `adopt`. Node paths are relative to `geometry`.
static func bakeable_facts(reader: Node, geometry: Node3D) -> Dictionary:
	var rows: Array = []
	var nodes: Variant = reader.get("entity_nodes")
	if nodes is Array:
		for raw: Variant in nodes as Array:
			var node := raw as Node3D
			if node == null or not geometry.is_ancestor_of(node):
				continue
			var hulls: Array = []
			var shapes: Variant = node.get("trigger_shapes")
			if shapes is Array:
				for shape: Variant in shapes as Array:
					var convex := shape as ConvexPolygonShape3D
					if convex != null:
						hulls.append(convex.points)
			rows.append({
				"path": String(geometry.get_path_to(node)),
				"entity_id": str(node.get("entity_id")),
				"source_fields": node.get("source_fields"),
				"bounds_source": node.get("bounds_source"),
				"material_hint": str(node.get("material_hint")),
				"trigger_hulls": hulls,
			})
	var texture_rows: Array = []
	var texture_list: Variant = reader.get("textures")
	if texture_list is Array:
		for raw: Variant in texture_list as Array:
			if raw == null:
				continue
			texture_rows.append({
				"name": str(raw.get("name")),
				"flags": int(raw.get("flags")),
				"content_flags": int(raw.get("content_flags")),
			})
	var records: Array = []
	var record_list: Variant = reader.get("entity_records")
	if record_list is Array:
		for raw: Variant in record_list as Array:
			records.append(raw as Dictionary)
	return {
		"entity_bodies": rows, "textures": texture_rows, "entity_records": records,
		"flares": flare_facts(geometry),
		"vis_culling": culler_facts(reader, geometry),
	}


## Empty when the load built no culler.
static func culler_facts(reader: Node, geometry: Node3D) -> Dictionary:
	var culler: Variant = reader.get("vis_culler")
	var tables: Variant = reader.get("visibility")
	if not is_instance_valid(culler) or tables == null or not geometry.is_ancestor_of(culler as Node):
		return {}
	var node := culler as Node3D
	return {
		"path": String(geometry.get_path_to(node)),
		"unit_scale": float(node.get("source_units_per_metre")),
		"visibility": (tables as Object).call("to_facts"),
		"registration": node.call("registration", geometry),
	}


## Empty for a map with no `func_flare`. Node references are dropped and found again
## by name on adoption.
static func flare_facts(geometry: Node3D) -> Dictionary:
	var node := geometry.find_child("MapFlareGlows", true, false) as Node3D
	if node == null:
		return {}
	var settings: Array = []
	var live: Variant = node.get("_flares")
	if live is Array:
		for raw: Variant in live as Array:
			var row: Dictionary = (raw as Dictionary).duplicate()
			row.erase("sprite")
			row.erase("material")
			settings.append(row)
	return {
		"path": String(geometry.get_path_to(node)),
		"unit_scale": float(node.get("unit_scale")),
		"texture_filter": str(node.get("texture_filter")),
		"flares": settings,
		"occluders": node.get("_occluder_planes"),
	}
