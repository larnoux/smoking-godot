# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Where a Bank Robbery round can be won: the `trigger_escape` volumes a map authors.
## `SP_trigger_escape` clears its contents and svFlags (`g_trigger.c:150-151`);
## `G_TouchTriggers` finds it by entity type `ET_ESCAPE` (`g_active.c:290-297`), so a
## filter on contents would make every escape volume dead.
## Answers the broad-phase box overlap only; the brush contact test needs a physics world.
## Source: Smokin' Guns v1.1 commit 633725a6276cf2ab1be878d37fde0c953e79668a.

## `TEAM_SPECTATOR` (`bg_public.h` `team_t`), repeated rather than imported from
## `team_state.gd` to keep the mode tree out of the map bundle key (see the design document).
const TEAM_SPECTATOR: int = 3

const NO_ZONE: int = -1

## `SV_LinkEntity`'s outward pad, source units (`sv_world.c:275-279`). `G_TouchTriggers`
## does not pad the player (`g_active.c:277`), so the pad is applied once, here.
const LINK_PAD: float = 1.0

## A live client's link box, source units, z up: `playerMins`/`playerMaxs` (`g_client.c:30-31`).
## Not the pmove hull `{-14, -14, MINS_Z}` of `bg_misc.c`, which is a unit narrower.
const BODY_MINS := Vector3(-15.0, -15.0, -24.0)
const BODY_MAXS := Vector3(15.0, 15.0, 32.0)

## In authored order: `bounds` (the model box offset by `origin`, source units) and `fields`.
var _zones: Array[Dictionary] = []


## `zone_bounds` is the unpadded model box in source units; the pad is applied per query.
func add(zone_bounds: AABB, zone_fields: Dictionary = {}) -> int:
	_zones.append({"bounds": zone_bounds, "fields": zone_fields.duplicate(true)})
	return _zones.size() - 1


func count() -> int:
	return _zones.size()


func is_empty() -> bool:
	return _zones.is_empty()


## The volume's own box, source units, unpadded. `AABB()` for an index out of range.
func bounds(index: int) -> AABB:
	if index < 0 or index >= _zones.size():
		return AABB()
	return _zones[index]["bounds"]


func fields(index: int) -> Dictionary:
	if index < 0 or index >= _zones.size():
		return {}
	return _zones[index]["fields"]


## `s.angles2` (`g_trigger.c:153-155`), which the client draws as the escape marker. The
## original reads the padded box; the pad is symmetric, so the centre is the same.
func midpoint(index: int) -> Vector3:
	return bounds(index).get_center()


func midpoints() -> Array:
	var result: Array = []
	for index in range(_zones.size()):
		result.append(midpoint(index))
	return result


## Lowest index wins; the original takes whichever the area tree reaches first, and the
## one-shot `g_goldescaped` makes the choice immaterial. `mins`/`maxs` are the body box
## offset by its origin and unpadded, as `G_TouchTriggers` composes it (`g_active.c:278-280`).
func zone_at(mins: Vector3, maxs: Vector3) -> int:
	for index in range(_zones.size()):
		if boxes_overlap(_padded(index), mins, maxs):
			return index
	return NO_ZONE


## `SV_AreaEntities_r`'s test (`sv_world.c:395-400`): only a strict separation rejects, so
## boxes sharing a face overlap. `AABB.intersects` treats a shared face as no overlap.
static func boxes_overlap(box: AABB, mins: Vector3, maxs: Vector3) -> bool:
	var box_max: Vector3 = box.end
	for axis in range(3):
		if box.position[axis] > maxs[axis] or box_max[axis] < mins[axis]:
			return false
	return true


## A spectator touches no escape volume (`g_active.c:303-313`). `>=`, not `==`:
## `TEAM_RED_SPECTATOR` and `TEAM_BLUE_SPECTATOR` sit above it, so a dead round-mode
## player waiting out the round cannot escape either.
static func may_touch(session_team: int) -> bool:
	return session_team < TEAM_SPECTATOR


## Whether the touch wins the round (`PW_GOLD`, `g_goldescaped`) is `robbery_state.gd`'s question.
func touched_by(session_team: int, mins: Vector3, maxs: Vector3) -> int:
	if not may_touch(session_team):
		return NO_ZONE
	return zone_at(mins, maxs)


## `origin_source` is in source space, z up, as `Body.to_source` gives it; the hull is
## added in that space (`g_active.c:278-280`).
func touched_by_origin(session_team: int, origin_source: Vector3) -> int:
	return touched_by(session_team, origin_source + BODY_MINS, origin_source + BODY_MAXS)


## The volume whose midpoint is closest, source units; `NO_ZONE` on a map that authors none.
func nearest(point: Vector3) -> int:
	var best: int = NO_ZONE
	var best_distance: float = 0.0
	for index in range(_zones.size()):
		var distance: float = point.distance_squared_to(midpoint(index))
		if best == NO_ZONE or distance < best_distance:
			best = index
			best_distance = distance
	return best


func _padded(index: int) -> AABB:
	return bounds(index).grow(LINK_PAD)
