# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived item drawing: SG 1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# cgame/cg_ents.c CG_Item, cgame/cg_weapons.c CG_RegisterWeapon, cgame/cg_public.h
# COINS/BILLS, cgame/cg_main.c, renderer/tr_shade_calc.c RB_CalcDiffuseColor,
# q_math.c AnglesToAxis. Copyright 1999-2005 Id Software; 2000-2003 Iron Claw;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; without warranty.
extends RefCounted
## Map-placed pickups as the original's renderer draws them in a reference capture:
## how they are posed, which model, and how the model is lit. Which items spawn and where
## they rest are rules of `map_item_rules.gd`; new callers use that file directly.

const MapEntityBody = preload("res://scripts/adapters/maps/map_entity_body.gd")
const ByteOutput = preload("res://scripts/presentation/maps/map_byte_output.gd")
const Rules = preload("res://scripts/domain/maps/map_item_rules.gd")
const ContentAliases = preload("res://scripts/domain/content/content_aliases.gd")
const ContentCatalogue = preload("res://scripts/adapters/content/content_catalogue.gd")
const ContentServices = preload("res://scripts/adapters/content/content_services.gd")

## The lane spelling of the catalogue's manifest and model payloads. In an installed store
## these are aliases the resolver translates, not paths anyone opens.
const CATALOGUE_MANIFEST := "res://assets/_restricted_derivatives/asset_catalogue/manifest.json"
const CATALOGUE_MODELS := "res://assets/_restricted_derivatives/asset_catalogue/models/"

const ITEMS := Rules.ITEMS
const COINS := Rules.COINS
const BILLS := Rules.BILLS
const COINS_MODEL := Rules.COINS_MODEL
const BILLS_MODEL := Rules.BILLS_MODEL
const DEFAULT_MONEY := Rules.DEFAULT_MONEY
const UNPREDICTABLE_MONEY_YAW := Rules.UNPREDICTABLE_MONEY_YAW
const GT_FFA := Rules.GT_FFA
const GT_SINGLE_PLAYER := Rules.GT_SINGLE_PLAYER
const GT_TEAM := Rules.GT_TEAM
const GT_RTP := Rules.GT_RTP
const GT_BR := Rules.GT_BR
const GAMETYPE_NAMES := Rules.GAMETYPE_NAMES


static func capture_gametype(map_id: String) -> int:
	return Rules.capture_gametype(map_id)


static func spawns_in_free_for_all(fields: Dictionary) -> bool:
	return Rules.spawns_in_free_for_all(fields)


static func spawns_in_gametype(fields: Dictionary, gametype: int) -> bool:
	return Rules.spawns_in_gametype(fields, gametype)


static func item_box(classname: String) -> Dictionary:
	return Rules.item_box(classname)


static func money_model(count: int) -> String:
	return Rules.money_model(count)


static func money_count(fields: Dictionary) -> int:
	return Rules.money_count(fields)


static func blocks_item_drop(fields: Dictionary) -> bool:
	return Rules.blocks_item_drop(fields)


static func rest_origin(world: RefCounted, classname: String, origin: Vector3) -> Dictionary:
	return Rules.rest_origin(world, classname, origin)


## AnglesToAxis (q_math.c) for pitch/yaw/roll in degrees: forward, left, up.
static func angles_to_axis(angles: Vector3) -> Array[Vector3]:
	var pitch := deg_to_rad(angles.x)
	var yaw := deg_to_rad(angles.y)
	var roll := deg_to_rad(angles.z)
	var sy := sin(yaw)
	var cy := cos(yaw)
	var sp := sin(pitch)
	var cp := cos(pitch)
	var sr := sin(roll)
	var cr := cos(roll)
	var forward := Vector3(cp * cy, cp * sy, -sp)
	var right := Vector3(-1 * sr * sp * cy + -1 * cr * -sy, -1 * sr * sp * sy + -1 * cr * cy, -1 * sr * cp)
	var up := Vector3(cr * sp * cy + -sr * -sy, cr * sp * sy + -sr * cy, cr * cp)
	return [forward, -right, up]


