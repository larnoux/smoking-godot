extends RefCounted
## Which gun indicators are drawn: the box the gun may lead inside, the line out of the
## muzzle, and the barrel's sight markers. The settings switches and the F8 cycle share this
## state, so they cannot disagree. Presentation only: none of it moves a shot.
## Static because its two writers never coexist: the settings screen exists only with no
## match running, the key only with one. Seeded on first use; never written back to config.

const AimSettings = preload("res://scripts/domain/aim/aim_settings.gd")

const BOX := &"box"
const LINE := &"line"
const BARREL := &"barrel"
const IDS: Array[StringName] = [BOX, LINE, BARREL]

const TITLES := {
	BOX: "Aim lead box",
	LINE: "Aim line from the muzzle",
	BARREL: "Barrel and sight markers",
}

const CYCLE: Array = [
	[],
	[LINE],
	[BOX],
	[BARREL],
	[BOX, LINE, BARREL],
]

static var _shown: Dictionary = {}
static var _overlay: bool = true
static var _seeded: bool = false
## `func() -> RefCounted` answering an `AimSettings`; this file reads no config itself. Asked
## at seeding, not at binding, so a config edit in between is still seen.
static var _settings_source: Callable = Callable()


## Does not seed nor undo a seeding; `reset_to_config` seeds again.
static func bind_settings_source(source: Callable) -> void:
	_settings_source = source


static func shown(id: StringName) -> bool:
	_seed()
	return bool(_shown.get(id, false))


static func all_shown() -> Dictionary:
	_seed()
	return _shown.duplicate()


static func set_shown(id: StringName, value: bool) -> void:
	_seed()
	if id in IDS:
		_shown[id] = value


## Replaces the whole set; keys left out are turned off.
static func set_all(values: Dictionary) -> void:
	_seed()
	for id: StringName in IDS:
		_shown[id] = bool(values.get(id, false))


## A combination not in CYCLE steps to the first entry, nothing drawn.
static func cycle() -> Dictionary:
	_seed()
	var index: int = -1
	for entry_index: int in CYCLE.size():
		if _matches(CYCLE[entry_index]):
			index = entry_index
			break
	var next: Array = CYCLE[0] if index < 0 else CYCLE[(index + 1) % CYCLE.size()]
	for id: StringName in IDS:
		_shown[id] = id in next
	return all_shown()


static func cycle_caption() -> String:
	var titles: Array[String] = []
	for id: StringName in IDS:
		if shown(id):
			titles.append(str(TITLES[id]))
	return "Gun indicators: off" if titles.is_empty() else "Gun indicators: %s" % ", ".join(titles).to_lower()


## The master switch: false hides every free-aim visual at once.
static func overlay_shown() -> bool:
	_seed()
	return _overlay


static func set_overlay_shown(value: bool) -> void:
	_seed()
	_overlay = value


## The weapon views keep their own level ladder because `--aim-debug=` addresses its steps.
static func debug_level() -> int:
	_seed()
	if shown(BARREL):
		return AimSettings.DEBUG_TAG
	return AimSettings.DEBUG_RAY if shown(LINE) else AimSettings.DEBUG_OFF


static func apply_level(level: int) -> void:
	_seed()
	var clamped: int = AimSettings.clamp_debug_level(level)
	_shown[LINE] = clamped >= AimSettings.DEBUG_RAY
	_shown[BARREL] = clamped >= AimSettings.DEBUG_SIGHTS


## Keeps one suite's switches from leaking into the next in the same process.
static func reset_to_config() -> void:
	_seeded = false
	_seed()


static func _seed() -> void:
	if _seeded:
		return
	_seeded = true
	# Unbound: the defaults, which draw nothing.
	var settings: RefCounted = _settings_source.call() if _settings_source.is_valid() else AimSettings.new()
	var level: int = AimSettings.clamp_debug_level(settings.debug_level)
	_shown = {
		BOX: bool(settings.show_aim_box),
		LINE: level >= AimSettings.DEBUG_RAY,
		BARREL: level >= AimSettings.DEBUG_SIGHTS,
	}
	_overlay = true


static func _matches(entry: Array) -> bool:
	for id: StringName in IDS:
		if bool(_shown.get(id, false)) != (id in entry):
			return false
	return true
