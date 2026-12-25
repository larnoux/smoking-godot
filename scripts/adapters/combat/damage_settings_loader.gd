extends RefCounted
## Reads config/damage.cfg into DamageSettings, cached until the file changes.

const DamageSettings = preload("res://scripts/domain/damage/damage_settings.gd")
const CachedConfig = preload("res://scripts/adapters/config/cached_config.gd")

const PATH := "res://config/damage.cfg"

static var _cache: CachedConfig = CachedConfig.new(_read_shared)


static func shared() -> RefCounted:
	return _cache.value(PATH)


static func _read_shared(path: String) -> RefCounted:
	var loaded := load_from(path)
	for problem: String in loaded.get("rejected"):
		push_warning("config/damage.cfg: " + problem)
	return loaded


## An absent or unreadable file is not an error: the default is the original.
static func load_from(path: String = PATH) -> RefCounted:
	if not FileAccess.file_exists(path):
		return DamageSettings.new()
	return DamageSettings.parse(FileAccess.get_file_as_string(path))
