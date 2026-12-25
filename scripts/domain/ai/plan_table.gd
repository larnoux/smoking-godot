extends RefCounted
## Validate each mode's plan table as a whole. Modes with distinct sides use one table
## per role under <mode>@<role>.

const TeamRoles = preload("res://scripts/domain/ai/team_roles.gd")

const PLANS: Array[String] = ["explore", "hunt", "hold", "follow", "go_bag", "escape", "defend"]
const ROUND_PHASES: Array[String] = ["freeze", "buy", "open", "late"]
const BAG_STATES: Array[String] = ["home", "ours", "theirs", "dropped", "unknown"]
const OPS: Array[String] = ["==", "!=", "<", "<=", ">", ">=", "in"]
const ORDERING_OPS: Array[String] = ["<", "<=", ">", ">="]
## Each fact and the type of its value.
const FACTS: Dictionary = {
	"round_phase": TYPE_STRING,
	"time_left_s": TYPE_FLOAT,
	"role": TYPE_STRING,
	"bag_known_state": TYPE_STRING,
	"ammo_low": TYPE_BOOL,
	"health_low": TYPE_BOOL,
	"teammates_alive": TYPE_INT,
	"enemies_known": TYPE_INT,
	"carrying": TYPE_BOOL,
	"quota_role": TYPE_STRING,
	"order": TYPE_STRING,
	"order_role": TYPE_STRING,
	"order_age_s": TYPE_FLOAT,
}
const DEFAULT_PATH: String = "res://scripts/domain/ai/data/bot_plans.json"
const SCHEMA_VERSION: int = 1
const ROLE_SEPARATOR: String = "@"

## mode id -> `{"rows": Array[Dictionary], "share_enemy_sightings": bool}`.
var modes: Dictionary = {}
## `"bank_robbery@robber"` makes `"bank_robbery"` a root as well.
var _roots: Dictionary = {}
## The last refusal, or "" after a successful load.
var error: String = ""


## Empties the table and names the refusal for a path with no file behind it.
func refuse_missing_file(path: String) -> String:
	modes = {}
	_roots = {}
	error = "missing_file:" + path
	return error


## Returns "" and fills `modes`, or returns the refusal and leaves `modes` empty.
func load_text(text: String) -> String:
	modes = {}
	_roots = {}
	var parsed: Dictionary = {}
	var refusal: String = _parse(text, parsed)
	if not refusal.is_empty():
		modes = {}
		error = refusal
		return refusal
	modes = parsed
	for key: Variant in parsed:
		var root: String = str(key).get_slice(ROLE_SEPARATOR, 0)
		_roots[root] = true
		_roots[str(key)] = true
	error = ""
	return ""


func has_mode(mode: String) -> bool:
	return _roots.has(mode)


## The key of the table a bot of `role` reads in `mode`: `"<mode>@<role>"` when the table has it, else the
## mode's own key (a mode that is not split by role, or a role the table does not split).
func key_for(mode: String, role: String) -> String:
	if not role.is_empty():
		var key: String = mode + ROLE_SEPARATOR + role
		if modes.has(key):
			return key
	return mode


## True when the key is absent, and for a mode the table does not have.
func shares_enemy_sightings(mode: String) -> bool:
	if modes.has(mode):
		return bool((modes[mode] as Dictionary).get("share_enemy_sightings", true))
	# A mode split by role shares only if every one of its role tables does.
	for key: Variant in modes:
		if str(key).begins_with(mode + ROLE_SEPARATOR) and not bool((modes[key] as Dictionary).get("share_enemy_sightings", true)):
			return false
	return true


