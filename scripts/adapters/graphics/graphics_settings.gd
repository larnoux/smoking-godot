extends RefCounted

const AimModeCycle = preload("res://scripts/domain/aim/aim_mode_cycle.gd")
const BrowserPage = preload("res://scripts/adapters/browser/browser_page.gd")

const CONFIG_PATH := "user://graphics_settings.cfg"
const SECTION := "graphics"
const WINDOWED_RESOLUTIONS: Array[Vector2i] = [
	Vector2i(800, 600),
	Vector2i(1024, 768),
	Vector2i(1280, 720),
	Vector2i(1366, 768),
	Vector2i(1600, 900),
	Vector2i(1920, 1080),
	Vector2i(2560, 1440),
]
const MSAA_VALUES: Array[int] = [Viewport.MSAA_DISABLED, Viewport.MSAA_2X, Viewport.MSAA_4X, Viewport.MSAA_8X]
## As `tag_ragdoll.gd`'s layouts. Three is the ceiling: each original part is one MD3
## surface, with no elbow or knee in the geometry to cut at.
const RAGDOLL_PIECES: Array[int] = [0, 1, 2, 3]
## Per cent of its own light the gun in hand keeps; 0 lights it by the map alone.
const GUN_LIGHT_FULL: int = 100
const GUN_LIGHT_DEFAULT: int = 0
## What a hand-edited value is snapped to.
const GUN_LIGHT_STEP: int = 5
const RAGDOLL_SECONDS: Array[float] = [1.0, 2.0, 3.0, 5.0, 8.0]
## 5.0 is the source's `MARK_LIFETIME_MS`; 0.0 leaves removal to the budget alone.
const DECAL_SECONDS: Array[float] = [2.0, 5.0, 15.0, 60.0, 0.0]
## 24 is the port's `MAX_MARKS`, sized for generated decals, not the source's 1024 polygons; 0 is unlimited.
const DECAL_BUDGETS: Array[int] = [24, 64, 160, 512, 0]
## Apart from bullet marks, so blood never pushes a hole off a wall; the original keeps one pool
## (cg_marks.c `CG_AllocMark`). 24 is the match view's `MAX_BLOOD_MARKS`; 0 is unlimited.
const BLOOD_BUDGETS: Array[int] = [24, 64, 160, 512, 0]
## `raytraced` applies only where the map has a bake, decided per match (`raytraced_bake_locator.gd`).
const LIGHTING: Array[String] = ["original", "raytraced"]
const LIGHTING_DEFAULT: String = "original"
## `original` the blob of the original's `cg_shadows 1`; `live` real sun shadows from players,
## corpses and doors, with the blob wherever they are not drawn.
const SHADOWS: Array[String] = ["original", "live"]
const SHADOWS_DEFAULT: String = "live"
## `original` is the original's default `cg_gunsmoke 1`, `single_puff` its `cg_gunsmoke 0` (the
## own shot leaves the puff others see), `simulated` the port's simulated smoke.
const GUNSMOKE: Array[String] = ["original", "simulated", "single_puff"]
const GUNSMOKE_DEFAULT: String = "original"
## Read only to migrate an older file; a save never writes them.
const RETIRED_KEYS: Array[String] = ["player_shadows", "sun_lighting", "sharper_sun_edges", "detailed_gunsmoke"]
## Told on save (`apply_live_graphics(settings)`), so a running match need not wait for the next.
const LIVE_GROUP: StringName = &"live_graphics_settings"

