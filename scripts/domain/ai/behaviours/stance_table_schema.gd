extends RefCounted
## The shape of the stance table's stances and selection block, and the checks of a stance record, a
## selection modifier and the pairs and trapezoids they carry, in the refusal form `fight_stance.gd` documents.

## "hold" is entered only when a Set shot's target breaks line of sight, and carries the Set shot's settled error, so
## its own `error_*` and `reaction_scale` in the table are placeholders, not read for aiming.
const STANCES: Array[String] = ["snap", "skirmish", "set", "hold"]
## The stances `choose` and `weights` may return, in draw order.
const PICKABLE: Array[String] = ["snap", "skirmish", "set"]
const MOVES: Array[String] = ["route", "strafe", "none"]
const CROUCHES: Array[String] = ["never", "long", "always"]
## The weapon classes a table's `weapon_class` modifiers may name. "" is unknown and is no class.
const WEAPON_CLASSES: Array[String] = ["pistol", "rifle", "sniper", "shotgun", "gatling", "melee"]

const COMMON_KEYS: Array[String] = [
	"reaction_scale", "error_start", "error_end", "settle_ms", "fire_tolerance", "interval_scale",
	"move", "walk", "crouch", "stop_for_shot_ms", "min_commit_ms", "set_ms",
]
## Each must be finite and >= 0.
const NUMERIC_KEYS: Array[String] = [
	"reaction_scale", "error_start", "error_end", "settle_ms", "fire_tolerance", "interval_scale",
	"stop_for_shot_ms", "min_commit_ms", "set_ms",
]
## Only the Set shot carries these. `relocate_after_shots` and `relocate_ms` are `[min, max]` pairs (shots, ms);
## `relocate_settle_keep` is the fraction of its settle it keeps.
const SET_KEYS: Array[String] = ["relocate_after_shots", "relocate_ms", "relocate_settle_keep"]
## Each maps a stance to a factor.
const SELECTION_KEYS: Array[String] = ["reactive", "initiated_unfacing", "travelling", "map_fact", "weapon_class"]


static func refuse(reason: String, scope: String = "", key: String = "", detail: String = "") -> String:
	var out: String = reason
	if not scope.is_empty():
		out += ":" + scope
		if not key.is_empty():
			out += "/" + key
	if not detail.is_empty():
		out += ":" + detail
	return out


static func is_number(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value))


## `[min, max]` as a Vector2 when both are numbers with 0 <= min <= max, else null.
static func pair_of(raw: Variant, positive: bool) -> Variant:
	if not (raw is Array) or (raw as Array).size() != 2:
		return null
	var low: Variant = (raw as Array)[0]
	var high: Variant = (raw as Array)[1]
	if not is_number(low) or not is_number(high):
		return null
	if float(low) < 0.0 or float(low) > float(high):
		return null
	if positive and float(low) <= 0.0:
		return null
	return Vector2(float(low), float(high))


## Four numbers a <= b <= c <= d with 0 <= a < d, as an Array of floats, else null.
static func trapezoid_of(raw: Variant) -> Variant:
	if not (raw is Array) or (raw as Array).size() != 4:
		return null
	var out: Array = []
	for item: Variant in raw as Array:
		if not is_number(item):
			return null
		out.append(float(item))
	if float(out[0]) < 0.0 or float(out[0]) >= float(out[3]):
		return null
	for index: int in range(1, 4):
		if float(out[index]) < float(out[index - 1]):
			return null
	return out


## One modifier `{stance: factor}`: every stance a pickable one, every factor a number >= 0.
static func parse_factors(raw: Variant, scope: String, key: String, out: Dictionary) -> String:
	if not (raw is Dictionary):
		return refuse("bad_value", scope, key)
	for stance: Variant in (raw as Dictionary).keys():
		if str(stance) not in PICKABLE:
			return refuse("unknown_stance", scope, key, str(stance))
		var factor: Variant = (raw as Dictionary)[stance]
		if not is_number(factor) or float(factor) < 0.0:
			return refuse("bad_value", scope, key + "." + str(stance), str(factor))
		out[str(stance)] = float(factor)
	return ""