## A copy of the rows of `mode` in table order, each `{plan, weight: float, duration_s: Vector2,
## commit_s: Vector2, when: [{fact, op, value}], scale: [{when, times: float}]}`.
func rows_for(mode: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not modes.has(mode):
		return out
	for row: Dictionary in (modes[mode] as Dictionary).rows:
		out.append(row.duplicate(true))
	return out


## Whether one condition holds for `facts` (`{fact name: value}`). A fact that `facts` lacks, or
## holds with the wrong type, makes it false, and so does a condition that is not well formed:
## a bot with no information does not act as though the condition were met.
static func condition_holds(condition: Dictionary, facts: Dictionary) -> bool:
	var fact: Variant = condition.get("fact", null)
	if not (fact is String) or not FACTS.has(fact) or not facts.has(fact):
		return false
	var have: Variant = facts[fact]
	var kind: int = int(FACTS[fact])
	var op: Variant = condition.get("op", null)
	var want: Variant = condition.get("value", null)
	if not (op is String):
		return false
	if kind == TYPE_BOOL:
		if not (have is bool and want is bool):
			return false
		if op == "==":
			return have == want
		if op == "!=":
			return have != want
		return false
	if kind == TYPE_STRING:
		if not (have is String or have is StringName):
			return false
		var text: String = str(have)
		if op == "==":
			return (want is String or want is StringName) and text == str(want)
		if op == "!=":
			return (want is String or want is StringName) and text != str(want)
		if op == "in":
			if not (want is Array):
				return false
			for item: Variant in want as Array:
				if (item is String or item is StringName) and str(item) == text:
					return true
			return false
		return false
	# Numbers: int and float facts compare by value.
	if not (have is int or have is float):
		return false
	var number: float = float(have)
	if not is_finite(number):
		return false
	if op == "in":
		if not (want is Array):
			return false
		for item: Variant in want as Array:
			if (item is int or item is float) and float(item) == number:
				return true
		return false
	if not (want is int or want is float):
		return false
	var limit: float = float(want)
	match op:
		"==":
			return number == limit
		"!=":
			return number != limit
		"<":
			return number < limit
		"<=":
			return number <= limit
		">":
			return number > limit
		">=":
			return number >= limit
	return false


## An empty list holds.
static func conditions_hold(conditions: Array, facts: Dictionary) -> bool:
	for condition: Variant in conditions:
		if not (condition is Dictionary) or not condition_holds(condition as Dictionary, facts):
			return false
	return true


static func _refuse(reason: String, mode: String = "", row: int = -1, detail: String = "") -> String:
	var out: String = reason
	if not mode.is_empty():
		out += ":" + mode
		if row >= 0:
			out += "/%d" % row
	if not detail.is_empty():
		out += ":" + detail
	return out


static func _is_number(value: Variant) -> bool:
	return (value is int or value is float) and is_finite(float(value))


static func _parse(text: String, into: Dictionary) -> String:
	var json := JSON.new()
	if json.parse(text) != OK:
		return _refuse("unparseable")
	var root: Variant = json.data
	if not (root is Dictionary):
		return _refuse("unparseable")
	var version: Variant = (root as Dictionary).get("version", null)
	if not _is_number(version) or float(version) != float(SCHEMA_VERSION):
		return _refuse("bad_version")
	var raw_modes: Variant = (root as Dictionary).get("modes", null)
	if not (raw_modes is Dictionary):
		return _refuse("modes_not_dictionary")
	for mode_key: Variant in (raw_modes as Dictionary).keys():
		var mode: String = str(mode_key)
		var refusal: String = _parse_mode(mode, (raw_modes as Dictionary)[mode_key], into)
		if not refusal.is_empty():
			return refusal
	return ""


static func _parse_mode(mode: String, raw: Variant, into: Dictionary) -> String:
	if not (raw is Dictionary) or not ((raw as Dictionary).get("plans", null) is Array) or ((raw as Dictionary).plans as Array).is_empty():
		return _refuse("no_plans", mode)
	var rows: Array[Dictionary] = []
	var seen: Dictionary = {}
	var total: float = 0.0
	var index: int = 0
	for raw_row: Variant in (raw as Dictionary).plans as Array:
		var row: Dictionary = {}
		var refusal: String = _parse_row(mode, index, raw_row, seen, row)
		if not refusal.is_empty():
			return refusal
		total += float(row.weight)
		rows.append(row)
		index += 1
	if total <= 0.0:
		return _refuse("zero_weight_sum", mode)
	var share: Variant = (raw as Dictionary).get("share_enemy_sightings", true)
	if not (share is bool):
		return _refuse("bad_share_enemy_sightings", mode, -1, str(share))
	into[mode] = {"rows": rows, "share_enemy_sightings": share as bool}
	return ""


static func _parse_row(mode: String, index: int, raw: Variant, seen: Dictionary, row: Dictionary) -> String:
	if not (raw is Dictionary):
		return _refuse("bad_row", mode, index)
	var data: Dictionary = raw as Dictionary
	var plan: Variant = data.get("plan", null)
	if not (plan is String) or (plan as String) not in PLANS:
		return _refuse("unknown_plan", mode, index, str(plan))
	if seen.has(plan):
		return _refuse("duplicate_plan", mode, index, plan as String)
	seen[plan] = true
	var weight: Variant = data.get("weight", null)
	if not _is_number(weight) or float(weight) < 0.0:
		return _refuse("bad_weight", mode, index, str(weight))
	var duration: Variant = _range_of(data.get("duration_s", null))
	if not (duration is Vector2):
		return _refuse("bad_duration", mode, index)
	var commit: Variant = _range_of(data.get("commit_s", null))
	if not (commit is Vector2):
		return _refuse("bad_commit", mode, index)
	var when: Array = []
	var refusal: String = _parse_conditions(data.get("when", []), mode, index, "when", when)
	if not refusal.is_empty():
		return refusal
	var scale: Array = []
	var raw_scale: Variant = data.get("scale", [])
	if not (raw_scale is Array):
		return _refuse("bad_scale", mode, index)
	var scale_index: int = 0
	for entry: Variant in raw_scale as Array:
		var label: String = "scale[%d]" % scale_index
		if not (entry is Dictionary):
			return _refuse("bad_scale", mode, index, label)
		var times: Variant = (entry as Dictionary).get("times", null)
		if not _is_number(times) or float(times) <= 0.0:
			return _refuse("bad_scale_times", mode, index, label)
		var scale_when: Array = []
		refusal = _parse_conditions((entry as Dictionary).get("when", null), mode, index, label + ".when", scale_when)
		if not refusal.is_empty():
			return refusal
		scale.append({"when": scale_when, "times": float(times)})
		scale_index += 1
	row["plan"] = plan as String
	row["weight"] = float(weight)
	row["duration_s"] = duration
	row["commit_s"] = commit
	row["when"] = when
	row["scale"] = scale
	return ""


## `[min, max]` with 0 < min <= max as a Vector2, or null.
static func _range_of(raw: Variant) -> Variant:
	if not (raw is Array) or (raw as Array).size() != 2:
		return null
	var low: Variant = (raw as Array)[0]
	var high: Variant = (raw as Array)[1]
	if not _is_number(low) or not _is_number(high):
		return null
	if float(low) <= 0.0 or float(low) > float(high):
		return null
	return Vector2(float(low), float(high))


static func _parse_conditions(raw: Variant, mode: String, index: int, label: String, out: Array) -> String:
	if not (raw is Array):
		return _refuse("bad_when", mode, index, label)
	var position: int = 0
	for item: Variant in raw as Array:
		var where: String = "%s[%d]" % [label, position]
		if not (item is Dictionary):
			return _refuse("bad_when", mode, index, where)
		var condition: Dictionary = {}
		var reason: String = _parse_condition(item as Dictionary, condition)
		if not reason.is_empty():
			return _refuse(reason, mode, index, where)
		out.append(condition)
		position += 1
	return ""


## The reason a condition is refused for, or "" and the normalised condition in `out`.
static func _parse_condition(raw: Dictionary, out: Dictionary) -> String:
	var fact: Variant = raw.get("fact", null)
	if not (fact is String) or not FACTS.has(fact):
		return "unknown_fact"
	var op: Variant = raw.get("op", null)
	if not (op is String) or (op as String) not in OPS:
		return "unknown_op"
	var kind: int = int(FACTS[fact])
	var value: Variant = raw.get("value", null)
	# Which ops a type takes: bools compare for equality only, strings never order.
	if kind == TYPE_BOOL and op not in ["==", "!="]:
		return "op_not_allowed"
	if kind == TYPE_STRING and (op as String) in ORDERING_OPS:
		return "op_not_allowed"
	var items: Array = []
	if op == "in":
		if not (value is Array) or (value as Array).is_empty():
			return "bad_value_type"
		items = value as Array
	else:
		items = [value]
	var normalised: Array = []
	for item: Variant in items:
		match kind:
			TYPE_BOOL:
				if not (item is bool):
					return "bad_value_type"
				normalised.append(item)
			TYPE_STRING:
				if not (item is String):
					return "bad_value_type"
				if fact == "round_phase" and (item as String) not in ROUND_PHASES:
					return "bad_value"
				if fact == "bag_known_state" and (item as String) not in BAG_STATES:
					return "bad_value"
				if fact == "quota_role" and (item as String) not in TeamRoles.ROLES:
					return "bad_value"
				if fact == "order" and (item as String) not in PLANS:
					return "bad_value"
				normalised.append(item)
			_:
				if not _is_number(item):
					return "bad_value_type"
				if kind == TYPE_INT and float(item) != floorf(float(item)):
					return "bad_value_type"
				normalised.append(float(item))
	out["fact"] = fact as String
	out["op"] = op as String
	out["value"] = normalised if op == "in" else normalised[0]
	return ""