## A reader names a key by its constant, so a misspelt key is a parse error, not a silent default.
const KEY_WINDOWED_SIZE := "windowed_size"
const KEY_FULLSCREEN := "fullscreen"
const KEY_MSAA := "msaa"
const KEY_VSYNC := "vsync"
const KEY_SHOW_PERFORMANCE_OVERLAY := "show_performance_overlay"
const KEY_SHOW_COLLISION_DEBUG := "show_collision_debug"
const KEY_RAGDOLL_CORPSES := "ragdoll_corpses"
const KEY_RAGDOLL_PIECES := "ragdoll_pieces"
const KEY_RAGDOLL_SECONDS := "ragdoll_seconds"
const KEY_RAGDOLL_WAKES := "ragdoll_wakes"
const KEY_DECAL_SECONDS := "decal_seconds"
const KEY_DECAL_BUDGET := "decal_budget"
const KEY_BLOOD_BUDGET := "blood_budget"
const KEY_WEAPON_LIGHTING := "weapon_lighting"
const WEAPON_LIGHTING := ["original", "enhanced"]
const KEY_GUN_AMBIENT_LIGHT := "gun_ambient_light"
const KEY_GUNSMOKE := "gunsmoke"
const KEY_ENHANCED_MUZZLE_LIGHT := "enhanced_muzzle_light"
const KEY_SIGHT_BLUR := "sight_blur"
const KEY_GUN_BOB := "gun_bob"
const KEY_LIGHTING := "lighting"
const KEY_SHADOWS := "shadows"
const KEY_SMOOTH_OTHER_PLAYERS := "smooth_other_players"
const KEY_BOT_THINK_OFFTHREAD := "bot_think_offthread"
const KEY_AIM_MODE := "aim_mode"
const FILE_WINDOWED_WIDTH := "windowed_width"
const FILE_WINDOWED_HEIGHT := "windowed_height"
## Every save writes every value, so in a file without this mark a shown overlay is only the default it had then.
const MARK_SECTION := "file"
const MARK_OVERLAY_CHOSEN := "performance_overlay_chosen"

## How `_validated` checks a value.
const KIND_SWITCH := "switch"
const KIND_CHOICE := "choice"
const KIND_SIZE := "size"
const KIND_PERCENT := "percent"

## Every setting once, in the order the file is written; the defaults, validation, load and save all read it.
const TABLE: Dictionary = {
	KEY_WINDOWED_SIZE: {"kind": KIND_SIZE, "type": TYPE_VECTOR2I, "default": Vector2i(1280, 720),
		"values": WINDOWED_RESOLUTIONS},
	KEY_FULLSCREEN: {"kind": KIND_SWITCH, "type": TYPE_BOOL, "default": true},
	KEY_MSAA: {"kind": KIND_CHOICE, "type": TYPE_INT, "default": Viewport.MSAA_DISABLED, "values": MSAA_VALUES,
		"accepts": [TYPE_INT]},
	KEY_VSYNC: {"kind": KIND_SWITCH, "type": TYPE_BOOL, "default": true},
	KEY_SHOW_PERFORMANCE_OVERLAY: {"kind": KIND_SWITCH, "type": TYPE_BOOL, "default": false},
	KEY_SHOW_COLLISION_DEBUG: {"kind": KIND_SWITCH, "type": TYPE_BOOL, "default": false},
	KEY_RAGDOLL_CORPSES: {"kind": KIND_SWITCH, "type": TYPE_BOOL, "default": false},
	KEY_RAGDOLL_PIECES: {"kind": KIND_CHOICE, "type": TYPE_INT, "default": 0, "values": RAGDOLL_PIECES,
		"accepts": [TYPE_INT]},
	KEY_RAGDOLL_SECONDS: {"kind": KIND_CHOICE, "type": TYPE_FLOAT, "default": 3.0, "values": RAGDOLL_SECONDS,
		"accepts": [TYPE_FLOAT, TYPE_INT]},
	KEY_RAGDOLL_WAKES: {"kind": KIND_SWITCH, "type": TYPE_BOOL, "default": false},
	KEY_DECAL_SECONDS: {"kind": KIND_CHOICE, "type": TYPE_FLOAT, "default": DECAL_SECONDS[1], "values": DECAL_SECONDS,
		"accepts": [TYPE_FLOAT, TYPE_INT]},
	# JSON has one number type: the declaration's 24 arrives from `settings.json` as 24.0.
	KEY_DECAL_BUDGET: {"kind": KIND_CHOICE, "type": TYPE_INT, "default": DECAL_BUDGETS[0], "values": DECAL_BUDGETS,
		"accepts": [TYPE_INT, TYPE_FLOAT]},
	KEY_BLOOD_BUDGET: {"kind": KIND_CHOICE, "type": TYPE_INT, "default": BLOOD_BUDGETS[0], "values": BLOOD_BUDGETS,
		"accepts": [TYPE_INT, TYPE_FLOAT]},
	KEY_WEAPON_LIGHTING: {"kind": KIND_CHOICE, "type": TYPE_STRING, "default": "original",
		"values": WEAPON_LIGHTING, "accepts": [TYPE_STRING]},
	KEY_GUN_AMBIENT_LIGHT: {"kind": KIND_PERCENT, "type": TYPE_INT, "default": GUN_LIGHT_DEFAULT, "range": [0, 100],
		"step": GUN_LIGHT_STEP, "full": GUN_LIGHT_FULL},
	# The original's `cg_gunsmoke` (CVAR_ARCHIVE, default 1), plus the simulated smoke.
	KEY_GUNSMOKE: {"kind": KIND_CHOICE, "type": TYPE_STRING, "default": GUNSMOKE_DEFAULT, "values": GUNSMOKE,
		"accepts": [TYPE_STRING], "migrated": true},
	# Not in the original: a muzzle light that lights the map and outlives the flash.
	KEY_ENHANCED_MUZZLE_LIGHT: {"kind": KIND_SWITCH, "type": TYPE_BOOL, "default": true},
	# Not in the original (no iron sights): the gun parts nearest the eye softened while aiming.
	KEY_SIGHT_BLUR: {"kind": KIND_SWITCH, "type": TYPE_BOOL, "default": false},
	# The original's `CG_CalculateWeaponPosition` bob; drawn only, the shot never sees it.
	KEY_GUN_BOB: {"kind": KIND_SWITCH, "type": TYPE_BOOL, "default": true},
	# An unknown value, or a file from before the key, is `original`: the retired `sharper_edges`
	# was the map's own lighting too.
	KEY_LIGHTING: {"kind": KIND_CHOICE, "type": TYPE_STRING, "default": LIGHTING_DEFAULT, "values": LIGHTING,
		"accepts": [TYPE_STRING]},
	# Not the original's default, which is the blob (`original`).
	KEY_SHADOWS: {"kind": KIND_CHOICE, "type": TYPE_STRING, "default": SHADOWS_DEFAULT, "values": SHADOWS,
		"accepts": [TYPE_STRING], "migrated": true},
	# Not in the original: other players drawn between ticks, up to one tick behind; the
	# host's `interpolate_bodies`, handed over at match start and on save.
	KEY_SMOOTH_OTHER_PLAYERS: {"kind": KIND_SWITCH, "type": TYPE_BOOL, "default": false},
	# Not in the original: bot thinks on a worker between ticks, one tick late, against a private
	# physics mirror; handed over at match start and on save (`set_think_mode`).
	KEY_BOT_THINK_OFFTHREAD: {"kind": KIND_SWITCH, "type": TYPE_BOOL, "default": false},
	# Not graphics, but a player's choice kept across runs. Only the Gameplay page's row changes
	# it; no key cycles it.
	KEY_AIM_MODE: {"kind": KIND_CHOICE, "type": TYPE_STRING, "default": AimModeCycle.ORIGINAL,
		"values": AimModeCycle.MODES, "accepts": [TYPE_STRING]},
}

