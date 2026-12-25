extends RefCounted
## Godot 4.7 SceneState::_parse_node gives unassigned nodes random scene-local IDs. This renumbers root-scene
## IDs only where no ID path crosses namespaces; nodes, properties, resources and runtime paths stay intact, and
## the payload digest is recomputed from the new bytes, never masked. A worker storage policy, not a map format change.

const Format = preload("res://scripts/adapters/maps/map_bundle_format.gd")
const PACKED_SCENE_VERSION := 3  # SceneState's serialized dictionary version.


static func canonicalize(bundle_path: String) -> String:
	var input := FileAccess.open(bundle_path, FileAccess.READ)
	if input == null or input.get_length() < 16:
		return "canonical_bundle_unreadable"
	var magic := input.get_32()
	var version := input.get_32()
	if magic != Format.MAGIC or version != Format.SCHEMA_VERSION:
		return "canonical_bundle_format_invalid"
	var header_size := input.get_32()
	if header_size > input.get_length() - 16:
		return "canonical_bundle_truncated"
	var header: Variant = JSON.parse_string(input.get_buffer(header_size).get_string_from_utf8())
	if not header is Dictionary or str(header.get("payload", "")) != "packedscene":
		return "canonical_bundle_requires_packedscene"
	if header.get("schema_version") != Format.SCHEMA_VERSION:
		return "canonical_bundle_schema_invalid"
	# Godot's JSON parser returns every number as float; Python's strict bake-record reader wants ints.
	for key: String in ["schema_version", "shared_textures", "embedded_textures", "layered_uniforms_preserved"]:
		if not header.has(key):
			continue
		var value: Variant = header[key]
		if not (value is int or value is float) or value < 0 or int(value) != value:
			return "canonical_header_integer_invalid"
		header[key] = int(value)
	if not header.get("payload_resource") is String or not header.get("payload_sha256") is String:
		return "canonical_payload_fields_invalid"
	var declared_size: Variant = header.get("payload_bytes")
	if not (declared_size is int or declared_size is float) or declared_size < 0 or int(declared_size) != declared_size:
		return "canonical_payload_fields_invalid"
	var body_size := input.get_32()
	if body_size != input.get_length() - input.get_position():
		return "canonical_bundle_truncated"
	var body := input.get_buffer(body_size)
	if body.size() != body_size or input.get_position() != input.get_length():
		return "canonical_bundle_truncated"
	input.close()
	var derived: Variant = bytes_to_var(body)
	if not derived is Dictionary:
		return "canonical_derived_invalid"
	var payload_path := str(header.get("payload_resource", ""))
	if payload_path != bundle_path.get_basename() + ".scene.res":
		return "canonical_payload_path_invalid"
	var payload := FileAccess.open(payload_path, FileAccess.READ)
	if payload == null:
		return "canonical_payload_unreadable"
	var payload_size := payload.get_length()
	payload.close()
	if payload_size != int(declared_size):
		return "canonical_payload_size_mismatch"
	if FileAccess.get_sha256(payload_path) != header["payload_sha256"]:
		return "canonical_payload_sha256_mismatch"
	var original_uid := ResourceLoader.get_resource_uid(payload_path)
	var packed := ResourceLoader.load(payload_path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if packed == null:
		return "canonical_payload_unreadable"
	var failure := _scene_ids(packed)
	if not failure.is_empty():
		return failure
	if ResourceSaver.save(packed, payload_path, ResourceSaver.FLAG_COMPRESS) != OK:
		return "canonical_payload_unwritable"
	if ResourceLoader.get_resource_uid(payload_path) != original_uid:
		return "canonical_payload_uid_changed"
	header.erase("baked_at")
	# Timings of this bake, not spawn rules or provenance; the worker logs keep the real values.
	var report: Variant = derived.get("spawn_report", {})
	if report is Dictionary:
		for key: String in ["probe_us", "derive_us", "total_us"]:
			if report.has(key):
				report[key] = 0
	header["payload_sha256"] = FileAccess.get_sha256(payload_path)
	header["payload_bytes"] = FileAccess.get_file_as_bytes(payload_path).size()
	var output := FileAccess.open(bundle_path, FileAccess.WRITE)
	if output == null:
		return "canonical_bundle_unwritable"
	var header_bytes := JSON.stringify(header).to_utf8_buffer()
	body = var_to_bytes(derived)
	output.store_32(magic)
	output.store_32(version)
	output.store_32(header_bytes.size())
	output.store_buffer(header_bytes)
	output.store_32(body.size())
	output.store_buffer(body)
	output.close()
	return ""


static func _scene_ids(packed: PackedScene) -> String:
	var bundled: Dictionary = packed.get("_bundled")
	var failure := _canonical_state(bundled)
	if not failure.is_empty():
		return failure
	packed.set("_bundled", bundled)
	return ""


static func _canonical_state(bundled: Dictionary) -> String:
	if not bundled.get("version") is int or bundled["version"] != PACKED_SCENE_VERSION:
		return "canonical_scene_version_unsupported"
	if not bundled.get("node_ids") is PackedInt32Array or not bundled.get("node_count") is int \
			or not bundled.get("nodes") is PackedInt32Array or not bundled.get("id_paths") is Array \
			or not bundled.get("variants") is Array:
		return "canonical_scene_fields_invalid"
	# own_subtree emits root-owned nodes; a water volume keeps an external scene instance, untouched with its namespace. Base scenes, embedded
	# instances, inherited overrides and any ID path are refused: their IDs must not be read through this root's table.
	if bundled.has("base_scene") or not bundled["id_paths"].is_empty():
		return "canonical_scene_not_flat"
	if bundled["node_count"] <= 0:
		return "canonical_node_ids_invalid"
	var nodes: PackedInt32Array = bundled["nodes"]
	var variants: Array = bundled["variants"]
	var cursor := 0
	for index: int in bundled["node_count"]:
		if cursor + 6 > nodes.size():
			return "canonical_scene_nodes_invalid"
		if nodes[cursor + 2] == 0x7fffffff:
			return "canonical_scene_not_flat"
		var instance := nodes[cursor + 4]
		if instance != -1:
			if index == 0 or instance < 0 or instance >= variants.size() or not variants[instance] is PackedScene:
				return "canonical_scene_not_flat"
			var external := (variants[instance] as PackedScene).resource_path
			if not external.begins_with("res://") or external.contains("::"):
				return "canonical_scene_not_flat"
		if (index == 0 and (nodes[cursor] != -1 or nodes[cursor + 1] != -1)) \
				or (index > 0 and (nodes[cursor] < 0 or nodes[cursor] >= index or nodes[cursor + 1] != 0)):
			return "canonical_scene_not_flat"
		var properties := nodes[cursor + 5]
		if properties < 0 or cursor + 6 + properties * 2 >= nodes.size():
			return "canonical_scene_nodes_invalid"
		cursor += 6 + properties * 2
		var groups := nodes[cursor]
		if groups < 0 or cursor + 1 + groups > nodes.size():
			return "canonical_scene_nodes_invalid"
		cursor += 1 + groups
	if cursor != nodes.size():
		return "canonical_scene_nodes_invalid"
	var ids: PackedInt32Array = bundled["node_ids"]
	if ids.size() != int(bundled.get("node_count", -1)):
		return "canonical_node_ids_invalid"
	var remap: Dictionary = {}
	for index: int in ids.size():
		if ids[index] <= 0 or remap.has(ids[index]):
			return "canonical_node_id_invalid"
		remap[ids[index]] = index + 1
		ids[index] = index + 1
	bundled["node_ids"] = ids
	return ""
