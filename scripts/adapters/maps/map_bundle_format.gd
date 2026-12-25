extends RefCounted
## The `.mapbundle` container, keyed so a stale one is never served. Every map load asks it
## for the keys and the bundle, and reads the BSP live when it refuses.

## `"res"` is byte-exact; `"blob"` can land octahedral normals one quantisation bucket over.
static var mesh_mode: String = "res"

## `"packedscene"` or the hand-rolled `"blob"` node table, kept for comparison.
static var payload_mode: String = "packedscene"

const LAYERED_META := &"sg_bundle_layered"

## Spelled only here, the one place this adapter and the presentation stage may both name.
const LAYER_FRAMES_META := &"sg_layer_frames"

const MapTextureStore = preload("res://scripts/adapters/maps/map_texture_store.gd")

## "SGMB", little-endian.
const MAGIC: int = 0x424D4753
## An older bundle is refused by name, never half-read: its keys cannot be compared.
const SCHEMA_VERSION: int = 3

## Every tracked file whose bytes can change a bundle; with `BAKE_EXCLUDED` it partitions the
## bake's closure exactly. Here, not in the tool, so the loader and the bake compute one key.
const BAKE_SOURCES: Array[String] = [
	"res://scripts/adapters/maps/map_bundle_format.gd",
	"res://tools/maps/map_bundle_tool.gd",
	"res://scripts/adapters/maps/map_texture_store.gd",
	"res://scripts/adapters/maps/map_bundle_reader.gd",
	"res://scripts/presentation/maps/map_smoke_emitters.gd",
	"res://scripts/adapters/maps/map_arena.gd",
	"res://scripts/adapters/maps/map_load_profile.gd",
	"res://scripts/adapters/arenas/arena_definition.gd",
	"res://scripts/adapters/maps/map_entity_parser.gd",
	"res://scripts/adapters/maps/map_entity_body.gd",
	# Reached from both the structure and the spawn side, so structure, the safe side.
	"res://scripts/domain/space/source_axes.gd",
	# Both sides too. The environment itself is not in the key.
	"res://scripts/adapters/settings/dev_switches.gd",
	"res://scripts/adapters/maps/map_brush_hulls.gd",
	"res://scripts/adapters/maps/map_visibility.gd",
	"res://scripts/presentation/maps/map_patch_grid.gd",
	"res://scripts/presentation/maps/map_patch_lod.gd",
	"res://scripts/presentation/maps/map_materials.gd",
	"res://scripts/presentation/maps/map_additive_stages.gd",
	"res://scripts/presentation/maps/map_blend_stages.gd",
	"res://scripts/presentation/maps/map_layered_stages.gd",
	"res://scripts/presentation/maps/map_transparent_stages.gd",
	"res://scripts/presentation/maps/map_deform_stages.gd",
	"res://scripts/presentation/maps/map_glow_stages.gd",
	"res://scripts/presentation/maps/map_vertex_lighting.gd",
	"res://scripts/presentation/maps/map_lighting.gd",
	"res://scripts/presentation/maps/map_byte_output.gd",
	"res://scripts/presentation/maps/byte_output.gdshaderinc",
	"res://scripts/presentation/maps/map_flares.gd",
	"res://scripts/presentation/maps/map_vis_culler.gd",
	"res://scripts/domain/maps/map_farclip_rules.gd",
	"res://scripts/domain/maps/map_area_rules.gd",
	"res://scripts/presentation/maps/map_fog_stages.gd",
	# Each only extends the adapters script, but code added here would change a bundle.
	"res://scripts/presentation/maps/map_brush_hulls.gd",
	"res://scripts/presentation/maps/map_visibility.gd",
	"res://scripts/adapters/maps/water_volume.gd",
	"res://scenes/maps/water_volume.tscn",
	"res://scenes/maps/slime_volume.tscn",
	"res://scenes/maps/lava_volume.tscn",
	"res://scripts/domain/maps/map_item_rules.gd",
	"res://scripts/adapters/maps/map_entity_items.gd",
	"res://scripts/adapters/maps/map_item_brush_world.gd",
	"res://scripts/adapters/maps/map_spawn_probe.gd",
	"res://scripts/domain/movement/movement_profile.gd",
	# The one configuration file in the key: it shapes the probe body.
	"res://config/movement.cfg",
	"res://scripts/domain/movement/movement_settings.gd",
	"res://scripts/adapters/movement/movement_settings_loader.gd",
	"res://scripts/domain/movement/source_pmove.gd",
	"res://scripts/domain/movement/source_pmove_bridge.gd",
	"res://scripts/adapters/movement/player_body.gd",
	"res://scripts/adapters/movement/body_ground_probe.gd",
	"res://scripts/adapters/movement/body_world_recovery.gd",
	"res://scripts/adapters/movement/body_velocity_bookkeeping.gd",
	"res://scripts/adapters/movement/body_eye_pose.gd",
	"res://scripts/adapters/movement/body_aim_rig.gd",
	"res://scripts/adapters/movement/body_view_between_ticks.gd",
	"res://scripts/domain/movement/movement_command.gd",
	"res://scripts/domain/movement/movement_rules.gd",
	"res://scripts/domain/movement/movement_state.gd",
	"res://scripts/domain/movement/water_movement_rules.gd",
	"res://scripts/domain/movement/lean_rules.gd",
	"res://scripts/domain/movement/lean_settings.gd",
	"res://scripts/adapters/movement/lean_settings_loader.gd",
	"res://scripts/adapters/input/key_binding_codec.gd",
	"res://scripts/domain/settings/bounded_config.gd",
	"res://scripts/adapters/movement/water_presence.gd",
	"res://scripts/adapters/movement/water_query.gd",
	"res://scripts/adapters/movement/ladder_presence.gd",
	"res://scripts/domain/maps/map_ladder_rules.gd",
]

