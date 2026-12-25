extends RefCounted
## Probes the runtime loaders the importer's output depends on. Each returns {"error": "<token or empty>", "info": {...}}.

const WAV_FORMAT_NAMES := {0: "pcm8", 1: "pcm16", 2: "ima_adpcm", 3: "qoa"}


static func load_glb(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"error": "glb_not_found", "info": {}}
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	var err := doc.append_from_file(path, state)
	if err != OK:
		return {"error": "glb_load_failed", "info": {"godot_error": err}}
	# generate_scene on the same document that parsed the file, or meshes stay importer meshes.
	var scene := doc.generate_scene(state)
	if scene == null:
		return {"error": "glb_generate_failed", "info": {}}
	var info := {"mesh_instances": 0, "surfaces": 0, "vertices": 0, "has_albedo_texture": false,
		"importer_mesh_instances": 0, "node_count": 0}
	_walk_glb(scene, info)
	scene.free()
	if info["mesh_instances"] == 0:
		return {"error": "glb_has_no_meshes", "info": info}
	return {"error": "", "info": info}


static func _walk_glb(node: Node, info: Dictionary) -> void:
	info["node_count"] += 1
	if node is ImporterMeshInstance3D:
		info["importer_mesh_instances"] += 1
	if node is MeshInstance3D:
		var mesh := (node as MeshInstance3D).mesh
		if mesh != null:
			info["mesh_instances"] += 1
			for s in range(mesh.get_surface_count()):
				info["surfaces"] += 1
				if mesh is ArrayMesh:
					info["vertices"] += (mesh as ArrayMesh).surface_get_array_len(s)
				var mat := mesh.surface_get_material(s)
				if mat is BaseMaterial3D and (mat as BaseMaterial3D).albedo_texture != null:
					info["has_albedo_texture"] = true
	for child in node.get_children():
		_walk_glb(child, info)


static func _describe_wav(stream: AudioStreamWAV) -> Dictionary:
	return {
		"length_seconds": stream.get_length(),
		"mix_rate": stream.mix_rate,
		"stereo": stream.stereo,
		"format": stream.format,
		"format_name": WAV_FORMAT_NAMES.get(int(stream.format), "unknown"),
		"data_size": stream.data.size(),
	}


static func _signature(class_name_: String, method: String) -> String:
	for m in ClassDB.class_get_method_list(class_name_, true):
		if m["name"] == method:
			var parts: PackedStringArray = []
			for a in m["args"]:
				parts.append("%s: type %d" % [a["name"], a["type"]])
			var defaults: Array = m.get("default_args", [])
			return "%s(%s) defaults=%s flags=%d" % [method, ", ".join(parts), str(defaults), m["flags"]]
	return "%s: not exposed by ClassDB.class_get_method_list" % method


static func _try_compressed(bytes: PackedByteArray, mode: int) -> Dictionary:
	var out := {"mode": mode, "available": false, "reason": ""}
	if not ClassDB.class_has_method("AudioStreamWAV", "load_from_buffer"):
		out["reason"] = "load_from_buffer is not exposed"
		return out
	var stream := AudioStreamWAV.load_from_buffer(bytes, {"compress/mode": mode})
	if stream == null:
		out["reason"] = "load_from_buffer returned null with compress/mode=%d" % mode
		return out
	var desc := _describe_wav(stream)
	out["available"] = int(stream.format) == _expected_format_for_mode(mode)
	if not out["available"]:
		out["reason"] = "compress/mode=%d was accepted but the stream format is %s" % [mode, desc["format_name"]]
	out["stream"] = desc
	return out


static func _expected_format_for_mode(mode: int) -> int:
	match mode:
		1:
			return AudioStreamWAV.FORMAT_IMA_ADPCM
		2:
			return AudioStreamWAV.FORMAT_QOA
	return -1


static func load_wav(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"error": "wav_not_found", "info": {}}
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.is_empty():
		return {"error": "wav_unreadable", "info": {}}
	var stream := AudioStreamWAV.load_from_buffer(bytes)
	if stream == null:
		return {"error": "wav_load_failed", "info": {}}
	var info := _describe_wav(stream)
	info["source_size"] = bytes.size()
	info["load_from_buffer_signature"] = _signature("AudioStreamWAV", "load_from_buffer")
	info["load_from_file_signature"] = _signature("AudioStreamWAV", "load_from_file")
	info["qoa"] = _try_compressed(bytes, 2)
	info["ima_adpcm"] = _try_compressed(bytes, 1)
	var from_file := AudioStreamWAV.load_from_file(path)
	info["load_from_file_ok"] = from_file != null and from_file.data.size() == stream.data.size()
	return {"error": "", "info": info}


static func load_ogg(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"error": "ogg_not_found", "info": {}}
	var stream := AudioStreamOggVorbis.load_from_file(path)
	if stream == null:
		return {"error": "ogg_load_failed", "info": {}}
	return {"error": "", "info": {"length_seconds": stream.get_length(), "source_size": FileAccess.get_file_as_bytes(path).size()}}
