extends RefCounted
## Deals a team's roles from the role table and one seeded stream, and redeals after a death. The
## minimums are filled in table order before the rest are drawn by weight, so chance cannot leave
## the bag unguarded. One invalid entry refuses the whole table.

## `guard_bag`, `guard_exit` and `hunt` are the defenders'; `go_bag`, `follow` and `flank` the robbers'.
const ROLES: Array[String] = ["guard_bag", "guard_exit", "hunt", "go_bag", "follow", "flank"]
## Read by path: `*.json` ships through the export include filter, not as a resource.
const DEFAULT_PATH: String = "res://scripts/domain/ai/data/bot_roles.json"
const SCHEMA_VERSION: int = 1

## mode -> side -> Array[Dictionary] of rows.
var roles_table: Dictionary = {}
## The last refusal, or "" after a successful load.
var error: String = ""


## What loading a path with no file behind it leaves. An adapter reads the file and calls `load_text`.
func refuse_missing_file(path: String) -> String:
	roles_table = {}
	error = "missing_file:" + path
	return error


## Returns "" and fills `roles_table`, or returns the refusal and leaves it empty.
func load_text(text: String) -> String:
	roles_table = {}
	var parsed: Dictionary = {}
	var refusal: String = _parse(text, parsed)
	if not refusal.is_empty():
		roles_table = {}
		error = refusal
		return refusal
	roles_table = parsed
	error = ""
	return ""


func has_side(mode: String, side: String) -> bool:
	return roles_table.has(mode) and (roles_table[mode] as Dictionary).has(side)