## Nothing leaves the key by being forgotten, only by being named here with a reason.
const BAKE_EXCLUDED: Dictionary = {
	"res://scripts/adapters/maps/map_load_extension.gd": "the seam a host draws through; its hooks do nothing, a bake sets none, and what it asks for (the sky, the light grid, the speakers) is built outside the bundle",
	"res://scripts/domain/maps/escape_zones.gd": "rebuilt by _index_escapes on both paths",
	"res://scripts/domain/maps/spawn_provenance.gd": "applied over the baked pool; _report_spawn_filter recomputes it",
	"res://scripts/domain/maps/spawn_selection.gd": "read by choose_spawn at run time, never baked",
	"res://scripts/adapters/maps/navgraph_navigation.gd": "configure_navigation runs after the load",
	"res://scripts/adapters/maps/unrouted_navigation.gd": "configure_navigation runs after the load",
	"res://scripts/adapters/navigation/greybox_navigation.gd": "configure_navigation runs after the load",
	"res://scripts/gameplay/contracts/arena.gd": "the arena contract arena_definition.gd extends: four field defaults the load overwrites on both paths (geometry, world_min_y from world_bounds) and answers a match asks after the load; a bake calls none of them and records none of its defaults",
	"res://scripts/adapters/files/tagged_file.gd": "reached through navgraph_navigation.gd for the graph file's header; configure_navigation runs after the load, and a bundle's own header does not use it",
	"res://scripts/domain/aim/aim_debug_views.gd": "probe body's presentation; a probe draws nothing",
	"res://scripts/domain/aim/aim_settings.gd": "probe body's aim; apply_aim moves no body",
	"res://scripts/adapters/aim/aim_settings_loader.gd": "probe body's aim; apply_aim moves no body",
	"res://scripts/domain/aim/recoil_tuning.gd": "probe body's aim; a probe never fires",
	"res://scripts/domain/aim/boxed_free_aim.gd": "probe body's aim; apply_aim moves no body",
	"res://scripts/adapters/aim/eye_pivot.gd": "probe body's camera; a probe reads no eye",
	"res://scripts/domain/weapons/scope_optics.gd": "probe body's weapon; a probe never fires",
	"res://materials/liquids/water_02.material": "named by the pinned addon's own default; no such file in this checkout",
	"res://config/aiming.cfg": "probe body's aim; apply_aim moves no body (the same reason as aim_settings.gd, whose file this is)",
	"res://config/lean.cfg": "the probe's commands never ask for a lean (MovementCommand.lean is 0 and _advance_lean returns at once for such a body), and a lean tips the eye, never the feet; lean_settings.gd is hashed for the code it carries, not for these values",
}

## The part of `BAKE_SOURCES` reached only through the spawn probe; a file feeding both is structure.
const SPAWN_SOURCES: Array[String] = [
	"res://scripts/adapters/maps/map_spawn_probe.gd",
	"res://scripts/domain/movement/movement_profile.gd",
	"res://config/movement.cfg",
	"res://scripts/domain/movement/movement_settings.gd",
	"res://scripts/adapters/movement/movement_settings_loader.gd",
	"res://scripts/domain/movement/source_pmove.gd",
	"res://scripts/domain/movement/source_pmove_bridge.gd",
	"res://scripts/adapters/movement/player_body.gd",
	"res://scripts/adapters/movement/body_ground_probe.gd",
	"res://scripts/adapters/movement/body_world_recovery.gd",
	"res://scripts/adapters/movement/body_velocity_bookkeeping.gd",
	"res://scripts/adapters/movement/body_eye_pose.gd",
	"res://scripts/adapters/movement/body_aim_rig.gd",
	"res://scripts/adapters/movement/body_view_between_ticks.gd",
	"res://scripts/domain/movement/movement_command.gd",
	"res://scripts/domain/movement/movement_rules.gd",
	"res://scripts/domain/movement/movement_state.gd",
	"res://scripts/domain/movement/lean_rules.gd",
	"res://scripts/domain/movement/lean_settings.gd",
	"res://scripts/adapters/movement/lean_settings_loader.gd",
	"res://scripts/adapters/input/key_binding_codec.gd",
	"res://scripts/domain/settings/bounded_config.gd",
	"res://scripts/adapters/movement/water_presence.gd",
	"res://scripts/adapters/movement/water_query.gd",
	"res://scripts/adapters/movement/ladder_presence.gd",
	"res://scripts/domain/maps/map_ladder_rules.gd",
]

## The only spawn files a structure file may name, each with why that cannot change structure.
const SPAWN_ENTRY_POINTS: Dictionary = {
	"res://scripts/adapters/maps/map_spawn_probe.gd": "map_arena.gd runs it in prepare_spawns, whose output is the spawn pool and nothing else",
	"res://scripts/adapters/movement/movement_settings_loader.gd": "map_arena.gd and arena_definition.gd read the standing box and min_walk_normal for choose_spawn and choose_team_spawn; navgraph_navigation.gd (excluded, configured after the load) reads it too; no baked structural fact reads it",
}

## The tracked roots; the manifest's resources and `dependencies[]` are the private ones.
const CLOSURE_ROOTS: Array[String] = [
	"res://scripts/adapters/maps/map_bundle_format.gd",
	"res://tools/maps/map_bundle_tool.gd",
	"res://scripts/adapters/maps/map_texture_store.gd",
	"res://scripts/adapters/maps/map_bundle_reader.gd",
	"res://scripts/adapters/maps/map_arena.gd",
	# A load builds its resolver from this file, not the staged copy: a stale bridge refuses.
	"res://scripts/presentation/maps/map_materials.gd",
]

## Node classes the blob payload records natively; any other is packed whole.
const SUPPORTED_CLASSES: Array[String] = [
	"Node3D", "StaticBody3D", "Area3D", "CollisionShape3D", "MeshInstance3D",
]


