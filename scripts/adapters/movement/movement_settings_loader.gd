extends RefCounted
## Reads `config/movement.cfg` into `MovementSettings` and hands out movement profiles: the
## only way production code obtains a `MovementProfile`. The cache drops itself when the file
## changes, so an edit reaches the next session without a restart.

const MovementSettings = preload("res://scripts/domain/movement/movement_settings.gd")
const MovementProfile = preload("res://scripts/domain/movement/movement_profile.gd")
const SourcePmove = preload("res://scripts/domain/movement/source_pmove.gd")
const DevSwitches = preload("res://scripts/adapters/settings/dev_switches.gd")

const PATH := MovementSettings.PATH

## A developer aid overriding `[model] original`, not a setting. The map bundle key does
## not see it: bake with it unset.
const MODEL_ENVIRONMENT := DevSwitches.MOVEMENT_MODEL

## A suite points it at its own file; nothing else moves it.
static var shared_path: String = PATH

static var _shared: RefCounted = null
static var _shared_stamp: int = -1
static var _warned_about_environment: bool = false


## What a load rejected is warned once, when the file is read.
static func shared() -> RefCounted:
	var stamp := int(FileAccess.get_modified_time(shared_path))
	# A packed build reports 0; there the file cannot change under us anyway.
	if _shared == null or (stamp > 0 and stamp != _shared_stamp):
		_shared = load_from(shared_path)
		_shared_stamp = stamp
		for problem: String in (_shared as RefCounted).get("rejected"):
			push_warning("config/movement.cfg: " + problem)
	return _shared


## Fresh on every call: callers adjust the profile they are given.
static func profile() -> MovementProfile:
	return shared().call("to_profile") as MovementProfile


## Fresh on every call: callers (a weapon that slows a body) adjust the record they are given.
static func source_params() -> SourcePmove.Params:
	return shared().call("to_source_params") as SourcePmove.Params


## Units/s²: the original's `DEFAULT_GRAVITY` for dropped items, thrown weapons and corpses,
## not the player's `[air] gravity`. Both ends of a network match must hold the same number.
static func trajectory_gravity() -> float:
	return (shared() as MovementSettings).world.trajectory_gravity


## Units/s²: the `g_gravity` `SP_func_pendulum` times a swing by, not the player's.
static func mover_gravity() -> float:
	return (shared() as MovementSettings).world.mover_gravity


## For a body built now: the original's rules (`source_pmove.gd`), or the approximation
## (`movement_rules.gd`).
static func original_rules() -> bool:
	var override := DevSwitches.text(DevSwitches.MOVEMENT_MODEL).strip_edges().to_lower()
	if override == "original":
		return true
	if override == "legacy":
		return false
	if not override.is_empty() and not _warned_about_environment:
		_warned_about_environment = true
		push_warning("%s=%s ignored: it must be 'original' or 'legacy'" % [MODEL_ENVIRONMENT, override])
	return (shared() as MovementSettings).model.original


## An absent file gives the defaults; an unparsable one gives them with a report.
static func load_from(path: String = PATH) -> RefCounted:
	if not FileAccess.file_exists(path):
		return MovementSettings.new()
	var file := ConfigFile.new()
	var status := file.load(path)
	if status != OK:
		var fallback: RefCounted = MovementSettings.new()
		fallback.rejected.append("the file could not be parsed (error %d); using the defaults" % status)
		return fallback
	return MovementSettings.from_config(file)


## For a suite that has moved `shared_path`.
static func forget_shared() -> void:
	_shared = null
	_shared_stamp = -1