## CG_Item's pose for an item resting at `origin`: {"model", "axis" (three scaled
## source vectors), "origin"}. `bounds` is the model's first-frame box in source units,
## which CG_RegisterWeapon turns into the weapon's midpoint.
static func pose(classname: String, fields: Dictionary, origin: Vector3, bounds: AABB) -> Dictionary:
	var entry: Array = ITEMS[classname]
	var kind := str(entry[1])
	var tag := str(entry[2])
	var model := str(entry[0])
	var angles := Vector3.ZERO
	if item_box(classname).roll:
		angles.z = 90.0
	if classname == "pickup_money":
		angles.y = UNPREDICTABLE_MONEY_YAW
		model = money_model(money_count(fields))
	var axis := angles_to_axis(angles)
	var placed := origin
	if kind == "IT_WEAPON":
		var shrink := 0.7 if tag == "WP_DYNAMITE" else (0.65 if tag == "WP_MOLOTOV" else 1.0)
		for index in range(3):
			axis[index] *= shrink
		# The weapon's origin is where it attaches to a hand; centre it on its midpoint.
		var midpoint := bounds.get_center()
		placed -= axis[0] * midpoint.x + axis[1] * midpoint.y + axis[2] * midpoint.z
		# Weapons are drawn half as large again as items.
		for index in range(3):
			axis[index] *= 1.5
	return {"model": model, "axis": axis, "origin": placed}


## RB_CalcDiffuseColor for one vertex with model-space normal `normal`. The light
## direction goes into model space through the scaled axes, so a scaled item takes its
## directed light scaled as well, as the original does.
static func diffuse(normal: Vector3, light: Dictionary, axis: Array[Vector3]) -> Color:
	var direction: Vector3 = light.direction
	var local := Vector3(direction.dot(axis[0]), direction.dot(axis[1]), direction.dot(axis[2]))
	var incoming := normal.dot(local)
	var ambient: Vector3 = light.ambient
	if incoming <= 0.0:
		return Color(floorf(ambient.x) / 255.0, floorf(ambient.y) / 255.0, floorf(ambient.z) / 255.0)
	var directed: Vector3 = light.directed
	var lit := (ambient + directed * incoming).floor().min(Vector3.ONE * 255.0)
	return Color(lit.x / 255.0, lit.y / 255.0, lit.z / 255.0)


## Model source path (lower case) -> runtime payload path in the lane spelling, which
## `load_payload` takes as it is. The default path with a content selection reads the
## process's own catalogue (`ContentCatalogue.manifest()`); without one (the map worker,
## no autoload) it reads the lane file raw and asks nothing of the content layer. Any
## other path is the caller's own file, read raw.
static func catalogue_index(path: String = CATALOGUE_MANIFEST) -> Dictionary:
	if path == CATALOGUE_MANIFEST and ContentServices.is_selected():
		return _index_of(ContentCatalogue.manifest())
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {}
	var manifest: Variant = JSON.parse_string(file.get_as_text())
	if not manifest is Dictionary:
		return {}
	return _index_of(manifest as Dictionary)


static func _index_of(manifest: Dictionary) -> Dictionary:
	var index := {}
	for entry: Variant in manifest.get("entries", []):
		if not entry is Dictionary:
			continue
		var runtime: Dictionary = (entry as Dictionary).get("runtime", {})
		var payload := str(runtime.get("path", ""))
		if str(runtime.get("kind", "")) == "md3-json-v1" and payload.begins_with(CATALOGUE_MODELS):
			index[str(entry.get("source_path", "")).to_lower()] = payload
	return index


## The model payload at `path`, or `{}`. With a content selection, a path in
## `CATALOGUE_MODELS` is a `model_payload` asset the resolver finds; any other path, or any
## path without a selection, is opened as it stands.
static func load_payload(path: String) -> Dictionary:
	if _is_payload_asset(path):
		var resolver := ContentServices.resolver()
		var location := resolver.resolve_legacy_path(path, ContentAliases.KIND_MODEL_PAYLOAD)
		if location == null:
			return {}
		var parsed: Variant = JSON.parse_string(resolver.read_bytes(location).get_string_from_utf8())
		return parsed if parsed is Dictionary else {}
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {}
	var payload: Variant = JSON.parse_string(file.get_as_text())
	return payload if payload is Dictionary else {}


