extends RefCounted
## The original's three `.hit` volumes, parsed once per process and cached, success or failure.
## `DEFAULT_ROOT` is read only through the content resolver: a dedicated server carries these
## files, the only original ones that decide where a bullet hits. Any other root is raw files.
## A miss leaves `ok` false and callers keep box hits. Installed, it is a `push_error` with the
## resolver's reason appended to `error`, since the store was verified at start; nothing quits
## here (start-up refuses a broken store), and no hash is checked.

const HitModelData = preload("res://scripts/domain/combat/hit_model_data.gd")
const ContentAliases = preload("res://scripts/domain/content/content_aliases.gd")
const ContentServices = preload("res://scripts/adapters/content/content_services.gd")

const DEFAULT_ROOT: String = "res://assets/_restricted_upstream/sg_pak0/models/wq3_players/"
const FILE_NAMES: PackedStringArray = ["lower.hit", "upper.hit", "head.hit"]

static var _cached: HitModelData = null


## Never null; check `.ok`.
static func shared() -> HitModelData:
	if _cached == null:
		_cached = load_from(DEFAULT_ROOT)
		# An installed miss was already an error inside `load_from`; say nothing twice.
		if not _cached.ok and ContentServices.mode() != ContentServices.MODE_INSTALLED:
			push_warning("Original hit model unavailable, location hits disabled: " + _cached.error)
	return _cached


static func is_available() -> bool:
	return shared().ok


## Never touches the cache.
static func load_from(root: String) -> HitModelData:
	var through_resolver: bool = root.trim_suffix("/") == DEFAULT_ROOT.trim_suffix("/")
	var buffers: Array[PackedByteArray] = []
	for file_name: String in FILE_NAMES:
		var path: String = root.path_join(file_name)
		if through_resolver:
			var resolver := ContentServices.resolver()
			var location := resolver.resolve_legacy_path(path, ContentAliases.KIND_HIT_VOLUMES)
			if location == null:
				return _resolver_failure("hit file not found: " + path, path)
			var read: PackedByteArray = resolver.read_bytes(location)
			if read.is_empty():
				return _resolver_failure("hit file unreadable or empty: %s (%s)" % [path, error_string(FileAccess.get_open_error())], path)
			buffers.append(read)
			continue
		if not FileAccess.file_exists(path):
			return _failure("hit file not found: " + path)
		var bytes: PackedByteArray = FileAccess.get_file_as_bytes(path)
		if bytes.is_empty():
			return _failure("hit file unreadable or empty: %s (%s)" % [path, error_string(FileAccess.get_open_error())])
		buffers.append(bytes)
	var data: HitModelData = HitModelData.parse(buffers[0], buffers[1], buffers[2]) as HitModelData
	return data


static func _failure(message: String) -> HitModelData:
	var data: HitModelData = HitModelData.new()
	data.ok = false
	data.error = message
	return data


static func _resolver_failure(message: String, path: String) -> HitModelData:
	if ContentServices.mode() != ContentServices.MODE_INSTALLED:
		return _failure(message)
	var reason: String = ContentServices.resolver().refusal_for(path)
	var full: String = "%s [resolver: %s]" % [message, reason if not reason.is_empty() else "no reason kept"]
	push_error("HIT_MODEL installed content: " + full)
	return _failure(full)