## A copy, in table order.
func rows_for(mode: String, side: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if not has_side(mode, side):
		return out
	for row: Dictionary in ((roles_table[mode] as Dictionary)[side] as Array):
		out.append(row.duplicate())
	return out


## bot id -> role. The ids are sorted first, so the order they are passed in does not matter.
## 1. The ids are shuffled, using exactly `ids.size() - 1` calls of `rng`.
## 2. Each row's `min` is filled from the front of the shuffle, in table order. With fewer bots than
##    the mins add up to, the bots run out partway through the table: one defender guards the bag.
## 3. Each bot still without a role draws one by weight, one `rng.randf()` each.
static func deal(rows: Array[Dictionary], bot_ids: Array[String], rng: RandomNumberGenerator) -> Dictionary:
	var out: Dictionary = {}
	if rows.is_empty():
		return out
	var ids: Array[String] = bot_ids.duplicate()
	ids.sort()
	for i: int in range(ids.size() - 1, 0, -1):
		var j: int = rng.randi_range(0, i)
		var held: String = ids[i]
		ids[i] = ids[j]
		ids[j] = held
	var cursor: int = 0
	for row: Dictionary in rows:
		var need: int = int(row.min)
		while need > 0 and cursor < ids.size():
			out[ids[cursor]] = str(row.role)
			cursor += 1
			need -= 1
	var total: float = _total_weight(rows)
	for index: int in range(cursor, ids.size()):
		out[ids[index]] = _weighted_role(rows, total, rng)
	return out


## The roles after a role-holder died: `current` (bot id -> role) with only the `alive` bots
## changed, and only if some role's `min` is no longer met among them. Then the smallest number of
## bots move, one per missing slot, to fill the roles in table order:
## - a living bot with no role (or a role the table does not have) moves first;
## - otherwise a bot leaves a role that has MORE holders than its `min`, the lowest-weight role
##   first (a tie goes to the later row), and a bot of that role is picked by `rng`;
## - a role at its `min` is never raided, so a slot that cannot be filled stays empty.
## A living bot still without a role afterwards draws one by weight. Entries of dead bots are left
## as they were, so a bot that respawns keeps its old role and is counted again.
static func redeal(rows: Array[Dictionary], current: Dictionary, alive: Array[String], rng: RandomNumberGenerator) -> Dictionary:
	var out: Dictionary = current.duplicate()
	if rows.is_empty():
		return out
	var ids: Array[String] = alive.duplicate()
	ids.sort()
	var holders: Dictionary = {}
	for row: Dictionary in rows:
		holders[str(row.role)] = [] as Array[String]
	var free: Array[String] = []
	for id: String in ids:
		var role: String = str(current.get(id, ""))
		if holders.has(role):
			(holders[role] as Array[String]).append(id)
		else:
			free.append(id)
	for row: Dictionary in rows:
		var role: String = str(row.role)
		while (holders[role] as Array[String]).size() < int(row.min):
			var taker: String = _take(rows, holders, free, rng)
			if taker.is_empty():
				break
			(holders[role] as Array[String]).append(taker)
			out[taker] = role
	var total: float = _total_weight(rows)
	for id: String in free:
		out[id] = _weighted_role(rows, total, rng)
	return out


## A bot to move into a short role, removed from where it stood, or "" when none can be spared.
static func _take(rows: Array[Dictionary], holders: Dictionary, free: Array[String], rng: RandomNumberGenerator) -> String:
	if not free.is_empty():
		return free.pop_at(rng.randi_range(0, free.size() - 1))
	var donor: String = ""
	var donor_weight: float = INF
	for row: Dictionary in rows:
		var role: String = str(row.role)
		if (holders[role] as Array[String]).size() > int(row.min) and float(row.weight) <= donor_weight:
			donor = role
			donor_weight = float(row.weight)
	if donor.is_empty():
		return ""
	var pool: Array[String] = holders[donor]
	return pool.pop_at(rng.randi_range(0, pool.size() - 1))


static func _total_weight(rows: Array[Dictionary]) -> float:
	var total: float = 0.0
	for row: Dictionary in rows:
		total += maxf(0.0, float(row.weight))
	return total


## One weighted pick, always exactly one `randf`. A table whose weights are all 0 (which `load_text`
## refuses) gives the first row.
static func _weighted_role(rows: Array[Dictionary], total: float, rng: RandomNumberGenerator) -> String:
	var roll: float = rng.randf() * total
	var last: String = str(rows[0].role)
	var accumulated: float = 0.0
	for row: Dictionary in rows:
		var weight: float = maxf(0.0, float(row.weight))
		if weight <= 0.0:
			continue
		accumulated += weight
		last = str(row.role)
		if roll < accumulated:
			return last
	return last


static func _refuse(reason: String, mode: String = "", side: String = "", row: int = -1) -> String:
	var out: String = reason
	if not mode.is_empty():
		out += ":" + mode
		if not side.is_empty():
			out += "/" + side
			if row >= 0:
				out += "/%d" % row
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


## A mode holds `_about` (prose, skipped) and one object per side.
static func _parse_mode(mode: String, raw: Variant, into: Dictionary) -> String:
	if not (raw is Dictionary):
		return _refuse("bad_mode", mode)
	var sides: Dictionary = {}
	for side_key: Variant in (raw as Dictionary).keys():
		var side: String = str(side_key)
		if side.begins_with("_"):
			continue
		var rows: Array[Dictionary] = []
		var refusal: String = _parse_side(mode, side, (raw as Dictionary)[side_key], rows)
		if not refusal.is_empty():
			return refusal
		sides[side] = rows
	if sides.is_empty():
		return _refuse("no_sides", mode)
	into[mode] = sides
	return ""


static func _parse_side(mode: String, side: String, raw: Variant, rows: Array[Dictionary]) -> String:
	if not (raw is Dictionary) or not ((raw as Dictionary).get("roles", null) is Array) or ((raw as Dictionary).roles as Array).is_empty():
		return _refuse("no_roles", mode, side)
	var seen: Dictionary = {}
	var total: float = 0.0
	var index: int = 0
	for raw_row: Variant in (raw as Dictionary).roles as Array:
		if not (raw_row is Dictionary):
			return _refuse("bad_row", mode, side, index)
		var data: Dictionary = raw_row as Dictionary
		var role: Variant = data.get("role", null)
		if not (role is String) or (role as String) not in ROLES:
			return _refuse("unknown_role", mode, side, index)
		if seen.has(role):
			return _refuse("duplicate_role", mode, side, index)
		seen[role] = true
		var minimum: Variant = data.get("min", null)
		if not _is_number(minimum) or float(minimum) != floorf(float(minimum)):
			return _refuse("bad_min", mode, side, index)
		if float(minimum) < 0.0:
			return _refuse("negative_min", mode, side, index)
		var weight: Variant = data.get("weight", null)
		if not _is_number(weight):
			return _refuse("bad_weight", mode, side, index)
		if float(weight) < 0.0:
			return _refuse("negative_weight", mode, side, index)
		total += float(weight)
		rows.append({"role": role as String, "min": int(minimum), "weight": float(weight)})
		index += 1
	# A team has no fixed size, so a side whose weights are all 0 leaves bots with no role as soon
	# as it is bigger than the mins.
	if total <= 0.0:
		return _refuse("zero_weight_sum", mode, side)
	return ""
