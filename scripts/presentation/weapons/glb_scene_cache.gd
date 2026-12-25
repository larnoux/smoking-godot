extends RefCounted
## Process-wide cache for the catalogue GLBs the first-person weapon views load: the
## generated scene per GLB and frame rate, packed, so later loads share its meshes,
## materials and animations. Views override materials per instance and never edit the
## shared resources. Files come only through the content resolver.
##
## Scenes are built on the main thread: built on the worker it waits on the main thread,
## and a quit during the warm-up deadlocks. The resolver is not thread-safe, so the worker
## is handed plain values only.

const ContentCatalogue = preload("res://scripts/adapters/content/content_catalogue.gd")

const DEFAULT_INDEX := "res://assets/_restricted_derivatives/asset_catalogue/glb/glb-index.json"
const GLB_LANE := "res://assets/_restricted_derivatives/asset_catalogue/glb/"

static var _scenes: Dictionary = {}
## Parsed but not yet built: key -> [stamp, GLTFState, GLTFDocument], filled by the worker.
static var _states: Dictionary = {}
static var _lock := Mutex.new()
## The `ContentCatalogue.epoch()` the two tables above were filled under.
static var _epoch: int = -1


## The export index's entry list, or "index_invalid" / "entries_invalid". Main thread only.
static func index_entries(index_path: String) -> Variant:
	var entries: Variant = ContentCatalogue.index_entries(index_path)
	if entries is String:
		return "entries_invalid" if entries == ContentCatalogue.ENTRIES_INVALID else "index_invalid"
	return entries


## A new instance of the GLB's scene baked at `fps`, or "load_failed" / "no_scene". A
## scene that cannot be packed is built every time. `path` and `asset_id` come from
## `ContentCatalogue.glb_for_record`; `asset_id` is "" for a non-installed path. Main thread only.
static func instantiate(path: String, fps: float, asset_id: String = "") -> Variant:
	_sync()
	var key := _key(path, fps, asset_id)
	var stamp := _stamp(path, asset_id)
	var packed: PackedScene = _packed(key, stamp)
	if packed != null:
		return packed.instantiate()
	_lock.lock()
	var parsed: Variant = _states.get(key)
	_states.erase(key)
	_lock.unlock()
	if parsed is Array and int((parsed as Array)[0]) == stamp:
		return _build(key, fps, stamp, (parsed as Array)[1] as GLTFState, (parsed as Array)[2] as GLTFDocument)
	return _decode(key, path, fps, stamp)


## Returns the WorkerThreadPool task id. Every resolver call is made here, on the calling
## thread; the task gets only paths, rates and keys.
static func warm_in_background(source_ids: Array[String], index_path: String = DEFAULT_INDEX) -> int:
	_sync()
	var jobs: Array[Dictionary] = []
	var entries: Variant = index_entries(index_path)
	if entries is Array:
		for entry: Variant in entries as Array:
			if not entry is Dictionary or str((entry as Dictionary).get("source_id", "")) not in source_ids:
				continue
			var record: Dictionary = entry
			var fps := float(record.get("fps", 0.0))
			if not is_finite(fps) or fps <= 0.0:
				continue
			var glb := ContentCatalogue.glb_for_record(record)
			if glb.is_empty():
				continue
			var path: String = glb["path"]
			var asset_id: String = glb["asset_id"]
			var key := _key(path, fps, asset_id)
			_lock.lock()
			var known: bool = _scenes.has(key) or _states.has(key)
			_lock.unlock()
			if known:
				continue
			jobs.append({"key": key, "path": path, "stamped": not _installed(asset_id)})
	return WorkerThreadPool.add_task(_warm.bind(jobs), false, "Warm weapon GLBs")


## The worker; it calls no resolver.
static func _warm(jobs: Array[Dictionary]) -> void:
	for job: Dictionary in jobs:
		var key: String = job["key"]
		var path: String = job["path"]
		_lock.lock()
		var known: bool = _scenes.has(key) or _states.has(key)
		_lock.unlock()
		if known or not FileAccess.file_exists(path):
			continue
		var stamp := FileAccess.get_modified_time(path) if bool(job["stamped"]) else 0
		var document := GLTFDocument.new()
		var state := GLTFState.new()
		if document.append_from_file(path, state, GLTFDocument.IMPORT_FLAG_FORCE_DISABLE_MESH_COMPRESSION) != OK:
			continue
		_lock.lock()
		_states[key] = [stamp, state, document]
		_lock.unlock()


## Drops what was cached under another resolver. Main thread only.
static func _sync() -> void:
	var epoch := ContentCatalogue.epoch()
	if epoch < 0 or epoch == _epoch:
		return
	_lock.lock()
	_scenes.clear()
	_states.clear()
	_lock.unlock()
	_epoch = epoch


static func _packed(key: String, stamp: int) -> PackedScene:
	_lock.lock()
	var cached: Variant = _scenes.get(key)
	_lock.unlock()
	if cached is Array and int((cached as Array)[0]) == stamp:
		return (cached as Array)[1] as PackedScene
	return null


## An installed asset is keyed on its generation, anything else on its path.
static func _installed(asset_id: String) -> bool:
	return not asset_id.is_empty() and not ContentCatalogue.generation().is_empty()


static func _key(path: String, fps: float, asset_id: String = "") -> String:
	if _installed(asset_id):
		return "%s|%s@%s" % [ContentCatalogue.generation(), asset_id, fps]
	return "%s@%s" % [path, fps]


## A development file's modification time; 0 for an installed asset, whose key names
## the generation.
static func _stamp(path: String, asset_id: String) -> int:
	return 0 if _installed(asset_id) else FileAccess.get_modified_time(path)


static func _decode(key: String, path: String, fps: float, stamp: int) -> Variant:
	var document := GLTFDocument.new()
	var state := GLTFState.new()
	if document.append_from_file(path, state, GLTFDocument.IMPORT_FLAG_FORCE_DISABLE_MESH_COMPRESSION) != OK:
		return "load_failed"
	return _build(key, fps, stamp, state, document)


## Main thread only. `document` must be the one that parsed `state`: one of the
## extensions it gathered while parsing turns ImporterMeshInstance3D into a
## MeshInstance3D; a fresh document leaves a node that does not render.
static func _build(key: String, fps: float, stamp: int, state: GLTFState, document: GLTFDocument) -> Variant:
	# The explicit rate keeps raw MD3 poses instead of resampling at Godot's default.
	var generated := document.generate_scene(state, fps) as Node3D
	if generated == null:
		return "no_scene"
	# Packing keeps only nodes the root owns.
	for node: Node in generated.find_children("*", "", true, false):
		node.owner = generated
	var packed := PackedScene.new()
	if packed.pack(generated) == OK:
		_lock.lock()
		_scenes[key] = [stamp, packed]
		_lock.unlock()
	return generated
