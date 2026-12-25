extends RefCounted
## Plain rows of the team planner's host: a side's bag belief as the snapshot gives it, and the JSON form of the
## PLANNER log. It reads only its arguments.

const TeamBagKnowledge = preload("res://scripts/domain/ai/team_bag_knowledge.gd")


## The team's delayed belief; `believed` is `Vector3.INF` while it is a pedestal or nothing.
static func bag_of(bag: TeamBagKnowledge, points: PackedVector3Array) -> Dictionary:
	var belief: String = bag.state()
	var believed: Vector3 = Vector3.INF
	if belief == TeamBagKnowledge.OURS or belief == TeamBagKnowledge.THEIRS or belief == TeamBagKnowledge.DROPPED:
		believed = bag.believed_position(Vector3.ZERO)
	var empty: Array = []
	for index: int in points.size():
		if bag.known_empty(index):
			empty.append(index)
	return {
		"state": belief, "believed": believed, "carrier": bag.carrier_id(),
		"carrier_seen_ms": bag.carrier_seen_ms(), "updated_ms": bag.updated_ms(), "known_empty": empty,
	}


static func json_rows(trace: Array[Dictionary]) -> Array:
	var entries: Array = []
	for entry: Dictionary in trace:
		var orders: Dictionary = {}
		for id: Variant in entry.orders as Dictionary:
			var order: Dictionary = ((entry.orders as Dictionary)[id] as Dictionary).duplicate()
			if order.target is Vector3:
				order.target = json_target(order.target as Vector3)
			orders[str(id)] = order
		var row: Dictionary = entry.duplicate()
		row.orders = orders
		entries.append(row)
	return entries


static func json_target(at: Vector3) -> Array:
	return [snappedf(at.x, 0.01), snappedf(at.y, 0.01), snappedf(at.z, 0.01)]