## `overrides` maps a path to bytes hashed instead of the file's, so nothing writes the checkout.
static func pipeline_key(manifest: Dictionary, extra_paths: Array[String],
		overrides: Dictionary = {}) -> String:
	var lines := PackedStringArray()
	for prefix: String in ["reader", "material", "tool_reader", "tool_scene", "tool_math"]:
		var resource := str(manifest.get(prefix + "_resource", ""))
		lines.append("%s:%s" % [resource, str(manifest.get(prefix + "_sha256", ""))])
	# The field is `dependencies`; a `files` key would read as empty and hash no code.
	for raw: Variant in manifest.get("dependencies", []):
		var dependency := raw as Dictionary
		if dependency == null:
			continue
		lines.append("%s:%s" % [str(dependency.get("resource", "")), str(dependency.get("sha256", ""))])
	lines.append_array(_source_lines(extra_paths, overrides))
	return _digest_lines(lines)


static func structure_key(manifest: Dictionary, overrides: Dictionary = {}) -> String:
	return pipeline_key(manifest, structure_sources(), overrides)


## No manifest line: a structure mismatch refuses the whole bundle before this is compared.
static func spawn_key(overrides: Dictionary = {}) -> String:
	return sources_key(SPAWN_SOURCES, overrides)


static func sources_key(paths: Array[String], overrides: Dictionary = {}) -> String:
	return _digest_lines(_source_lines(paths, overrides))


static func structure_sources() -> Array[String]:
	var found: Array[String] = []
	for path: String in BAKE_SOURCES:
		if not SPAWN_SOURCES.has(path):
			found.append(path)
	return found


static func _source_lines(paths: Array[String], overrides: Dictionary) -> PackedStringArray:
	var lines := PackedStringArray()
	for path: String in paths:
		var digest := ""
		if overrides.has(path):
			digest = bytes_digest(path, overrides[path] as PackedByteArray)
		else:
			digest = source_digest(path)
		lines.append("%s:%s" % [path, digest])
	return lines


static func _digest_lines(lines: PackedStringArray) -> String:
	var sorted: Array = Array(lines)
	sorted.sort()
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	context.update(("\n".join(PackedStringArray(sorted))).to_utf8_buffer())
	return context.finish().hex_encode()


const _LINE_COMMENT_MARKERS: Dictionary[String, String] = {"cfg": ";", "gdshader": "//", "gdshaderinc": "//"}

## Keyed by suffix and raw SHA-256, so a file edited mid-process is a new entry, never a stale one.
static var _normalised_by_raw: Dictionary = {}


## "" for a missing file.
static func source_digest(path: String) -> String:
	var raw := FileAccess.get_sha256(path)
	var suffix := path.get_extension()
	if raw.is_empty() or (suffix != "gd" and not _LINE_COMMENT_MARKERS.has(suffix)):
		return raw
	var entry := suffix + ":" + raw
	if not _normalised_by_raw.has(entry):
		_normalised_by_raw[entry] = bytes_digest(path, FileAccess.get_file_as_bytes(path))
	return str(_normalised_by_raw[entry])


static func bytes_digest(path: String, data: PackedByteArray) -> String:
	var normalised: Variant = _normalised_text(path, data)
	if normalised != null:
		return str(normalised).sha256_text()
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	context.update(data)
	return context.finish().hex_encode()


static func _normalised_text(path: String, data: PackedByteArray) -> Variant:
	if path.ends_with(".gd"):
		return normalise_gdscript(data.get_string_from_utf8())
	if not _LINE_COMMENT_MARKERS.has(path.get_extension()):
		return null
	var text := data.get_string_from_utf8()
	var decoded := text.to_utf8_buffer()
	var is_utf8 := decoded == data or "\ufeff".to_utf8_buffer() + decoded == data
	return normalise_line_comments(text, path) if is_utf8 else null


## Null, for the raw bytes, where a dropped line could be inside a string, a `/*` comment or a macro.
static func normalise_line_comments(text: String, path: String) -> Variant:
	var marker := str(_LINE_COMMENT_MARKERS.get(path.get_extension(), ""))
	var is_shader := marker == "//"
	var source := text.trim_prefix("\ufeff").replace("\r\n", "\n")
	if marker.is_empty() or (is_shader and source.contains("/*")):
		return null
	var kept := PackedStringArray()
	for full_line: String in source.split("\n"):
		var line := full_line.rstrip(" \t")
		if is_shader and line.ends_with("\\"):
			return null
		if line.is_empty() or line.lstrip(" \t").begins_with(marker):
			continue
		if not is_shader and (line.contains("\\") or line.count("\"") % 2 == 1):
			return null
		kept.append(line)
	return "" if kept.is_empty() else "\n".join(kept) + "\n"


const _BACKSLASH := 92
const _HASH := 35
const _QUOTE := 34
const _APOSTROPHE := 39