static func parse_selection(raw: Variant, out: Dictionary) -> String:
	if not (raw is Dictionary):
		return refuse("missing_key", "file", "selection")
	var data: Dictionary = raw as Dictionary
	for key: Variant in data.keys():
		if str(key) not in SELECTION_KEYS:
			return refuse("unknown_key", "selection", str(key))
	for key: String in SELECTION_KEYS:
		if not data.has(key):
			return refuse("missing_key", "selection", key)
	for key: String in ["reactive", "initiated_unfacing", "travelling", "map_fact"]:
		var factors: Dictionary = {}
		var refusal: String = parse_factors(data[key], "selection", key, factors)
		if not refusal.is_empty():
			return refusal
		out[key] = factors
	var by_class: Variant = data["weapon_class"]
	if not (by_class is Dictionary):
		return refuse("bad_value", "selection", "weapon_class")
	var classes: Dictionary = {}
	for weapon_class: Variant in (by_class as Dictionary).keys():
		if str(weapon_class) not in WEAPON_CLASSES:
			return refuse("unknown_weapon_class", "selection", "weapon_class", str(weapon_class))
		var factors: Dictionary = {}
		var refusal: String = parse_factors((by_class as Dictionary)[weapon_class], "selection", "weapon_class." + str(weapon_class), factors)
		if not refusal.is_empty():
			return refusal
		classes[str(weapon_class)] = factors
	out["weapon_class"] = classes
	return ""


static func parse_stances(raw: Variant, out: Dictionary) -> String:
	if not (raw is Dictionary):
		return refuse("missing_key", "file", "stances")
	for key: Variant in (raw as Dictionary).keys():
		if str(key) not in STANCES:
			return refuse("unknown_stance", str(key))
	for stance: String in STANCES:
		if not (raw as Dictionary).has(stance):
			return refuse("missing_stance", stance)
		var record: Dictionary = {}
		var refusal: String = parse_stance(stance, (raw as Dictionary)[stance], record)
		if not refusal.is_empty():
			return refusal
		out[stance] = record
	return ""


static func parse_stance(stance: String, raw: Variant, out: Dictionary) -> String:
	if not (raw is Dictionary):
		return refuse("bad_stance", stance)
	var data: Dictionary = raw as Dictionary
	# A pickable stance carries a range curve and no hold time; hold carries the reverse; the Set shot also carries its relocation keys.
	var extra_key: String = "hold_ms" if stance == "hold" else "range_m"
	var extra_keys: Array[String] = [extra_key]
	if stance == "set":
		extra_keys.append_array(SET_KEYS)
	for key: Variant in data.keys():
		if str(key) not in COMMON_KEYS and str(key) not in extra_keys:
			return refuse("unknown_key", stance, str(key))
	for key: String in COMMON_KEYS + extra_keys:
		if not data.has(key):
			return refuse("missing_key", stance, key)
	for key: String in NUMERIC_KEYS:
		var value: Variant = data[key]
		if not is_number(value) or float(value) < 0.0:
			return refuse("bad_value", stance, key, str(value))
		out[key] = float(value)
	var move: Variant = data["move"]
	if not (move is String) or (move as String) not in MOVES:
		return refuse("bad_value", stance, "move", str(move))
	out["move"] = move as String
	var crouch: Variant = data["crouch"]
	if not (crouch is String) or (crouch as String) not in CROUCHES:
		return refuse("bad_value", stance, "crouch", str(crouch))
	out["crouch"] = crouch as String
	var walk: Variant = data["walk"]
	if not (walk is bool):
		return refuse("bad_value", stance, "walk", str(walk))
	out["walk"] = walk as bool
	if stance == "hold":
		var hold_ms: Variant = pair_of(data["hold_ms"], true)
		if not (hold_ms is Vector2):
			return refuse("bad_value", stance, "hold_ms")
		out["hold_ms"] = hold_ms as Vector2
	else:
		var range_m: Variant = trapezoid_of(data["range_m"])
		if not (range_m is Array):
			return refuse("bad_value", stance, "range_m")
		out["range_m"] = range_m as Array
	if stance == "set":
		var shots: Variant = pair_of(data["relocate_after_shots"], true)
		if not (shots is Vector2) or floorf((shots as Vector2).x) != (shots as Vector2).x or floorf((shots as Vector2).y) != (shots as Vector2).y:
			return refuse("bad_value", stance, "relocate_after_shots")
		out["relocate_after_shots"] = shots as Vector2
		var relocate_ms: Variant = pair_of(data["relocate_ms"], true)
		if not (relocate_ms is Vector2):
			return refuse("bad_value", stance, "relocate_ms")
		out["relocate_ms"] = relocate_ms as Vector2
		var keep: Variant = data["relocate_settle_keep"]
		if not is_number(keep) or float(keep) < 0.0 or float(keep) > 1.0:
			return refuse("bad_value", stance, "relocate_settle_keep", str(keep))
		out["relocate_settle_keep"] = float(keep)
	return ""
