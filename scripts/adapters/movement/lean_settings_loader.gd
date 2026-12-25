extends RefCounted
## Reads `config/lean.cfg` into `LeanSettings`, keeps the one shared record, and holds the
## distance the Gameplay menu's slider or a host chose over the file's.

const LeanSettings = preload("res://scripts/domain/movement/lean_settings.gd")
const KeyBindingCodec = preload("res://scripts/adapters/input/key_binding_codec.gd")

const PATH := LeanSettings.PATH

## A suite points it at its own file; nothing else moves it.
static var shared_path: String = PATH

## Drops itself when the file changes, so an edit reaches the next session without a restart.
static var _shared: RefCounted = null
static var _shared_stamp: int = -1
## Source units, or UNSET_DISTANCE. Outlives a reload of the file.
static var _distance_override: float = LeanSettings.UNSET_DISTANCE


static func shared() -> RefCounted:
	var stamp := int(FileAccess.get_modified_time(shared_path))
	# A packed build reports 0; there the file cannot change under us anyway.
	if _shared == null or (stamp > 0 and stamp != _shared_stamp):
		_shared = load_from(shared_path)
		_shared_stamp = stamp
		if _distance_override >= 0.0:
			_shared.distance_units = _distance_override
	return _shared


## UNSET_DISTANCE puts the file's value back. Changes the shared record in place, never
## replaces it: the leaning actor, the hit model and the drawn body all hold it, and must
## agree on where the head is. In place also makes the slider live on the next frame.
static func set_distance_override(units: float) -> void:
	var next: float = LeanSettings.UNSET_DISTANCE
	if is_finite(units) and units >= 0.0:
		next = clampf(units, 0.0, LeanSettings.MAX_DISTANCE_UNITS)
	_distance_override = next
	var record: RefCounted = shared()
	record.distance_units = next if next >= 0.0 else load_from(shared_path).distance_units


static func distance_override() -> float:
	return _distance_override


## An absent or unreadable file gives the defaults, not an error.
static func load_from(path: String = PATH) -> RefCounted:
	var file := ConfigFile.new()
	if file.load(path) != OK:
		return LeanSettings.new()
	return LeanSettings.from_config(file, KeyBindingCodec.find_keycode, KeyBindingCodec.keycode_name)


## Also unsets the override. For a suite that has moved `shared_path`.
static func forget_shared() -> void:
	_shared = null
	_shared_stamp = -1
	_distance_override = LeanSettings.UNSET_DISTANCE