## A lexer, not a pattern on `#`. `bundle_key.py` and `bundle_key.rs` must match it byte for byte.
static func normalise_gdscript(text: String) -> String:
	var source := text.substr(1) if text.begins_with("﻿") else text
	source = source.replace("\r\n", "\n")
	var kept := PackedStringArray()
	# The quote of a triple-quoted string still open at the end of the previous line, or 0.
	var open := 0
	for line: String in source.split("\n"):
		if open == 0 and not line.contains("\"") and not line.contains("'"):
			var hash_at := line.find("#")
			var code := (line if hash_at < 0 else line.left(hash_at)).rstrip(" \t")
			if not code.is_empty():
				kept.append(code)
			continue
		var started_open := open != 0
		# Nothing before the end of the last string is trailing whitespace.
		var protect := 0
		var n := line.length()
		var cut := n
		var i := 0
		while i < n:
			var c := line.unicode_at(i)
			if open != 0:
				if c == _BACKSLASH:
					i += 2
				elif c == open and i + 2 < n and line.unicode_at(i + 1) == c and line.unicode_at(i + 2) == c:
					i += 3
					open = 0
					protect = i
				else:
					i += 1
				continue
			if c == _HASH:
				cut = i
				break
			if c == _QUOTE or c == _APOSTROPHE:
				if i + 2 < n and line.unicode_at(i + 1) == c and line.unicode_at(i + 2) == c:
					open = c
					i += 3
					continue
				i += 1
				while i < n:
					var d := line.unicode_at(i)
					if d == _BACKSLASH:
						i += 2
						continue
					i += 1
					if d == c:
						break
				protect = mini(i, n)
				continue
			i += 1
		if open != 0:
			# The line ends inside a string, so every character of it is the string's.
			kept.append(line)
			continue
		var result := line.left(protect) + line.substr(protect, cut - protect).rstrip(" \t")
		if started_open or not result.is_empty():
			kept.append(result)
	if kept.is_empty():
		return ""
	return "\n".join(kept) + "\n"


static func bake(destination: String, scene: Node3D, header: Dictionary) -> String:
	if payload_mode == "packedscene":
		return _bake_packed(destination, scene, header)
	var nodes: Array[Dictionary] = []
	var materials: Array[Material] = []
	var material_ids: Dictionary = {}
	var extras: Array[Resource] = []
	var failure := _collect(scene, -1, nodes, materials, material_ids, extras)
	if not failure.is_empty():
		return failure

	var sections: Array[PackedByteArray] = []
	var records: Array = []
	for node: Dictionary in nodes:
		var record: Dictionary = node.duplicate()
		var blobs: Array = record.get("blobs", [])
		var slots: Array = []
		for blob: PackedByteArray in blobs:
			slots.append(sections.size())
			sections.append(blob)
		record["blobs"] = slots
		records.append(record)

	_ensure_lane(destination)
	var material_path := destination.get_basename() + ".materials.res"
	var store := Resource.new()
	store.set_meta(&"materials", materials)
	store.set_meta(&"extras", extras)
	if ResourceSaver.save(store, material_path, ResourceSaver.FLAG_COMPRESS) != OK:
		return "mapbundle_materials_unwritable"

	var full_header := header.duplicate(true)
	full_header["schema_version"] = SCHEMA_VERSION
	full_header["material_resource"] = material_path
	full_header["material_count"] = materials.size()
	full_header["extra_resource_count"] = extras.size()
	full_header["node_count"] = records.size()
	var body := var_to_bytes(records)
	var offsets := PackedInt64Array()
	var lengths := PackedInt64Array()
	var cursor := 0
	for section: PackedByteArray in sections:
		offsets.append(cursor)
		lengths.append(section.size())
		cursor += section.size()
	full_header["section_offsets"] = Array(offsets)
	full_header["section_lengths"] = Array(lengths)

	var handle := FileAccess.open(destination, FileAccess.WRITE)
	if handle == null:
		return "mapbundle_unwritable"
	var header_bytes := JSON.stringify(full_header).to_utf8_buffer()
	handle.store_32(MAGIC)
	handle.store_32(SCHEMA_VERSION)
	handle.store_32(header_bytes.size())
	handle.store_buffer(header_bytes)
	handle.store_32(body.size())
	handle.store_buffer(body)
	for section: PackedByteArray in sections:
		handle.store_buffer(section)
	handle.close()
	return ""


## The payload's hash goes into the header, so the pair of files cannot be half stale.
static func _bake_packed(destination: String, scene: Node3D, header: Dictionary) -> String:
	_ensure_lane(destination)
	# The root's script lives in the ignored lane; packed with it, a bundle load would compile it.
	scene.set_script(null)
	own_subtree(scene, scene)
	var layered := _preserve_layered_textures(scene)
	if not str(layered["error"]).is_empty():
		return str(layered["error"])
	# Before packing: a texture with another file's `resource_path` is saved as an `ext_resource`.
	var sharing := MapTextureStore.externalise(scene)
	var payload_path := destination.get_basename() + ".scene.res"
	# After the save: `ResourceSaver` reads the materials' parameters when it writes, not at `pack`.
	var failure := _pack_and_save(scene, payload_path)
	_reattach_layered_textures(layered["detached"] as Array)
	if not failure.is_empty():
		return failure
	# Not in the JSON header: JSON has no `Vector3`.
	var derived: Variant = header.get("derived", {})
	var full_header := header.duplicate(true)
	full_header.erase("derived")
	full_header["schema_version"] = SCHEMA_VERSION
	full_header["payload"] = "packedscene"
	full_header["payload_resource"] = payload_path
	full_header["payload_sha256"] = FileAccess.get_sha256(payload_path)
	full_header["payload_bytes"] = FileAccess.get_file_as_bytes(payload_path).size()
	full_header["layered_uniforms_preserved"] = int(layered["preserved"])
	full_header["shared_textures"] = int(sharing["shared"])
	full_header["embedded_textures"] = int(sharing["embedded"])
	var handle := FileAccess.open(destination, FileAccess.WRITE)
	if handle == null:
		return "mapbundle_unwritable"
	var header_bytes := JSON.stringify(full_header).to_utf8_buffer()
	var body := var_to_bytes(derived)
	handle.store_32(MAGIC)
	handle.store_32(SCHEMA_VERSION)
	handle.store_32(header_bytes.size())
	handle.store_buffer(header_bytes)
	handle.store_32(body.size())
	handle.store_buffer(body)
	handle.close()
	return ""