const BROWSER_DEFAULTS: Dictionary = {KEY_SHADOWS: "original"}

static var _preview_previous: Dictionary = {}
static var _preview_pending: Dictionary = {}
static var _preview_mutates_runtime: bool = true
static var _preview_window_size := Vector2i.ZERO
static var _preview_window_mode: int = DisplayServer.WINDOW_MODE_WINDOWED


static func default_settings(in_browser: bool = BrowserPage.is_here()) -> Dictionary:
	var defaults: Dictionary = {}
	for key: String in TABLE:
		defaults[key] = (TABLE[key] as Dictionary)["default"]
	if in_browser:
		defaults.merge(BROWSER_DEFAULTS, true)
	return defaults


static func has_key(key: String) -> bool:
	return TABLE.has(key)


## The default when `settings` lacks it; a key that is not a setting is an error and reads null.
static func read(settings: Dictionary, key: String) -> Variant:
	if not TABLE.has(key):
		push_error("graphics_settings: %s is not a graphics setting" % key)
		return null
	return settings.get(key, (TABLE[key] as Dictionary)["default"])


static func normalize_settings(candidate: Dictionary) -> Dictionary:
	var result := default_settings()
	for key: String in TABLE:
		result[key] = _validated(key, TABLE[key] as Dictionary, candidate, result[key])
	return result


