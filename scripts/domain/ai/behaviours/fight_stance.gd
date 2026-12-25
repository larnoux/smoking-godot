extends RefCounted
## Accept the stance and aim-error table as a unit, independent of difficulty.
## Scope refusals to the failing entry unless the whole file is invalid.

const Schema = preload("res://scripts/domain/ai/behaviours/stance_table_schema.gd")
const STANCES: Array[String] = Schema.STANCES
const PICKABLE: Array[String] = Schema.PICKABLE
const WEAPON_CLASSES: Array[String] = Schema.WEAPON_CLASSES
const COMMON_KEYS: Array[String] = Schema.COMMON_KEYS
const SET_KEYS: Array[String] = Schema.SET_KEYS
const DEFAULT_PATH: String = "res://scripts/domain/ai/data/bot_stances.json"
## The offered-goal kinds `route_fire_goal_kinds` may name.
const GoalObservation = preload("res://scripts/domain/ai/navigation_observation.gd")
const SCHEMA_VERSION: int = 1

const GLOBAL_KEYS: Array[String] = [
	"drift_ms", "still_angular_rps", "settle_decay", "hurt_window_ms", "range_floor", "vertical_error_ratio",
	"track_gain", "crouch_long_m", "body_width_m", "fitts_ref_distance_m", "fitts_ref_height_m", "fitts_clamp",
	"strafe_arc_ms", "strafe_min_clear_m", "strafe_probe_m", "first_shot",
	"latency_lead", "track_velocity_window_ms", "size_error_gain", "route_fire_goal_kinds",
	"turn_flick_scale", "turn_flick_from_rad", "turn_flick_full_rad", "reacquire_ms", "reacquire_reaction_scale", "near_turn_m", "melee_back_m",
]
## The global numbers that divide something or gate a step, so they must be above 0.
const GLOBAL_POSITIVE: Array[String] = ["body_width_m", "fitts_ref_distance_m", "fitts_ref_height_m", "strafe_min_clear_m", "strafe_probe_m", "turn_flick_from_rad", "turn_flick_full_rad"]
const FIRST_SHOT_KEYS: Array[String] = ["body_half_width_m", "lateral_margin_m", "vertical_m", "unknown_spread"]

var stances: Dictionary = {}
## `first_shot.lateral_margin_m` is a Vector2 (min, max); `route_fire_goal_kinds` is an Array of Strings.
var global: Dictionary = {}
var selection: Dictionary = {}
var error: String = ""


## Reading the file is the adapter's, which hands its text to `load_text`.
func refuse_missing_file(path: String) -> String:
	_clear()
	error = "missing_file:" + path
	return error


## Returns "" and fills the table, or returns the refusal and leaves it empty.
func load_text(text: String) -> String:
	_clear()
	var parsed_global: Dictionary = {}
	var parsed_selection: Dictionary = {}
	var parsed_stances: Dictionary = {}
	var refusal: String = _parse(text, parsed_global, parsed_selection, parsed_stances)
	if not refusal.is_empty():
		_clear()
		error = refusal
		return refusal
	global = parsed_global
	selection = parsed_selection
	stances = parsed_stances
	error = ""
	return ""


func _clear() -> void:
	stances = {}
	global = {}
	selection = {}
	error = ""


func is_loaded() -> bool:
	return not stances.is_empty()


## The common keys, plus `range_m` (four floats) for a pickable stance and `hold_ms` (a Vector2 of min, max) for
## hold. A copy, so a caller cannot edit the table.
func params(stance: String) -> Dictionary:
	if not stances.has(stance):
		return {}
	return (stances[stance] as Dictionary).duplicate(true)


## The offered-goal kinds whose non-hold goal a bot keeps walking to while it shoots ("route fire"); `[]` is off.
func route_fire_goal_kinds() -> Array:
	return (global.get("route_fire_goal_kinds", []) as Array).duplicate()


func routes_goal_kind(kind: String) -> bool:
	return (global.get("route_fire_goal_kinds", []) as Array).has(kind)