## A run-time `Texture2DArray` does not survive a `PackedScene` round trip, so its frames ride
## in `LAYERED_META`. Returns `{preserved: int, error: String, detached: Array[Dictionary]}`.
static func _preserve_layered_textures(scene: Node3D) -> Dictionary:
	var plans: Array[Dictionary] = []
	for material: ShaderMaterial in _shader_materials(scene):
		if material.shader == null:
			continue
		var saved: Dictionary = {}
		var arrays: Dictionary = {}
		for uniform: Dictionary in material.shader.get_shader_uniform_list():
			var name := str(uniform["name"])
			var value: Variant = material.get_shader_parameter(name)
			if not value is TextureLayered:
				continue
			var array := value as TextureLayered
			var kept: Array = array.get_meta(LAYER_FRAMES_META, []) as Array
			var layers: Array[Image] = []
			for layer: int in array.get_layers():
				var image := array.get_layer_data(layer)
				if (image == null or image.is_empty()) and layer < kept.size():
					image = kept[layer] as Image
				if image == null or image.is_empty():
					return {"preserved": 0, "detached": [],
						"error": "mapbundle_layered_frames_unavailable_%s" % name}
				layers.append(image)
			if layers.is_empty():
				return {"preserved": 0, "detached": [],
					"error": "mapbundle_layered_frames_unavailable_%s" % name}
			saved[name] = layers
			arrays[name] = array
		if not saved.is_empty():
			plans.append({"material": material, "saved": saved, "arrays": arrays})
	var preserved := 0
	var detached: Array[Dictionary] = []
	for plan: Dictionary in plans:
		var material := plan["material"] as ShaderMaterial
		material.set_meta(LAYERED_META, plan["saved"])
		var arrays := plan["arrays"] as Dictionary
		for name: Variant in arrays:
			detached.append({"material": material, "name": str(name), "array": arrays[name]})
			material.set_shader_parameter(str(name), null)
			preserved += 1
	return {"preserved": preserved, "detached": detached, "error": ""}


static func _reattach_layered_textures(detached: Array) -> void:
	for entry: Variant in detached:
		var record := entry as Dictionary
		(record["material"] as ShaderMaterial).set_shader_parameter(str(record["name"]), record["array"])


static func _pack_and_save(scene: Node3D, payload_path: String) -> String:
	var packed := PackedScene.new()
	if packed.pack(scene) != OK:
		return "mapbundle_unpackable_scene"
	if ResourceSaver.save(packed, payload_path, ResourceSaver.FLAG_COMPRESS) != OK:
		return "mapbundle_payload_unwritable"
	return ""


## A map is not drawn without its fire. The engine never gets a null or mismatched image, so a
## refusal prints nothing.
static func _restore_layered_textures(scene: Node3D) -> String:
	for material: ShaderMaterial in _shader_materials(scene):
		if not material.has_meta(LAYERED_META):
			continue
		var saved: Variant = material.get_meta(LAYERED_META)
		if not saved is Dictionary:
			return "mapbundle_layered_frames_missing_%s" % LAYERED_META
		for name: Variant in saved as Dictionary:
			var layers: Variant = (saved as Dictionary)[name]
			if not layers is Array or (layers as Array).is_empty():
				return "mapbundle_layered_frames_missing_%s" % str(name)
			var images: Array[Image] = []
			for raw: Variant in layers as Array:
				var image: Image = (raw as Image) if raw is Image else null
				if image == null or image.is_empty():
					return "mapbundle_layered_frames_missing_%s" % str(name)
				images.append(image)
			for image: Image in images:
				if image.get_size() != images[0].get_size() or image.get_format() != images[0].get_format():
					return "mapbundle_layered_frames_unbuildable_%s" % str(name)
			var rebuilt := Texture2DArray.new()
			if rebuilt.create_from_images(images) != OK:
				return "mapbundle_layered_frames_unbuildable_%s" % str(name)
			rebuilt.set_meta(LAYER_FRAMES_META, images)
			material.set_shader_parameter(str(name), rebuilt)
	return ""


static func _shader_materials(node: Node) -> Array[ShaderMaterial]:
	var found: Array[ShaderMaterial] = []
	var seen: Dictionary = {}
	_gather_materials(node, found, seen)
	return found


static func _gather_materials(node: Node, found: Array[ShaderMaterial], seen: Dictionary) -> void:
	if node is MeshInstance3D:
		var instance := node as MeshInstance3D
		var candidates: Array[Material] = [instance.material_override]
		if instance.mesh != null:
			for surface: int in instance.mesh.get_surface_count():
				candidates.append(instance.mesh.surface_get_material(surface))
		for candidate: Material in candidates:
			var material := candidate as ShaderMaterial
			if material == null or seen.has(material.get_instance_id()):
				continue
			seen[material.get_instance_id()] = true
			found.append(material)
	for child: Node in node.get_children():
		_gather_materials(child, found, seen)


static func _ensure_lane(destination: String) -> void:
	DirAccess.make_dir_recursive_absolute(destination.get_base_dir())
	var gdignore := destination.get_base_dir().path_join(".gdignore")
	if not FileAccess.file_exists(gdignore):
		var marker := FileAccess.open(gdignore, FileAccess.WRITE)
		if marker != null:
			marker.close()


