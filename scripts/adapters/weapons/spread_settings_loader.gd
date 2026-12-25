extends RefCounted
## Reads config/spread.cfg into SpreadSettings; the cache drops itself when the file changes.

const SpreadSettings = preload("res://scripts/domain/weapons/spread_settings.gd")
const CachedConfig = preload("res://scripts/adapters/config/cached_config.gd")

const PATH := "res://config/spread.cfg"

static var _cache: CachedConfig = CachedConfig.new(_read_shared)


static func shared() -> RefCounted:
	return _cache.value(PATH)


static func _read_shared(path: String) -> RefCounted:
	var loaded := load_from(path)
	for problem: String in loaded.get("rejected"):
		push_warning("config/spread.cfg: " + problem)
	return loaded


## An absent file is not an error: the default is what the original does in the mode this port plays.
static func load_from(path: String = PATH) -> RefCounted:
	if not FileAccess.file_exists(path):
		return SpreadSettings.new()
	return SpreadSettings.parse(FileAccess.get_file_as_string(path))