static func _validated(key: String, spec: Dictionary, candidate: Dictionary, fallback: Variant) -> Variant:
	match str(spec["kind"]):
		KIND_SIZE:
			var width: Variant = candidate.get(FILE_WINDOWED_WIDTH)
			var height: Variant = candidate.get(FILE_WINDOWED_HEIGHT)
			var supplied_size: Variant = candidate.get(key)
			if supplied_size is Vector2i:
				width = supplied_size.x
				height = supplied_size.y
			if typeof(width) == TYPE_INT and typeof(height) == TYPE_INT:
				var size := Vector2i(int(width), int(height))
				if (spec["values"] as Array).has(size):
					return size
			return fallback
		KIND_SWITCH:
			return candidate[key] if typeof(candidate.get(key)) == TYPE_BOOL else fallback
		KIND_PERCENT:
			var percent: Variant = candidate.get(key)
			var bounds: Array = spec["range"]
			if typeof(percent) == TYPE_BOOL:
				# A file from when this was a switch: `true` meant all of the gun's own light,
				# an end of the slider, not its default.
				return int(spec["full"]) if bool(percent) else int(bounds[0])
			if typeof(percent) == TYPE_INT or typeof(percent) == TYPE_FLOAT:
				var step: int = int(spec["step"])
				return clampi(roundi(float(percent) / float(step)) * step, int(bounds[0]), int(bounds[1]))
			return fallback
		KIND_CHOICE:
			if bool(spec.get("migrated", false)):
				return _gunsmoke_from(candidate) if key == KEY_GUNSMOKE else _shadows_from(candidate)
			var value: Variant = candidate.get(key)
			if not (spec["accepts"] as Array).has(typeof(value)):
				return fallback
			var held: Variant = type_convert(value, int(spec["type"]))
			return held if (spec["values"] as Array).has(held) else fallback
	push_error("graphics_settings: %s has no kind %s" % [key, str(spec["kind"])])
	return fallback


## With the key: a known value, else `live`. Without it, an older file: `original` only when it
## drew the blob or nothing (`player_shadows` `original` or `off`) and no live sun shadows
## (`sun_lighting` `live_shadows`); soft capsules become `live`.
static func _shadows_from(candidate: Dictionary) -> String:
	var shadows: Variant = candidate.get(KEY_SHADOWS)
	if shadows != null:
		return str(shadows) if typeof(shadows) == TYPE_STRING and SHADOWS.has(str(shadows)) else SHADOWS_DEFAULT
	var player: Variant = candidate.get("player_shadows")
	var blob_or_none: bool = typeof(player) == TYPE_STRING and (str(player) == "original" or str(player) == "off")
	var sun: Variant = candidate.get("sun_lighting")
	var live_sun: bool = typeof(sun) == TYPE_STRING and str(sun) == "live_shadows"
	return SHADOWS_DEFAULT if live_sun or not blob_or_none else "original"


## With the key: a known value, else `original`. Without it: the retired `detailed_gunsmoke` false
## (`cg_gunsmoke 0`) is `single_puff`, anything else `original`.
static func _gunsmoke_from(candidate: Dictionary) -> String:
	var gunsmoke: Variant = candidate.get(KEY_GUNSMOKE)
	if gunsmoke != null:
		return str(gunsmoke) if typeof(gunsmoke) == TYPE_STRING and GUNSMOKE.has(str(gunsmoke)) else GUNSMOKE_DEFAULT
	var detailed: Variant = candidate.get("detailed_gunsmoke")
	return "single_puff" if typeof(detailed) == TYPE_BOOL and not bool(detailed) else GUNSMOKE_DEFAULT


static func load_settings(config_path: String = CONFIG_PATH) -> Dictionary:
	if not FileAccess.file_exists(config_path):
		return default_settings()
	var config := ConfigFile.new()
	if config.load(config_path) != OK:
		return default_settings()
	var candidate: Dictionary = {}
	for key: String in file_keys():
		candidate[key] = _config_value(config, key)
	for key: String in RETIRED_KEYS:
		candidate[key] = _config_value(config, key)
	if not config.has_section_key(MARK_SECTION, MARK_OVERLAY_CHOSEN):
		candidate.erase(KEY_SHOW_PERFORMANCE_OVERLAY)
	return normalize_settings(candidate)


static func save_settings(candidate: Dictionary, config_path: String = CONFIG_PATH) -> Error:
	var settings := normalize_settings(candidate)
	var config := ConfigFile.new()
	for key: String in TABLE:
		if str((TABLE[key] as Dictionary)["kind"]) == KIND_SIZE:
			var size: Vector2i = settings[key]
			config.set_value(SECTION, FILE_WINDOWED_WIDTH, size.x)
			config.set_value(SECTION, FILE_WINDOWED_HEIGHT, size.y)
		else:
			config.set_value(SECTION, key, settings[key])
	config.set_value(MARK_SECTION, MARK_OVERLAY_CHOSEN, true)
	return config.save(config_path)