## Returns `{header, error, spawn_error}`; no bundle is used while `error` is non-empty.
static func read_header(path: String, expected: Dictionary) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"header": {}, "error": "mapbundle_absent"}
	var handle := FileAccess.open(path, FileAccess.READ)
	if handle == null:
		return {"header": {}, "error": "mapbundle_unreadable"}
	if handle.get_32() != MAGIC:
		handle.close()
		return {"header": {}, "error": "mapbundle_not_a_bundle"}
	if handle.get_32() != SCHEMA_VERSION:
		handle.close()
		return {"header": {}, "error": "mapbundle_schema_unsupported"}
	var header_length := handle.get_32()
	var parsed: Variant = JSON.parse_string(handle.get_buffer(header_length).get_string_from_utf8())
	handle.close()
	if not parsed is Dictionary:
		return {"header": {}, "error": "mapbundle_header_invalid"}
	var header := parsed as Dictionary
	# One refusal per key: which key moved is the diagnosis. `godot`: the spawn verdict is physics.
	for key: String in ["map_id", "profile", "godot", "physics", "bsp_sha256", "tex_sha256",
			"pipeline_sha256"]:
		if not expected.has(key):
			continue
		if str(header.get(key, "")) != str(expected[key]):
			return {"header": header, "error": "mapbundle_%s_mismatch" % key}
	# Never as `error`: everything above agrees, so only the spawn pool is refused.
	var spawn_error := ""
	if expected.has("spawn_sha256") and str(header.get("spawn_sha256", "")) != str(expected["spawn_sha256"]):
		spawn_error = "mapbundle_spawn_sha256_mismatch"
	return {"header": header, "error": "", "spawn_error": spawn_error}


## Bounds, counts and the proven spawn pool, exactly as the arena had them; {} when none.
static func read_derived(path: String) -> Dictionary:
	var handle := FileAccess.open(path, FileAccess.READ)
	if handle == null:
		return {}
	handle.get_32()
	handle.get_32()
	var header_length := handle.get_32()
	handle.seek(12 + header_length)
	var body_length := handle.get_32()
	if body_length <= 0:
		handle.close()
		return {}
	var parsed: Variant = bytes_to_var(handle.get_buffer(body_length))
	handle.close()
	return (parsed as Dictionary) if parsed is Dictionary else {}


## Replaces `SPAWN_FACTS` and `spawn_sha256` only. Written beside and renamed over, so an
## interrupted rewrite leaves the old bundle.
static func rewrite_spawns(path: String, facts: Dictionary, spawn_sha256: String) -> String:
	var handle := FileAccess.open(path, FileAccess.READ)
	if handle == null:
		return "mapbundle_absent"
	if handle.get_32() != MAGIC:
		handle.close()
		return "mapbundle_not_a_bundle"
	if handle.get_32() != SCHEMA_VERSION:
		handle.close()
		return "mapbundle_schema_unsupported"
	var header_length := handle.get_32()
	var parsed: Variant = JSON.parse_string(handle.get_buffer(header_length).get_string_from_utf8())
	var body_length := handle.get_32()
	var body: Variant = bytes_to_var(handle.get_buffer(body_length)) if body_length > 0 else null
	handle.close()
	if not parsed is Dictionary or str((parsed as Dictionary).get("payload", "")) != "packedscene":
		return "mapbundle_header_invalid"
	if not body is Dictionary:
		return "mapbundle_no_derived_facts"
	var header := parsed as Dictionary
	var derived := body as Dictionary
	for fact: String in SPAWN_FACTS:
		if not facts.has(fact):
			return "mapbundle_spawn_fact_missing_%s" % fact
		derived[fact] = facts[fact]
	header["spawn_sha256"] = spawn_sha256
	header["spawns_baked_at"] = Time.get_datetime_string_from_system(true)
	var temporary := "%s.%d.tmp" % [path, OS.get_process_id()]
	var writer := FileAccess.open(temporary, FileAccess.WRITE)
	if writer == null:
		return "mapbundle_unwritable"
	var header_bytes := JSON.stringify(header).to_utf8_buffer()
	var body_bytes := var_to_bytes(derived)
	writer.store_32(MAGIC)
	writer.store_32(SCHEMA_VERSION)
	writer.store_32(header_bytes.size())
	writer.store_buffer(header_bytes)
	writer.store_32(body_bytes.size())
	writer.store_buffer(body_bytes)
	writer.close()
	if DirAccess.rename_absolute(temporary, path) != OK:
		DirAccess.remove_absolute(temporary)
		return "mapbundle_unwritable"
	return ""


const SPAWN_FACTS: Array[String] = ["spawn_records", "spawn_report"]


## Returns `{scene, header, error, spawn_error, derived}`. On a spawn mismatch alone the scene
## is served and `derived` lacks `SPAWN_FACTS`, so no caller serves the stale pool.
static func load_bundle(path: String, expected: Dictionary) -> Dictionary:
	var checked := read_header(path, expected)
	if not str(checked["error"]).is_empty():
		return {"scene": null, "header": checked["header"], "error": checked["error"], "spawn_error": ""}
	var header: Dictionary = checked["header"]
	var spawn_error := str(checked.get("spawn_error", ""))
	if str(header.get("payload", "")) == "packedscene":
		var payload_path := str(header.get("payload_resource", ""))
		if FileAccess.get_sha256(payload_path) != str(header.get("payload_sha256", "")):
			return {"scene": null, "header": header, "error": "mapbundle_payload_sha256_mismatch"}
		var packed: PackedScene = ResourceLoader.load(payload_path, "PackedScene",
			ResourceLoader.CACHE_MODE_IGNORE)
		if packed == null:
			return {"scene": null, "header": header, "error": "mapbundle_payload_unreadable"}
		var instance := packed.instantiate() as Node3D
		var layered_error := _restore_layered_textures(instance)
		if not layered_error.is_empty():
			instance.free()
			return {"scene": null, "header": header, "error": layered_error, "spawn_error": ""}
		var derived := read_derived(path)
		if not spawn_error.is_empty():
			for fact: String in SPAWN_FACTS:
				derived.erase(fact)
		return {
			"scene": instance,
			"header": header,
			"derived": derived,
			"error": "",
			"spawn_error": spawn_error,
		}
	var handle := FileAccess.open(path, FileAccess.READ)
	if handle == null:
		return {"scene": null, "header": header, "error": "mapbundle_unreadable"}
	handle.get_32()
	handle.get_32()
	var header_length := handle.get_32()
	handle.seek(12 + header_length)
	var body_length := handle.get_32()
	var records: Variant = bytes_to_var(handle.get_buffer(body_length))
	if not records is Array:
		handle.close()
		return {"scene": null, "header": header, "error": "mapbundle_body_invalid"}
	var base := handle.get_position()
	var offsets: Array = header.get("section_offsets", [])
	var lengths: Array = header.get("section_lengths", [])

	var materials: Array = []
	var extras: Array = []
	var store: Resource = ResourceLoader.load(str(header.get("material_resource", "")), "Resource",
		ResourceLoader.CACHE_MODE_IGNORE)
	if store != null and store.has_meta(&"materials"):
		materials = store.get_meta(&"materials") as Array
	if store != null and store.has_meta(&"extras"):
		extras = store.get_meta(&"extras") as Array

	var built: Array[Node] = []
	var scene: Node3D = null
	for raw: Variant in records as Array:
		var record := raw as Dictionary
		var blobs: Array[PackedByteArray] = []
		for slot: Variant in record.get("blobs", []):
			var index := int(slot)
			handle.seek(base + int(offsets[index]))
			blobs.append(handle.get_buffer(int(lengths[index])))
		var node := _rebuild(record, blobs, materials, extras)
		if node == null:
			handle.close()
			return {"scene": null, "header": header, "error": "mapbundle_node_unsupported"}
		built.append(node)
		var parent := int(record.get("parent", -1))
		if parent < 0:
			scene = node as Node3D
		else:
			built[parent].add_child(node)
	handle.close()
	if scene == null:
		return {"scene": null, "header": header, "error": "mapbundle_no_root"}
	return {"scene": scene, "header": header, "error": "", "spawn_error": spawn_error}


