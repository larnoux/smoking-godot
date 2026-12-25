extends RefCounted
## One content-addressed copy of each image the map bundles share, referenced from each
## bundle's `PackedScene` as an `ext_resource` instead of embedded. Only keys seen in
## more than one map are shared; lightmaps stay embedded.

## Inside the bundle lane, so its `.gdignore` and never-commit rule cover the store.
const STORE_ROOT := "res://assets/_restricted_derivatives/map_bundles/textures"
## Windows briefly refuses a rename or delete while a scanner holds the new file open.
const RENAME_ATTEMPTS := 40
const RENAME_PAUSE_MSEC := 25
## Every key seen in more than one map: written by the survey, read by the bake.
const SHARED_KEYS_PATH := "res://assets/_restricted_derivatives/map_bundles/shared_keys.json"

## Off by default; `map_bundle_tool.gd` turns it on.
static var enabled: bool = false

## Empty means share nothing: a bake with no survey must not write one file per lightmap.
static var _shared: Dictionary = {}


## SHA-256 over size, format, mipmap flag and data: a mipmapped and a flat copy of one
## picture are not interchangeable in a material.
static func image_key(image: Image) -> String:
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	context.update(("%d:%d:%d:%d|" % [image.get_width(), image.get_height(),
		int(image.get_format()), int(image.has_mipmaps())]).to_utf8_buffer())
	context.update(image.get_data())
	return context.finish().hex_encode()


static func store_path(key: String) -> String:
	# Two nibbles of the key as a directory, so no folder holds thousands of entries.
	return "%s/%s/%s.res" % [STORE_ROOT, key.substr(0, 2), key]


## Returns how many keys are to be shared.
static func load_shared_keys() -> int:
	_shared.clear()
	if not FileAccess.file_exists(SHARED_KEYS_PATH):
		return 0
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(SHARED_KEYS_PATH))
	if not parsed is Dictionary:
		return 0
	for raw: Variant in (parsed as Dictionary).get("keys", []):
		_shared[str(raw)] = true
	return _shared.size()


static func shared_key_count() -> int:
	return _shared.size()


## Every distinct image the tree draws with, keyed by content, with what it weighs.
## Writes nothing.
static func survey(scene: Node) -> Dictionary:
	var found: Dictionary = {}
	for entry: Dictionary in _texture_uniforms(scene):
		var texture := entry["texture"] as Texture2D
		var image := texture.get_image()
		if image == null or image.is_empty():
			continue
		var key := image_key(image)
		if found.has(key):
			continue
		found[key] = {
			"bytes": image.get_data().size(),
			"width": image.get_width(),
			"height": image.get_height(),
			"format": int(image.get_format()),
		}
	return found


## Points every shared texture uniform in `scene` at the store, writing missing store
## files. Returns `{shared, embedded, written, bytes}`. A resource whose `resource_path`
## names another file is serialized as a reference to it.
static func externalise(scene: Node) -> Dictionary:
	var result := {"shared": 0, "embedded": 0, "written": 0, "bytes": 0}
	if not enabled or _shared.is_empty():
		result["embedded"] = _texture_uniforms(scene).size()
		return result
	var placed: Dictionary = {}
	for entry: Dictionary in _texture_uniforms(scene):
		var texture := entry["texture"] as Texture2D
		var image := texture.get_image()
		if image == null or image.is_empty():
			result["embedded"] = int(result["embedded"]) + 1
			continue
		var key := image_key(image)
		if not _shared.has(key):
			result["embedded"] = int(result["embedded"]) + 1
			continue
		var path := store_path(key)
		name_by_key(texture, key)
		if not placed.has(key) and not FileAccess.file_exists(path):
			DirAccess.make_dir_recursive_absolute(path.get_base_dir())
			if save_atomically(texture, path) != OK:
				result["embedded"] = int(result["embedded"]) + 1
				continue
			result["written"] = int(result["written"]) + 1
		# Even straight after saving: `ResourceSaver.save` does not reliably set the path,
		# and a texture with an empty `resource_path` is embedded.
		if texture.resource_path != path:
			texture.take_over_path(path)
		if not placed.has(key):
			placed[key] = true
			result["bytes"] = int(result["bytes"]) + FileAccess.get_file_as_bytes(path).size()
		result["shared"] = int(result["shared"]) + 1
	return result


