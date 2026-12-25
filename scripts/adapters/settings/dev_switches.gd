# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Every `SMOKING_*` environment switch the shipped scripts read, declared once. Developer aids
## only; no `OS.get_environment` elsewhere under `scripts/`. A read is uncached and refused
## (with the kind's neutral value) for an undeclared name or the wrong kind's read.
## GROUND_PLANE, VELOCITY_STEP_MSEC and MOVEMENT_MODEL change the baked spawn pool, which the bundle
## key cannot see: bake with them unset.

const KIND_FLAG := "flag"
const KIND_INTEGER := "integer"
const KIND_NUMBER := "number"
const KIND_TEXT := "text"

## Flag rules, per row because the readers this replaced disagreed: any value, exactly "1",
## anything but exactly "0". None trims or lowers.
const RULE_SET := "set"
const RULE_ONE := "one"
const RULE_NOT_ZERO := "not_zero"
const RULE_KIND := "kind"

## Each constant is the one spelling of its variable in `scripts/`.
const HIDDEN_RUN := "SMOKING_HIDDEN_RUN"
const GROUND_PLANE := "SMOKING_GROUND_PLANE"
const VELOCITY_STEP_MSEC := "SMOKING_VELOCITY_STEP_MSEC"
const MOVEMENT_MODEL := "SMOKING_MOVEMENT_MODEL"
const VISIBILITY := "SMOKING_VISIBILITY"
const RT_LIGHTMAPS := "SMOKING_RT_LIGHTMAPS"
const NO_SMOKE := "SMOKING_NO_SMOKE"
const SMOKE_SALT := "SMOKING_SMOKE_SALT"
const SMOKE_ORIGIN_MS := "SMOKING_SMOKE_ORIGIN_MS"
const PLAYER_TEXTURES := "SMOKING_PLAYER_TEXTURES"
const GODOT_OUTPUT := "SMOKING_GODOT_OUTPUT"
const MAP_BUNDLES := "SMOKING_MAP_BUNDLES"
const COVER_WALK := "SMOKING_COVER_WALK"

## `default` is what a reader gets when the switch is unset.
const SWITCHES: Dictionary = {
	HIDDEN_RUN: {
		"kind": KIND_FLAG, "rule": RULE_ONE, "default": false,
		"what": "the hidden-desktop runner started this process: the mouse mode stays virtual and the audio monitor drops its no-driver check",
		"readers": "adapters/input/mouse_capture.gd is_virtual, presentation/audio/audio_output_monitor.gd is_hidden_run; each at its first call, then cached in its own static",
	},
	GROUND_PLANE: {
		"kind": KIND_FLAG, "rule": RULE_NOT_ZERO, "default": true,
		"what": "the original's ground plane (the slope seam) for a body under the original's rules; 0 turns it off",
		"readers": "adapters/movement/player_body.gd _source_ground_plane, when the body is built",
	},
	VELOCITY_STEP_MSEC: {
		"kind": KIND_TEXT, "rule": RULE_KIND, "default": "",
		"what": "the velocity split's command length: parsed by body_velocity_bookkeeping.gd velocity_step_msec_from (trimmed, a whole number 1 to 16, else 0 for off); the match rules take a blank one (after trimming) as unset",
		"readers": "adapters/movement/body_velocity_bookkeeping.gd step_msec, when the body is built; adapters/movement/movement_match_rules.gd _init, when a session resolves its rules",
	},
	MOVEMENT_MODEL: {
		"kind": KIND_TEXT, "rule": RULE_KIND, "default": "",
		"what": "overrides config/movement.cfg [model] original and the match rule: original or legacy, trimmed and lower-cased by the reader; anything else is ignored",
		"readers": "adapters/movement/movement_settings_loader.gd original_rules, at each call (a body asks once, when built); adapters/movement/movement_match_rules.gd _init",
	},
	VISIBILITY: {
		"kind": KIND_TEXT, "rule": RULE_KIND, "default": "",
		"what": "the visibility provider a session starts with; empty is the default kind, anything else is checked by the session",
		"readers": "gameplay/match/match_session.gd _visibility_kind_from_environment, from the visibility_kind initialiser when a session is built",
	},
	RT_LIGHTMAPS: {
		"kind": KIND_TEXT, "rule": RULE_KIND, "default": "",
		"what": "a raytraced bake directory (MAP-RTBAKE-001), the fallback of --rt-lightmaps=<dir>",
		"readers": "runtime/local_match_app.gd _read_rt_lightmaps, in _ready",
	},
	NO_SMOKE: {
		"kind": KIND_FLAG, "rule": RULE_SET, "default": false,
		"what": "build no func_smoke sprites: a measurement's control arm",
		"readers": "presentation/maps/map_dressing.gd build_views, at each load that wants a sky",
	},
	SMOKE_SALT: {
		"kind": KIND_INTEGER, "rule": RULE_KIND, "default": 0,
		"what": "another throw of the dice for the map smoke sprites (map_smoke_emitters.gd seed_salt); assigned only when set",
		"readers": "presentation/maps/map_dressing.gd _build_smoke, at each load that builds smoke",
	},
	SMOKE_ORIGIN_MS: {
		"kind": KIND_NUMBER, "rule": RULE_KIND, "default": 0.0,
		"what": "the level time in ms the map smoke's first batch spawns at (map_smoke_emitters.gd origin_ms); assigned only when set",
		"readers": "presentation/maps/map_dressing.gd _build_smoke, at each load that builds smoke",
	},
	PLAYER_TEXTURES: {
		"kind": KIND_FLAG, "rule": RULE_SET, "default": false,
		"what": "a capture profile keeps the port's textures instead of the original client's (ADR 0007)",
		"readers": "adapters/maps/map_arena.gd (three sites), at each load whose profile reads_player_textures",
	},
	GODOT_OUTPUT: {
		"kind": KIND_FLAG, "rule": RULE_SET, "default": false,
		"what": "a capture shows Godot's own colour output: MapByteOutput.enabled off",
		"readers": "presentation/maps/map_capture_driver.gd, at each capture load that writes_byte_output",
	},
	MAP_BUNDLES: {
		"kind": KIND_FLAG, "rule": RULE_NOT_ZERO, "default": true,
		"what": "map loads may use baked bundles; 0 forces the live path",
		"readers": "adapters/maps/map_arena.gd _bundle_not_tried_reason, at each load",
	},
	COVER_WALK: {
		"kind": KIND_TEXT, "rule": RULE_KIND, "default": "",
		"what": "fine selects the capped fine cover walk; anything else, unset included, the coarse one",
		"readers": "gameplay/directors/reflex_director.gd cover_walk_coarse, a static initialiser (when the script loads)",
	},
}