## Depth first in `get_children()` order, so the rebuilt tree has the same node paths.
static func _collect(node: Node, parent: int, nodes: Array[Dictionary],
		materials: Array[Material], material_ids: Dictionary, extras: Array[Resource]) -> String:
	var class_name_string := node.get_class()
	if class_name_string not in SUPPORTED_CLASSES:
		var packed := PackedScene.new()
		own_subtree(node, node)
		if packed.pack(node) != OK:
			return "mapbundle_unpackable_class_%s" % class_name_string
		nodes.append({
			"class": "__packed",
			"name": str(node.name),
			"parent": parent,
			"blobs": [],
			"meta": {},
			"packed": extras.size(),
		})
		extras.append(packed)
		return ""
	var record: Dictionary = {
		"class": class_name_string,
		"name": str(node.name),
		"parent": parent,
		"blobs": [],
		"meta": {},
	}
	for key: StringName in node.get_meta_list():
		(record["meta"] as Dictionary)[String(key)] = node.get_meta(key)
	var blobs: Array[PackedByteArray] = []
	if node is Node3D:
		record["transform"] = _transform_bytes((node as Node3D).transform)
	if node is CollisionObject3D:
		var body := node as CollisionObject3D
		record["collision_layer"] = body.collision_layer
		record["collision_mask"] = body.collision_mask
	if node is CollisionShape3D:
		var failure := _collect_shape(node as CollisionShape3D, record, blobs)
		if not failure.is_empty():
			return failure
	if node is MeshInstance3D:
		var failure := _collect_mesh(node as MeshInstance3D, record, blobs, materials,
			material_ids, extras)
		if not failure.is_empty():
			return failure
	record["blobs"] = blobs
	var index := nodes.size()
	nodes.append(record)
	for child: Node in node.get_children():
		var failure := _collect(child, index, nodes, materials, material_ids, extras)
		if not failure.is_empty():
			return failure
	return ""


static func _collect_shape(node: CollisionShape3D, record: Dictionary,
		blobs: Array[PackedByteArray]) -> String:
	record["disabled"] = node.disabled
	var shape := node.shape
	if shape is ConcavePolygonShape3D:
		var concave := shape as ConcavePolygonShape3D
		record["shape"] = "concave"
		record["backface_collision"] = concave.backface_collision
		blobs.append(var_to_bytes(concave.get_faces()))
	elif shape is ConvexPolygonShape3D:
		record["shape"] = "convex"
		blobs.append(var_to_bytes((shape as ConvexPolygonShape3D).points))
	elif shape is BoxShape3D:
		record["shape"] = "box"
		record["size"] = [(shape as BoxShape3D).size.x, (shape as BoxShape3D).size.y,
			(shape as BoxShape3D).size.z]
	elif shape == null:
		record["shape"] = "none"
	else:
		return "mapbundle_unsupported_shape_%s" % shape.get_class()
	return ""


static func _collect_mesh(node: MeshInstance3D, record: Dictionary,
		blobs: Array[PackedByteArray], materials: Array[Material],
		material_ids: Dictionary, extras: Array[Resource]) -> String:
	record["visible"] = node.visible
	record["cast_shadow"] = int(node.cast_shadow)
	var mesh := node.mesh as ArrayMesh
	# A flare's `QuadMesh` goes whole into the `.res`: only Godot's serializer knows its properties.
	record["extra_mesh"] = -1
	record["array_mesh"] = mesh != null
	if node.mesh != null and (mesh == null or mesh_mode == "res"):
		record["extra_mesh"] = extras.size()
		extras.append(node.mesh)
		record["surfaces"] = []
		record["override_material"] = _material_slot(node.material_override, materials, material_ids)
		return ""
	var surfaces: Array = []
	if mesh != null:
		for surface: int in mesh.get_surface_count():
			var arrays: Array = mesh.surface_get_arrays(surface)
			var slots: Array = []
			for channel: int in Mesh.ARRAY_MAX:
				var value: Variant = arrays[channel] if channel < arrays.size() else null
				if value == null:
					slots.append(-1)
					continue
				slots.append(blobs.size())
				blobs.append(var_to_bytes(value))
			surfaces.append({
				"format": mesh.surface_get_format(surface),
				"primitive": int(mesh.surface_get_primitive_type(surface)),
				"arrays": slots,
				"material": _material_slot(mesh.surface_get_material(surface), materials, material_ids),
			})
	record["surfaces"] = surfaces
	record["override_material"] = _material_slot(node.material_override, materials, material_ids)
	return ""


