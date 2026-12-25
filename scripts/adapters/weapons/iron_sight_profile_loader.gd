extends RefCounted
## Reads `iron_sights.json` for `IronSightProfile`. `load_data` always reads the live file;
## `shared_record_for` is cached, and the cache drops itself when the file changes, so a lab
## save reaches the next weapon selection without a restart.

const IronSightProfile = preload("res://scripts/domain/weapons/iron_sight_profile.gd")
const CachedConfig = preload("res://scripts/adapters/config/cached_config.gd")

## Only a suite moves it.
static var shared_path: String = IronSightProfile.DATA_PATH

static var _cache: CachedConfig = CachedConfig.new(load_data)

## Read-only; a suite checks its identity.
static var _shared_data: Dictionary:
	get:
		var cached: Variant = _cache.peek()
		return cached if cached is Dictionary else {}


## An absent file is the domain's absent-data record, not an error.
static func load_data(path: String = IronSightProfile.DATA_PATH) -> Dictionary:
	if not FileAccess.file_exists(path):
		return IronSightProfile.absent_data(path)
	return IronSightProfile.parse_data(FileAccess.get_file_as_string(path))


## One weapon's record with the global settings folded in.
static func shared_record_for(weapon_id: String) -> Dictionary:
	return IronSightProfile.record_for(_cache.value(shared_path) as Dictionary, weapon_id)


## For a suite that has just moved `shared_path`: the next read ignores the timestamp.
static func forget_shared() -> void:
	_cache.drop()
