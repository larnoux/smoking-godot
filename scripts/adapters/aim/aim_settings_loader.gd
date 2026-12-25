extends RefCounted
## Reads `config/aiming.cfg` into `AimSettings`, cached and reread when the file changes, so an
## edit reaches the next weapon selection without a restart.

const AimSettings = preload("res://scripts/domain/aim/aim_settings.gd")

const PATH := AimSettings.PATH

## Only a suite moves it.
static var shared_path: String = PATH

static var _shared: RefCounted = null
static var _shared_stamp: int = -1


static func shared() -> RefCounted:
	var stamp := int(FileAccess.get_modified_time(shared_path))
	# A packed build reports 0; there the file cannot change under us anyway.
	if _shared == null or (stamp > 0 and stamp != _shared_stamp):
		_shared = load_from(shared_path)
		_shared_stamp = stamp
	return _shared


## An absent or unreadable file gives the defaults, not an error.
static func load_from(path: String = PATH) -> RefCounted:
	var file := ConfigFile.new()
	if file.load(path) != OK:
		return AimSettings.new()
	return AimSettings.from_config(file)


## The next `shared` reads the file whatever its timestamp.
static func forget_shared() -> void:
	_shared = null
	_shared_stamp = -1
