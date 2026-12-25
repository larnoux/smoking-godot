extends RefCounted
## Only impossible sight lines return NO. Unknowns return MAYBE. Handles belong to one
## map and provider, and reversing the points can change the answer.

## No sight line can exist between the two places.
const NO: int = 0
## A sight line may exist; only a ray can tell.
const MAYBE: int = 1
## Every point of the first place sees every point of the second.
const YES: int = 2
## The handle of a point the provider cannot place.
const UNKNOWN: int = -1

## What stands behind the contract: "none" here, "map_pvs" in the provider over the map's data.
var kind: String = "none"
## True for a wrapper whose `may_see` depends on the exact two points (smoke between them).
var judges_points: bool = false
## Read through `_is_built`: a wrapper must follow the provider it wraps, and a subclass cannot
## redeclare a variable.
var built: bool:
	get:
		return _is_built()


func _is_built() -> bool:
	return false


## The handle of the place that contains `_point`, or `UNKNOWN`.
func locate(_point: Vector3) -> int:
	return UNKNOWN


## `NO`, `MAYBE` or `YES` for two handles; `UNKNOWN` on either side is `MAYBE`.
func relation(_a: int, _b: int) -> int:
	return MAYBE


## False only when `relation` proves the two points cannot see each other.
func may_see(from: Vector3, to: Vector3) -> bool:
	return relation(locate(from), locate(to)) != NO


## What the provider is and what it has done; a provider adds its own counters.
func stats() -> Dictionary:
	return {"kind": kind, "built": built}
