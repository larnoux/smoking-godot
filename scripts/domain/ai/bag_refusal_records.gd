extends RefCounted
## The Bank Robbery robbers' refusal records for the lab, built from the arguments only: what a failed plan found of
## the bag's enclosure, the entry filed, and the detail of a step that failed. No decision reads them.


## The blocker names are copied because the facts keep their arrays for later calls.
static func enclosure_fields(reason: String, enclosure: Dictionary, stands_open: int, stands_joined: int, stands_blocked: int, reasons: Dictionary) -> Dictionary:
	return {
		"reason": reason,
		"stands_total": (enclosure.stands as Array[Vector3]).size(),
		"stands_open": stands_open,
		"stands_joined": stands_joined,
		"stands_blocked": stands_blocked,
		"blockers": (enclosure.blockers as Array[String]).duplicate(),
		"near": (enclosure.near as Array[Vector3]).size(),
		"blocker_reasons": reasons,
	}


static func entry(now: int, id: String, reason: String, index: int, point: Vector3, bag_state: String, detail: Dictionary) -> Dictionary:
	var out: Dictionary = {
		"now_ms": now, "id": id, "target_index": index, "point": point, "bag_state": bag_state, "reason": reason,
		"stands_total": 0, "stands_open": 0, "stands_joined": 0, "stands_blocked": 0, "blockers": [] as Array[String], "near": 0,
		"blocker_reasons": {},
	}
	for key: Variant in detail:
		if key != "trace":
			out[key] = detail[key]
	return out


static func step_failure_detail(why: Dictionary, stage: String, stand: Vector3, goal_outcome: String) -> Dictionary:
	var detail: Dictionary = {}
	for key: Variant in why:
		if key != "trace" and key != "reason":
			detail[key] = why[key]
	detail["stage"] = stage
	detail["stand"] = stand
	detail["goal_outcome"] = goal_outcome
	detail["enclose_reason"] = str(why.get("reason", ""))
	return detail