## In save order, the window size as its two ints; `RETIRED_KEYS` are read besides these.
static func file_keys() -> Array[String]:
	var keys: Array[String] = []
	for key: String in TABLE:
		if str((TABLE[key] as Dictionary)["kind"]) == KIND_SIZE:
			keys.append(FILE_WINDOWED_WIDTH)
			keys.append(FILE_WINDOWED_HEIGHT)
		else:
			keys.append(key)
	return keys


static func apply_saved() -> Dictionary:
	var settings := load_settings()
	apply_now(settings)
	return settings


static func begin_preview(candidate: Dictionary, mutate_runtime: bool = true) -> Dictionary:
	if has_preview():
		revert_preview()
	_preview_previous = capture_current_settings()
	if mutate_runtime and _is_display_available():
		_preview_window_size = DisplayServer.window_get_size()
		_preview_window_mode = DisplayServer.window_get_mode()
	_preview_pending = normalize_settings(candidate)
	_preview_mutates_runtime = mutate_runtime
	apply_now(_preview_pending, mutate_runtime)
	return _preview_pending.duplicate()


static func keep_preview(config_path: String = CONFIG_PATH) -> Error:
	if _preview_pending.is_empty():
		return ERR_DOES_NOT_EXIST
	var result := save_settings(_preview_pending, config_path)
	if result != OK:
		revert_preview()
		return result
	_preview_previous.clear()
	_preview_pending.clear()
	return result


static func revert_preview() -> void:
	if not _preview_previous.is_empty():
		apply_now(_preview_previous, _preview_mutates_runtime)
		if _preview_mutates_runtime and _is_display_available():
			DisplayServer.window_set_mode(_preview_window_mode)
			if _preview_window_mode == DisplayServer.WINDOW_MODE_WINDOWED:
				DisplayServer.window_set_size(_preview_window_size)
	_preview_previous.clear()
	_preview_pending.clear()
	_preview_mutates_runtime = true


static func has_preview() -> bool:
	return not _preview_pending.is_empty()


static func capture_current_settings() -> Dictionary:
	var captured := load_settings()
	if _is_display_available():
		var fullscreen := DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN
		captured[KEY_FULLSCREEN] = fullscreen
		# A fullscreen window reports the desktop's size; keep the saved windowed one.
		if not fullscreen:
			captured[KEY_WINDOWED_SIZE] = DisplayServer.window_get_size()
		captured[KEY_VSYNC] = DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED
	var viewport := _root_viewport()
	if viewport != null and MSAA_VALUES.has(viewport.msaa_3d):
		captured[KEY_MSAA] = viewport.msaa_3d
	return normalize_settings(captured)


static func apply_now(candidate: Dictionary, mutate_runtime: bool = true) -> Dictionary:
	var settings := normalize_settings(candidate)
	if not mutate_runtime:
		return settings
	apply_antialiasing(int(settings[KEY_MSAA]))
	# A page sizes the game itself, and goes full screen only when the player asks.
	if not _is_display_available() or BrowserPage.is_here():
		return settings
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED if settings[KEY_VSYNC] else DisplayServer.VSYNC_DISABLED)
	if settings[KEY_FULLSCREEN]:
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_FULLSCREEN)
	else:
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
		DisplayServer.window_set_size(settings[KEY_WINDOWED_SIZE])
	return settings


static func supported_windowed_resolutions() -> Array[Vector2i]:
	return WINDOWED_RESOLUTIONS.duplicate()


static func apply_antialiasing(msaa: int) -> void:
	var root := _root_viewport()
	if root == null or not MSAA_VALUES.has(msaa):
		return
	var pending: Array[Node] = [root]
	while not pending.is_empty():
		var node: Node = pending.pop_back()
		if node is Viewport:
			node.msaa_3d = msaa
		for child: Node in node.get_children():
			pending.append(child)


static func _is_display_available() -> bool:
	return DisplayServer.get_name().to_lower() != "headless"


static func _root_viewport() -> Viewport:
	var tree := Engine.get_main_loop() as SceneTree
	return tree.root if tree != null else null


static func _config_value(config: ConfigFile, key: String) -> Variant:
	return config.get_value(SECTION, key) if config.has_section_key(SECTION, key) else null
