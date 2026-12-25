extends RefCounted
## Which escape zone a bag carrier makes for: a weighted draw that favours near ones without making
## the carrier predictable. Distances are horizontal metres; a negative or non-finite one is never
## picked. A draw uses one caller-supplied roll, whatever the number of zones.

## Keeps the weight finite, and flattens it near the carrier.
const NEAR_M: float = 10.0


## 0 for a distance that is not usable.
static func weight(distance_m: float) -> float:
	if not is_finite(distance_m) or distance_m < 0.0:
		return 0.0
	var span: float = distance_m + NEAR_M
	return 1.0 / (span * span)


static func weights(distances: PackedFloat64Array) -> PackedFloat64Array:
	var out := PackedFloat64Array()
	for distance: float in distances:
		out.append(weight(distance))
	return out


## The zone index a `roll` in [0, 1) picks over the weights of `distances`, or -1 when no zone is usable. The last
## usable zone takes whatever rounding leaves, so a roll always lands.
static func pick(distances: PackedFloat64Array, roll: float) -> int:
	var list: PackedFloat64Array = weights(distances)
	var total: float = 0.0
	var last: int = -1
	for index: int in list.size():
		total += list[index]
		if list[index] > 0.0:
			last = index
	if last < 0:
		return -1
	var target: float = clampf(roll, 0.0, 0.999999999) * total
	var running: float = 0.0
	for index: int in list.size():
		if list[index] <= 0.0:
			continue
		running += list[index]
		if target < running:
			return index
	return last
