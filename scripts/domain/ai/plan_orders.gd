extends RefCounted
## A team planner's order on a bot's plan record, as data. It reads only its arguments.

## Metres within which an order's target is the same target, so that a new period's sum is not a new order.
const ORDER_SAME_TARGET_M: float = 2.0
const ORDER_DEFENDER_PREFIX: String = "defender:"
const ORDER_REFUSALS_KEEP: int = 16


static func same_order(standing: Dictionary, order: Dictionary) -> bool:
	return str(standing.plan) == str(order.plan) and str(standing.leader) == str(order.leader) and same_target(standing.target, order.target)


static func same_target(a: Variant, b: Variant) -> bool:
	if a is Vector3 and b is Vector3:
		return (a as Vector3).distance_to(b as Vector3) <= ORDER_SAME_TARGET_M
	return a == b


static func kept_order(order: Dictionary, now: int, expires_ms: int) -> Dictionary:
	return {"plan": str(order.plan), "target": order.target, "leader": str(order.leader), "role": str(order.role), "issued_ms": now, "expires_ms": expires_ms, "why": str(order.why)}


## Only the last `ORDER_REFUSALS_KEEP` are kept.
static func keep_refusal(refusals: Array[Dictionary], refused: Dictionary) -> void:
	refusals.append(refused)
	if refusals.size() > ORDER_REFUSALS_KEEP:
		refusals.pop_front()


## `bots`: id -> a record with `order_counts` and `order_refusals`.
static func figures(bots: Dictionary) -> Dictionary:
	var counted: Dictionary = {}
	var defender_counted: Dictionary = {}
	var refusals: Array = []
	for id: String in bots:
		var bot: RefCounted = bots[id]
		for key: Variant in bot.order_counts:
			var name_of: String = str(key)
			if name_of.begins_with(ORDER_DEFENDER_PREFIX):
				var plain: String = name_of.trim_prefix(ORDER_DEFENDER_PREFIX)
				defender_counted[plain] = int(defender_counted.get(plain, 0)) + int(bot.order_counts[key])
			else:
				counted[key] = int(counted.get(key, 0)) + int(bot.order_counts[key])
		for entry: Dictionary in bot.order_refusals:
			var row: Dictionary = entry.duplicate()
			row["id"] = id
			refusals.append(row)
	return {"counted": counted, "defender_counted": defender_counted, "refusals": refusals}