## Why `load_payload(path)` found nothing, so "this store does not carry it" and "the
## catalogue never named it" can be told apart. "" unless the process runs on an
## installed store. An empty `path` means `catalogue_index` had no payload for the model.
static func payload_refusal(path: String) -> String:
	if not ContentServices.is_selected() or ContentServices.mode() != ContentServices.MODE_INSTALLED:
		return ""
	if path.is_empty():
		return "not in the catalogue"
	if not _is_payload_asset(path):
		return "not a catalogue payload path"
	# Ask again, so the answer does not depend on `load_payload` having run first; an
	# identical refusal is recorded once.
	var resolver := ContentServices.resolver()
	resolver.resolve_legacy_path(path, ContentAliases.KIND_MODEL_PAYLOAD)
	var reason := resolver.refusal_for(path)
	return reason if not reason.is_empty() else "no refusal kept"


static func _is_payload_asset(path: String) -> bool:
	return path.begins_with(CATALOGUE_MODELS) and not path.contains("..") and ContentServices.is_selected()


## The catalogue stores MD3 points as (x, z, -y); undo that to get source units.
static func payload_to_source(value: Array) -> Vector3:
	return Vector3(float(value[0]), -float(value[2]), float(value[1]))


## First-frame bounds in source units (trap_R_ModelBounds reads frame 0).
static func payload_bounds(payload: Dictionary) -> AABB:
	var frames: Array = payload.get("frames", [])
	if frames.is_empty():
		return AABB()
	var frame: Dictionary = frames[0]
	var low := payload_to_source(frame.get("bounds_min", [0, 0, 0]))
	var high := payload_to_source(frame.get("bounds_max", [0, 0, 0]))
	return AABB(low.min(high), (high - low).abs())


## One MeshInstance3D per model surface, in the map's Godot space, coloured per
## vertex by `light`. `textures` resolves an MD3 shader name to its image.
static func build_meshes(payload: Dictionary, placed: Dictionary, light: Dictionary, textures: Callable, shader: Shader) -> Array[Node3D]:
	var meshes: Array[Node3D] = []
	var axis: Array[Vector3] = placed.axis
	var origin: Vector3 = placed.origin
	for surface_value: Variant in payload.get("surfaces", []):
		var surface := surface_value as Dictionary
		var frames: Array = surface.get("frames", [])
		if frames.is_empty():
			continue
		var points: Array = frames[0]
		var vertices := PackedVector3Array()
		var colors := PackedColorArray()
		for point: Array in points:
			var position := payload_to_source(point.slice(0, 3))
			var normal := payload_to_source(point.slice(3, 6))
			vertices.append(MapEntityBody.to_godot(origin + axis[0] * position.x + axis[1] * position.y + axis[2] * position.z))
			colors.append(diffuse(normal, light, axis))
		var uvs := PackedVector2Array()
		for uv: Array in surface.get("uv", []):
			uvs.append(Vector2(float(uv[0]), float(uv[1])))
		var indices := PackedInt32Array()
		for triangle: Array in surface.get("triangles", []):
			for corner: Variant in triangle:
				indices.append(int(corner))
		if vertices.is_empty() or indices.is_empty() or uvs.size() != vertices.size():
			continue
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = vertices
		arrays[Mesh.ARRAY_COLOR] = colors
		arrays[Mesh.ARRAY_TEX_UV] = uvs
		arrays[Mesh.ARRAY_INDEX] = indices
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var material := ShaderMaterial.new()
		material.shader = shader
		# The catalogue keeps each MD3 shader as {"name", "index"}; the surface draws
		# with its first.
		var shaders: Array = surface.get("shaders", [])
		var shader_name := ""
		if not shaders.is_empty():
			shader_name = str((shaders[0] as Dictionary).get("name", "")) if shaders[0] is Dictionary else str(shaders[0])
		var texture: Variant = textures.call(shader_name) if not shader_name.is_empty() else null
		if texture != null:
			material.set_shader_parameter("albedo_texture", texture)
		var instance := MeshInstance3D.new()
		instance.name = str(surface.get("name", "surface"))
		instance.mesh = mesh
		instance.material_override = material
		instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		meshes.append(instance)
	return meshes


## The default shader R_FindShader gives a model surface with no script: one stage,
## `rgbGen lightingDiffuse`, front-sided.
static func model_shader(texture_filter: String) -> Shader:
	var shader := Shader.new()
	shader.code = "shader_type spatial;\nrender_mode unshaded, cull_back;\n" \
		+ ByteOutput.declarations() \
		+ "uniform sampler2D albedo_texture : source_color, hint_default_white, %s, repeat_enable;\n" % texture_filter \
		+ "void fragment() { ALBEDO = texture(albedo_texture, UV).rgb * COLOR.rgb; %s}\n" % ByteOutput.fragment_tail()
	return shader