static func declared(name: String) -> bool:
	return SWITCHES.has(name)


## "" when `name` may be read with the read of `kind` ("" for any kind), else why not.
static func refusal(name: String, kind: String = "") -> String:
	if not SWITCHES.has(name):
		return "%s is not a declared switch (scripts/adapters/settings/dev_switches.gd)" % name
	var declared_kind: String = (SWITCHES[name] as Dictionary)["kind"]
	if not kind.is_empty() and kind != declared_kind:
		return "%s is a %s switch, not %s" % [name, declared_kind, kind]
	return ""


## Any kind; true for any non-empty value.
static func is_set(name: String) -> bool:
	if not _allowed(name, ""):
		return false
	return not OS.get_environment(name).is_empty()


static func flag(name: String) -> bool:
	if not _allowed(name, KIND_FLAG):
		return false
	return flag_rule((SWITCHES[name] as Dictionary)["rule"], OS.get_environment(name))


static func integer(name: String, fallback: int) -> int:
	if not _allowed(name, KIND_INTEGER):
		return fallback
	return integer_rule(OS.get_environment(name), fallback)


static func number(name: String, fallback: float) -> float:
	if not _allowed(name, KIND_NUMBER):
		return fallback
	return number_rule(OS.get_environment(name), fallback)


## Raw and untrimmed: each text switch has its own grammar, parsed by its reader.
static func text(name: String) -> String:
	if not _allowed(name, KIND_TEXT):
		return ""
	return OS.get_environment(name)


static func flag_rule(rule: String, raw: String) -> bool:
	match rule:
		RULE_SET:
			return not raw.is_empty()
		RULE_ONE:
			return raw == "1"
		RULE_NOT_ZERO:
			return raw != "0"
	push_error("dev_switches: unknown flag rule %s" % rule)
	return false


static func integer_rule(raw: String, fallback: int) -> int:
	return fallback if raw.is_empty() else raw.to_int()


static func number_rule(raw: String, fallback: float) -> float:
	return fallback if raw.is_empty() else raw.to_float()


static func _allowed(name: String, kind: String) -> bool:
	var why := refusal(name, kind)
	if why.is_empty():
		return true
	push_error("dev_switches: " + why)
	return false