## The multiple of its base turn rate a bot reaches at `turn_flick_full_rad` of error (`Steering.flick_rate`).
func turn_flick_scale() -> float:
	return float(global.get("turn_flick_scale", 0.0))


func turn_flick_from_rad() -> float:
	return float(global.get("turn_flick_from_rad", 0.0))


func turn_flick_full_rad() -> float:
	return float(global.get("turn_flick_full_rad", 0.0))


## How long after it last saw an enemy a bot meeting the SAME one again pays only `reacquire_reaction_scale` of its reaction.
func reacquire_ms() -> float:
	return float(global.get("reacquire_ms", 0.0))


func reacquire_reaction_scale() -> float:
	return float(global.get("reacquire_reaction_scale", 1.0))


## A bot with a remembered enemy no farther than this (flat, metres) that it cannot see turns to where it last saw or heard the enemy first.
func near_turn_m() -> float:
	return float(global.get("near_turn_m", 0.0))


## A visible enemy nearer than this (metres) makes a bot that is not route-bound back off, whatever its stance.
func melee_back_m() -> float:
	return float(global.get("melee_back_m", 0.0))


## How long, in ms, the aim error takes to ease toward a fresh target offset (`drift_step`).
func drift_ms() -> float:
	return float(global.get("drift_ms", 0.0))


## The enemy's angular speed across the view, in rad/s, at or under which a Set shot counts the enemy as still.
func still_angular_rps() -> float:
	return float(global.get("still_angular_rps", 0.0))


## How many times faster than it grew a Set shot's settle shrinks while the enemy moves.
func settle_decay() -> float:
	return float(global.get("settle_decay", 0.0))


## How long after being hurt by an enemy the fight still counts as reactive.
func hurt_window_ms() -> float:
	return float(global.get("hurt_window_ms", 0.0))


## The least a stance's range curve returns, so no stance is ever impossible by range alone.
func range_floor() -> float:
	return float(global.get("range_floor", 0.0))


## A copy. `unknown_spread` is assumed when the weapon's is unknown; Fight computes
## `min_lateral_m = body_half_width_m + margin.x + tan(spread) * distance`.
func first_shot() -> Dictionary:
	return (global.get("first_shot", {}) as Dictionary).duplicate(true)


## How much narrower the vertical aim error is than the horizontal one (a ratio of half-widths).
func vertical_error_ratio() -> float:
	return float(global.get("vertical_error_ratio", 1.0))


## How strongly the target's angular speed widens the error half-width (`error_half_width`).
func track_gain() -> float:
	return float(global.get("track_gain", 0.0))


## The fraction of the think interval (`state.step_ms`) the aim leads by for the decision-to-shot latency.
func latency_lead() -> float:
	return float(global.get("latency_lead", 0.0))


## The window, in ms, the target's velocity is averaged over for the lead (`lagged_point`): 0 uses the newest sample alone.
func track_velocity_window_ms() -> float:
	return float(global.get("track_velocity_window_ms", 0.0))


## How strongly a target lower than the reference widens the error half-width (`error_half_width`'s size factor).
func size_error_gain() -> float:
	return float(global.get("size_error_gain", 0.0))


## The distance, in metres, from which a "long" crouch stance crouches.
func crouch_long_m() -> float:
	return float(global.get("crouch_long_m", 0.0))


func body_width_m() -> float:
	return float(global.get("body_width_m", 0.0))


## The reference target of the Fitts index: its distance and its (standing) height, in metres.
func fitts_ref_distance_m() -> float:
	return float(global.get("fitts_ref_distance_m", 0.0))


func fitts_ref_height_m() -> float:
	return float(global.get("fitts_ref_height_m", 0.0))


func fitts_clamp() -> Vector2:
	return global.get("fitts_clamp", Vector2.ONE) as Vector2