## Concurrent bakes share the store, so the file is saved under a per-process name and
## renamed into place (`.res` last, so the saver picks the binary format). A file already
## at `path` has the same bytes, since the key hashes them, so a lost race is not an
## error. Returns OK when `path` holds the file afterwards.
static func save_atomically(texture: Texture2D, path: String) -> Error:
	var temporary := "%s.%d.tmp.res" % [path.trim_suffix(".res"), OS.get_process_id()]
	name_by_key(texture, path.get_file().get_basename())
	var saved := ResourceSaver.save(texture, temporary, ResourceSaver.FLAG_COMPRESS)
	if saved != OK:
		DirAccess.remove_absolute(temporary)
		return saved
	# Godot's rename removes an existing target first on Windows, so look before renaming.
	# Both loops retry while a scanner or the indexer holds the new file open.
	for attempt in RENAME_ATTEMPTS:
		if FileAccess.file_exists(path):
			break
		if DirAccess.rename_absolute(temporary, path) == OK:
			return OK
		OS.delay_msec(RENAME_PAUSE_MSEC)
	for attempt in RENAME_ATTEMPTS:
		if DirAccess.remove_absolute(temporary) == OK or not FileAccess.file_exists(temporary):
			break
		OS.delay_msec(RENAME_PAUSE_MSEC)
	return OK if FileAccess.file_exists(path) else ERR_CANT_CREATE


## Ids that are a function of `key` alone. The saver otherwise derives them from the
## path saved to, and a referencing scene repeats the texture's id, so store files and
## scenes would depend on which process saved first. The image id is reachable only
## under the dummy renderer every headless bake uses.
static func name_by_key(texture: Texture2D, key: String) -> void:
	var identifier := key.substr(0, 16)
	texture.resource_scene_unique_id = "k" + identifier
	var image := texture.get_image()
	if image != null:
		image.resource_scene_unique_id = "i" + identifier


## Once per (material, uniform) pair. `TextureLayered` is left out: `animMap` frames are
## kept as `Image`s in material metadata and rebuilt after instancing.
static func _texture_uniforms(node: Node) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	var seen: Dictionary = {}
	_gather(node, found, seen)
	return found


static func _gather(node: Node, found: Array[Dictionary], seen: Dictionary) -> void:
	if node is MeshInstance3D:
		var instance := node as MeshInstance3D
		var candidates: Array[Material] = [instance.material_override]
		if instance.mesh != null:
			for surface: int in instance.mesh.get_surface_count():
				candidates.append(instance.mesh.surface_get_material(surface))
		for candidate: Material in candidates:
			var material := candidate as ShaderMaterial
			if material == null or material.shader == null:
				continue
			if seen.has(material.get_instance_id()):
				continue
			seen[material.get_instance_id()] = true
			for uniform: Dictionary in material.shader.get_shader_uniform_list():
				var name := str(uniform["name"])
				var value: Variant = material.get_shader_parameter(name)
				if value is TextureLayered or not value is Texture2D:
					continue
				found.append({"material": material, "uniform": name, "texture": value})
	for child: Node in node.get_children():
		_gather(child, found, seen)


static func measure_store() -> Dictionary:
	var total := 0
	var files := 0
	var stack: Array[String] = [STORE_ROOT]
	while not stack.is_empty():
		var directory := stack.pop_back() as String
		var handle := DirAccess.open(directory)
		if handle == null:
			continue
		handle.list_dir_begin()
		var entry := handle.get_next()
		while not entry.is_empty():
			var path := directory.path_join(entry)
			if handle.current_is_dir():
				stack.append(path)
			else:
				files += 1
				total += FileAccess.get_file_as_bytes(path).size()
			entry = handle.get_next()
		handle.list_dir_end()
	return {"files": files, "bytes": total}
