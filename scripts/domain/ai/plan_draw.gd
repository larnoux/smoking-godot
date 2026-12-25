extends RefCounted
## Draw a plan from eligible rows weighted by context and temperament. Always consume
## three random draws for choice, duration and commitment, even when conditions differ,
## so seeded replays stay aligned.

const Temperament = preload("res://scripts/domain/ai/bot_temperament.gd")
const PlanTable = preload("res://scripts/domain/ai/plan_table.gd")


## `[{plan, weight}]` for every row that may be drawn now, in table order. Rows whose `when` does
## not hold, and rows whose effective weight is not above zero, are left out.
static func candidates(rows: Array[Dictionary], facts: Dictionary, temperament: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for row: Dictionary in rows:
		if not PlanTable.conditions_hold(row.get("when", []) as Array, facts):
			continue
		var plan: String = str(row.plan)
		var weight: float = float(row.weight)
		for entry: Variant in row.get("scale", []) as Array:
			if PlanTable.conditions_hold((entry as Dictionary).get("when", []) as Array, facts):
				weight *= float((entry as Dictionary).times)
		weight *= Temperament.weight_multiplier(plan, temperament)
		if weight > 0.0:
			out.append({"plan": plan, "weight": weight})
	return out


## `{plan, weight, duration_ms, commit_ms}`, or `{}` when nothing can be drawn (and then the
## generator is left untouched). The duration is scaled by the temperament, and the commitment
## never outlasts the plan.
static func draw(rows: Array[Dictionary], facts: Dictionary, temperament: Dictionary, rng: RandomNumberGenerator) -> Dictionary:
	var list: Array[Dictionary] = candidates(rows, facts, temperament)
	if list.is_empty():
		return {}
	var total: float = 0.0
	for candidate: Dictionary in list:
		total += float(candidate.weight)
	# The last candidate takes whatever rounding leaves, so a pick always lands.
	var roll: float = rng.randf() * total
	var chosen: Dictionary = list[list.size() - 1]
	var running: float = 0.0
	for candidate: Dictionary in list:
		running += float(candidate.weight)
		if roll < running:
			chosen = candidate
			break
	var row: Dictionary = {}
	for each: Dictionary in rows:
		if str(each.plan) == str(chosen.plan):
			row = each
			break
	var span: Vector2 = row.duration_s as Vector2
	var hold: Vector2 = row.commit_s as Vector2
	var duration_ms: int = roundi(rng.randf_range(span.x, span.y) * 1000.0 * Temperament.duration_multiplier(str(chosen.plan), temperament))
	var commit_ms: int = roundi(rng.randf_range(hold.x, hold.y) * 1000.0)
	return {"plan": chosen.plan, "weight": chosen.weight, "duration_ms": duration_ms, "commit_ms": mini(commit_ms, duration_ms)}


## A deterministic seed for one bot's own stream, `stream` being "plans" or "temperament", derived
## as the session's roam stream and the explore director's are.
static func stream_seed(session_seed: int, bot_id: String, stream: String) -> int:
	return hash(bot_id + ":" + stream) + session_seed