## How long, in ms, one Skirmish sidestep lasts before the bot changes side: a Vector2 of min, max, drawn per arc.
func strafe_arc_ms() -> Vector2:
	return global.get("strafe_arc_ms", Vector2.ONE) as Vector2


## The least clear floor, in metres, a side must have for the bot to step towards it.
func strafe_min_clear_m() -> float:
	return float(global.get("strafe_min_clear_m", 0.0))


## How far, in metres, the host looks to the side for that floor (the cap of the `strafe_clear_*` it reports).
func strafe_probe_m() -> float:
	return float(global.get("strafe_probe_m", 0.0))


## `{snap, skirmish, set}`: the stance's range curve at `distance_m` (never below `range_floor`) times its
## `selection` modifiers times temperament. A missing input is neutral; `hurt_age_ms` -1 is not hurt by
## this enemy. `retreating` does not change the weights: `choose` handles it.
static func weights(table: RefCounted, inputs: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for stance: String in PICKABLE:
		out[stance] = 0.0
	var records: Dictionary = table.stances
	if records.is_empty():
		return out
	var floor_weight: float = table.range_floor()
	var selection_block: Dictionary = table.selection
	var distance: float = float(inputs.get("distance_m", -1.0))
	var hurt_age: float = float(inputs.get("hurt_age_ms", -1))
	var reactive: bool = hurt_age >= 0.0 and hurt_age <= table.hurt_window_ms()
	var facing: bool = bool(inputs.get("enemy_facing", true))
	var aggression: float = clampf(float(inputs.get("aggression", 0.5)), 0.0, 1.0)
	var patience: float = clampf(float(inputs.get("patience", 0.5)), 0.0, 1.0)
	var weapon_class: String = str(inputs.get("weapon_class", ""))
	for stance: String in PICKABLE:
		var record: Dictionary = records.get(stance, {}) as Dictionary
		if record.is_empty():
			continue
		var weight: float = 1.0
		if distance >= 0.0:
			weight = maxf(range_curve(record.range_m as Array, distance), floor_weight)
		if reactive:
			weight *= _factor(selection_block.get("reactive", {}) as Dictionary, stance)
		elif not facing:
			weight *= _factor(selection_block.get("initiated_unfacing", {}) as Dictionary, stance)
		if bool(inputs.get("travelling", false)):
			weight *= _factor(selection_block.get("travelling", {}) as Dictionary, stance)
		if str(inputs.get("goal_kind", "")) == "map_fact":
			weight *= _factor(selection_block.get("map_fact", {}) as Dictionary, stance)
		if not weapon_class.is_empty():
			var by_class: Dictionary = selection_block.get("weapon_class", {}) as Dictionary
			weight *= _factor(by_class.get(weapon_class, {}) as Dictionary, stance)
		if stance == "set":
			weight *= 0.5 + patience
		else:
			weight *= 0.5 + aggression
		out[stance] = weight
	return out


## RNG CONTRACT: exactly ONE `rng.randf()` per call, on every path, taken first, including a retreating bot
## (always "snap") and a table whose weights are all 0 (always "skirmish").
static func choose(table: RefCounted, inputs: Dictionary, rng: RandomNumberGenerator) -> String:
	var roll: float = rng.randf()
	if bool(inputs.get("retreating", false)):
		return "snap"
	var by_stance: Dictionary = weights(table, inputs)
	var total: float = 0.0
	for stance: String in PICKABLE:
		total += float(by_stance[stance])
	if total <= 0.0:
		return "skirmish"
	var target: float = roll * total
	var running: float = 0.0
	var last_positive: String = "skirmish"
	for stance: String in PICKABLE:
		var weight: float = float(by_stance[stance])
		if weight <= 0.0:
			continue
		last_positive = stance
		running += weight
		if target < running:
			return stance
	# Rounding can leave `target` a hair past the running total: the last stance with weight takes it.
	return last_positive


## A trapezoid `[a, b, c, d]`: 0 below `a`, rising to 1 at `b`, 1 up to `c`, falling to 0 at `d`. An edge
## may have no width (`a == b` is a step up).
static func range_curve(range_m: Array, distance_m: float) -> float:
	var a: float = float(range_m[0])
	var b: float = float(range_m[1])
	var c: float = float(range_m[2])
	var d: float = float(range_m[3])
	if distance_m < a:
		return 0.0
	if distance_m < b:
		return (distance_m - a) / (b - a)
	if distance_m <= c:
		return 1.0
	if distance_m < d:
		return (d - distance_m) / (d - c)
	return 0.0


static func _factor(modifier: Dictionary, stance: String) -> float:
	return float(modifier.get(stance, 1.0))


## `error_end + (error_start - error_end) * exp(-elapsed / (settle_ms * settle_scale))`; `settle_scale` is the
## difficulty's timing penalty, above 1 settling slower.
static func error_scale(p: Dictionary, settle_elapsed_ms: float, settle_scale: float) -> float:
	var error_start: float = float(p.get("error_start", 1.0))
	var error_end: float = float(p.get("error_end", error_start))
	var settle_ms: float = float(p.get("settle_ms", 0.0))
	if settle_ms <= 0.0:
		return error_start
	var span_ms: float = settle_ms * maxf(settle_scale, 0.0001)
	return error_end + (error_start - error_end) * exp(-maxf(settle_elapsed_ms, 0.0) / span_ms)


## The settle clock grows by `dt_ms` while `speed` is no more than `still_speed` and shrinks by `dt_ms * decay`
## above it, never below 0: a bot loses precision faster than it gains it.
static func settle_step(settle_elapsed_ms: float, dt_ms: float, speed: float, still_speed: float, decay: float) -> float:
	if speed <= still_speed:
		return maxf(settle_elapsed_ms + dt_ms, 0.0)
	return maxf(settle_elapsed_ms - dt_ms * decay, 0.0)


## An exponential ease, so the drift neither overshoots nor depends on the frame length.
static func drift_step(offset: Vector2, target: Vector2, dt_ms: float, drift_ms: float) -> Vector2:
	if drift_ms <= 0.0:
		return target
	var alpha: float = 1.0 - exp(-maxf(dt_ms, 0.0) / (drift_ms * 0.5))
	if alpha >= 1.0:
		return target
	return offset.lerp(target, alpha)


## Two `randf_range(-half_width, half_width)` draws, x then y, the order `fight_original.gd` draws its error in.
static func draw_drift_target(rng: RandomNumberGenerator, half_width: float) -> Vector2:
	var x: float = rng.randf_range(-half_width, half_width)
	var y: float = rng.randf_range(-half_width, half_width)
	return Vector2(x, y)


## The deliberate near miss of a first shot, in radians; the caller's `min_lateral_m` keeps it off the body.
## RNG CONTRACT: exactly THREE draws, in this order: the side (`randf()`, below 0.5 is left), the
## lateral (`randf_range`), then the vertical (`randf_range`).
static func first_shot_offset(rng: RandomNumberGenerator, distance_m: float, min_lateral_m: float, max_lateral_m: float, vertical_m: float) -> Vector2:
	var side: float = -1.0 if rng.randf() < 0.5 else 1.0
	var lateral: float = rng.randf_range(min_lateral_m, max_lateral_m)
	var vertical: float = rng.randf_range(-vertical_m, vertical_m)
	var range_m: float = maxf(distance_m, 1.0)
	return Vector2(side * atan(lateral / range_m), atan(vertical / range_m))


## How fast the target sweeps across the bot's view, in rad/s; 0 under 0.1 m, where the angle is meaningless.
static func angular_speed(eye: Vector3, point: Vector3, velocity: Vector3) -> float:
	var line: Vector3 = point - eye
	var distance: float = line.length()
	if distance < 0.1:
		return 0.0
	var along: Vector3 = line / distance
	var across: Vector3 = velocity - along * velocity.dot(along)
	return across.length() / distance


## In radians. The size factor widens it for a target lower than the reference and is never below 1: a taller
## target is not easier. A height of 0 is unknown.
static func error_half_width(aim_error: float, scale: float, angular_speed_rps: float, track_gain: float, height_m: float = 0.0, ref_height_m: float = 0.0, size_gain: float = 0.0) -> float:
	var size_factor: float = 1.0
	if height_m > 0.0 and ref_height_m > 0.0:
		size_factor = maxf(1.0, 1.0 + size_gain * (ref_height_m / height_m - 1.0))
	return aim_error * (scale + track_gain * angular_speed_rps) * size_factor


## 1.0 at the reference target; above 1 for a farther or lower one, so a small target takes longer to set up on.
## A height of 0 is unknown and uses `ref_height_m`.
static func fitts(distance_m: float, height_m: float, body_width_m: float, ref_distance_m: float, ref_height_m: float, clamp_range: Vector2) -> float:
	var height: float = height_m if height_m > 0.0 else ref_height_m
	var size: float = sqrt(maxf(body_width_m * height, 0.0001))
	var ref_size: float = sqrt(maxf(body_width_m * ref_height_m, 0.0001))
	var index: float = log(1.0 + maxf(distance_m, 0.0) / size) / log(2.0)
	var ref_index: float = log(1.0 + maxf(ref_distance_m, 0.0) / ref_size) / log(2.0)
	if ref_index <= 0.0:
		return 1.0
	return clampf(index / ref_index, clamp_range.x, clamp_range.y)


## Where the bot believes the target is: the newest `history` entry at or before `now_ms - lag_ms`, led on by its
## velocity. The samples are one think apart, so the point is also moved on by the sample's extra age: a coarse
## think rate does not lengthen the lag. A target that reverses is led the old way until `window_ms` turns over.
static func lagged_point(history: Array, now_ms: int, lag_ms: int, lead: float, window_ms: float = 0.0, latency_ms: float = 0.0) -> Variant:
	if history.is_empty():
		return null
	var cut: int = now_ms - lag_ms
	var chosen: Dictionary = history[0] as Dictionary
	for entry: Variant in history:
		if int((entry as Dictionary).ms) > cut:
			break
		chosen = entry as Dictionary
	var point: Vector3 = chosen.point as Vector3
	var velocity: Vector3 = chosen.velocity as Vector3
	if window_ms > 0.0:
		var sum: Vector3 = Vector3.ZERO
		var counted: int = 0
		for entry: Variant in history:
			var sample_ms: int = int((entry as Dictionary).ms)
			if float(sample_ms) >= float(int(chosen.ms)) - window_ms and sample_ms <= int(chosen.ms):
				sum += (entry as Dictionary).velocity as Vector3
				counted += 1
		if counted > 0:
			velocity = sum / float(counted)
	var gap_s: float = maxf(float(cut - int(chosen.ms)), 0.0) / 1000.0
	return point + velocity * (gap_s + lead * (float(lag_ms) / 1000.0) + maxf(latency_ms, 0.0) / 1000.0)


static func _parse(text: String, out_global: Dictionary, out_selection: Dictionary, out_stances: Dictionary) -> String:
	var json := JSON.new()
	if json.parse(text) != OK:
		return Schema.refuse("unparseable")
	var root: Variant = json.data
	if not (root is Dictionary):
		return Schema.refuse("unparseable")
	var data: Dictionary = root as Dictionary
	var version: Variant = data.get("version", null)
	if not Schema.is_number(version) or float(version) != float(SCHEMA_VERSION):
		return Schema.refuse("bad_version")
	for key: Variant in data.keys():
		if str(key) not in ["version", "global", "selection", "stances"]:
			return Schema.refuse("unknown_key", "file", str(key))
	var refusal: String = _parse_global(data.get("global", null), out_global)
	if not refusal.is_empty():
		return refusal
	refusal = Schema.parse_selection(data.get("selection", null), out_selection)
	if not refusal.is_empty():
		return refusal
	return Schema.parse_stances(data.get("stances", null), out_stances)


static func _parse_global(raw: Variant, out: Dictionary) -> String:
	if not (raw is Dictionary):
		return Schema.refuse("missing_key", "file", "global")
	var data: Dictionary = raw as Dictionary
	for key: Variant in data.keys():
		if str(key) not in GLOBAL_KEYS:
			return Schema.refuse("unknown_key", "global", str(key))
	for key: String in GLOBAL_KEYS:
		if not data.has(key):
			return Schema.refuse("missing_key", "global", key)
		if key == "first_shot":
			continue
		if key == "route_fire_goal_kinds":
			var kinds: Variant = data[key]
			if not (kinds is Array):
				return Schema.refuse("bad_value", "global", key)
			var listed: Array = []
			for kind: Variant in kinds as Array:
				if not (kind is String) or str(kind) not in GoalObservation.OFFERED_GOAL_KINDS:
					return Schema.refuse("bad_value", "global", key)
				listed.append(str(kind))
			out[key] = listed
			continue
		if key == "fitts_clamp" or key == "strafe_arc_ms":
			var pair: Variant = Schema.pair_of(data[key], true)
			if not (pair is Vector2):
				return Schema.refuse("bad_value", "global", key)
			out[key] = pair as Vector2
			continue
		var value: Variant = data[key]
		if not Schema.is_number(value) or float(value) < 0.0 or (key in GLOBAL_POSITIVE and float(value) <= 0.0):
			return Schema.refuse("bad_value", "global", key, str(value))
		out[key] = float(value)
	if float(out["turn_flick_scale"]) < 1.0:
		return Schema.refuse("bad_value", "global", "turn_flick_scale", "below 1")
	if float(out["turn_flick_full_rad"]) <= float(out["turn_flick_from_rad"]):
		return Schema.refuse("bad_value", "global", "turn_flick_full_rad", "not above turn_flick_from_rad")
	if float(out["reacquire_reaction_scale"]) > 1.0:
		return Schema.refuse("bad_value", "global", "reacquire_reaction_scale", "above 1")
	if float(out["strafe_probe_m"]) < float(out["strafe_min_clear_m"]):
		return Schema.refuse("bad_value", "global", "strafe_probe_m", "shorter than strafe_min_clear_m")
	var shot: Variant = data["first_shot"]
	if not (shot is Dictionary):
		return Schema.refuse("bad_value", "global", "first_shot")
	for key: Variant in (shot as Dictionary).keys():
		if str(key) not in FIRST_SHOT_KEYS:
			return Schema.refuse("unknown_key", "global", "first_shot." + str(key))
	for key: String in FIRST_SHOT_KEYS:
		if not (shot as Dictionary).has(key):
			return Schema.refuse("missing_key", "global", "first_shot." + key)
	var half_width: Variant = (shot as Dictionary)["body_half_width_m"]
	var vertical: Variant = (shot as Dictionary)["vertical_m"]
	var margin: Variant = Schema.pair_of((shot as Dictionary)["lateral_margin_m"], false)
	var unknown_spread: Variant = (shot as Dictionary)["unknown_spread"]
	if not Schema.is_number(unknown_spread) or float(unknown_spread) < 0.0:
		return Schema.refuse("bad_value", "global", "first_shot.unknown_spread", str(unknown_spread))
	if not Schema.is_number(half_width) or float(half_width) < 0.0:
		return Schema.refuse("bad_value", "global", "first_shot.body_half_width_m", str(half_width))
	if not Schema.is_number(vertical) or float(vertical) < 0.0:
		return Schema.refuse("bad_value", "global", "first_shot.vertical_m", str(vertical))
	if not (margin is Vector2):
		return Schema.refuse("bad_value", "global", "first_shot.lateral_margin_m")
	out["first_shot"] = {
		"body_half_width_m": float(half_width),
		"lateral_margin_m": margin as Vector2,
		"vertical_m": float(vertical),
		"unknown_spread": float(unknown_spread),
	}
	return ""