static func _material_slot(material: Material, materials: Array[Material],
		material_ids: Dictionary) -> int:
	if material == null:
		return -1
	var id := material.get_instance_id()
	if material_ids.has(id):
		return int(material_ids[id])
	var slot := materials.size()
	material_ids[id] = slot
	materials.append(material)
	return slot


static func _rebuild(record: Dictionary, blobs: Array[PackedByteArray],
		materials: Array, extras: Array) -> Node:
	var node: Node = null
	if str(record.get("class", "")) == "__packed":
		var packed := extras[int(record["packed"])] as PackedScene
		if packed == null:
			return null
		node = packed.instantiate()
		node.name = str(record.get("name", "node"))
		return node
	match str(record.get("class", "")):
		"Node3D": node = Node3D.new()
		"StaticBody3D": node = StaticBody3D.new()
		"Area3D": node = Area3D.new()
		"CollisionShape3D": node = CollisionShape3D.new()
		"MeshInstance3D": node = MeshInstance3D.new()
		_: return null
	node.name = str(record.get("name", "node"))
	if node is Node3D and record.has("transform"):
		(node as Node3D).transform = _bytes_transform(record["transform"] as Array)
	if node is CollisionObject3D:
		var body := node as CollisionObject3D
		body.collision_layer = int(record.get("collision_layer", 1))
		body.collision_mask = int(record.get("collision_mask", 1))
	if node is CollisionShape3D:
		var shape_node := node as CollisionShape3D
		shape_node.disabled = bool(record.get("disabled", false))
		match str(record.get("shape", "none")):
			"concave":
				var concave := ConcavePolygonShape3D.new()
				concave.backface_collision = bool(record.get("backface_collision", false))
				concave.set_faces(bytes_to_var(blobs[0]) as PackedVector3Array)
				shape_node.shape = concave
			"convex":
				var convex := ConvexPolygonShape3D.new()
				convex.points = bytes_to_var(blobs[0]) as PackedVector3Array
				shape_node.shape = convex
			"box":
				var box := BoxShape3D.new()
				var size: Array = record.get("size", [1.0, 1.0, 1.0])
				box.size = Vector3(float(size[0]), float(size[1]), float(size[2]))
				shape_node.shape = box
	if node is MeshInstance3D:
		var mesh_node := node as MeshInstance3D
		mesh_node.visible = bool(record.get("visible", true))
		mesh_node.cast_shadow = int(record.get("cast_shadow", 1)) as GeometryInstance3D.ShadowCastingSetting
		var extra_mesh := int(record.get("extra_mesh", -1))
		if extra_mesh >= 0 and extra_mesh < extras.size():
			mesh_node.mesh = extras[extra_mesh] as Mesh
			var direct_slot := int(record.get("override_material", -1))
			if direct_slot >= 0 and direct_slot < materials.size():
				mesh_node.material_override = materials[direct_slot] as Material
			for key: Variant in record.get("meta", {}):
				node.set_meta(StringName(str(key)), (record["meta"] as Dictionary)[key])
			return node
		var surfaces: Array = record.get("surfaces", [])
		# Recorded, not inferred: an all-nodraw brush entity has an `ArrayMesh` with no surfaces.
		if bool(record.get("array_mesh", false)):
			var mesh := ArrayMesh.new()
			for raw: Variant in surfaces:
				var surface := raw as Dictionary
				var arrays: Array = []
				arrays.resize(Mesh.ARRAY_MAX)
				var slots: Array = surface.get("arrays", [])
				for channel: int in Mesh.ARRAY_MAX:
					var channel_slot := int(slots[channel]) if channel < slots.size() else -1
					arrays[channel] = null if channel_slot < 0 else bytes_to_var(blobs[channel_slot])
				mesh.add_surface_from_arrays(
					int(surface.get("primitive", Mesh.PRIMITIVE_TRIANGLES)) as Mesh.PrimitiveType,
					arrays, [], {}, int(surface.get("format", 0)))
				var material_slot := int(surface.get("material", -1))
				if material_slot >= 0 and material_slot < materials.size():
					mesh.surface_set_material(mesh.get_surface_count() - 1,
						materials[material_slot] as Material)
			mesh_node.mesh = mesh
		var override_slot := int(record.get("override_material", -1))
		if override_slot >= 0 and override_slot < materials.size():
			mesh_node.material_override = materials[override_slot] as Material
	for key: Variant in record.get("meta", {}):
		node.set_meta(StringName(str(key)), (record["meta"] as Dictionary)[key])
	return node


static func _transform_bytes(transform: Transform3D) -> Array:
	var basis := transform.basis
	return [
		basis.x.x, basis.x.y, basis.x.z,
		basis.y.x, basis.y.y, basis.y.z,
		basis.z.x, basis.z.y, basis.z.z,
		transform.origin.x, transform.origin.y, transform.origin.z,
	]


static func _bytes_transform(values: Array) -> Transform3D:
	return Transform3D(Basis(
		Vector3(float(values[0]), float(values[1]), float(values[2])),
		Vector3(float(values[3]), float(values[4]), float(values[5])),
		Vector3(float(values[6]), float(values[7]), float(values[8]))),
		Vector3(float(values[9]), float(values[10]), float(values[11])))


## `PackedScene.pack` records only nodes that have an owner.
static func own_subtree(node: Node, owner: Node) -> void:
	for child: Node in node.get_children():
		child.owner = owner
		own_subtree(child, owner)
