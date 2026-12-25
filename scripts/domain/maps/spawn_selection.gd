# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The original's spawn choosers (`SelectRandomFurthestSpawnPoint`, the initial and team
## variants) and the buy-zone test, pure: a random roll into the furthest half, then 700
## units of separation (`g_client.c:224-506`). Physical proof is `map_spawn_probe.gd`'s and
## arrives as `proven`. Distances in metres, 32 source units each.

## `G_IsAnyClientWithinRadius(spot->s.origin, 700, ignoreTeam)`, g_client.c:373, 389.
const SEPARATION_METRES: float = 700.0 / 32.0

## SMOKINGUNS `playerMins`/`playerMaxs` (`bg_misc.c:31-32`), not the compiled-out Quake hull
## at g_client.c:30-31. Port axes (x, up, z), metres. Not the port's own body:
## `would_telefrag` takes the hull to use.
const ORIGINAL_HULL_MINS := Vector3(-14.0, -24.0, -14.0) / 32.0
const ORIGINAL_HULL_MAXS := Vector3(14.0, 28.0, 14.0) / 32.0

## Every branch of the original is named, so a log can say which rule fired.
const REASON_SEPARATED := &"furthest_half_separated"
const REASON_UPWARD := &"upward_scan_separated"
const REASON_ROLLED := &"rolled_without_separation"
const REASON_TELEFRAG_FALLBACK := &"telefrag_fallback_first_authored"
const REASON_EMPTY := &"no_spawn_points"
## `SelectInitialSpawnPoint` found a `spawnflags & 1` start that does not telefrag.
const REASON_INITIAL := &"initial_spawnflag"
const REASON_TEAM_CLASS := &"team_class_rolled"
## Every point of the class would telefrag, so it rolled among those: Smokin' Guns' change,
## not Quake 3's (`g_team.c:1180-1188`).
const REASON_TEAM_TELEFRAG := &"team_class_telefrag_rolled"

## `g_team.c:1037`. Both lists are capped at it, and the walk stops when either fills.
const MAX_TEAM_SPAWN_POINTS: int = 32

## `G_TouchStartpoint`'s `Vector3(300, 300, 300)` range (`g_active.c:448`), source units:
## one number, so it cannot be read anisotropically.
const BUY_ZONE_RANGE: float = 300.0

## `spot->spawnflags & 0x01` (g_client.c:578).
const SPAWNFLAG_INITIAL := 1


## `FL_NO_BOTS` / `FL_NO_HUMANS` (g_client.c:41-52). `honour_nobots = false` is for a
## caller that has decided to seat bots past `nobots` when the pool falls short.
static func allows(record: Dictionary, is_bot: bool, honour_nobots: bool = true) -> bool:
	if is_bot:
		return not (honour_nobots and bool(record.get("nobots", false)))
	return not bool(record.get("nohumans", false))


## The hull sits on `feet`: the arena stores feet, not the authored centre.
static func hull_box(feet: Vector3, hull: Vector3) -> AABB:
	return AABB(feet - Vector3(hull.x, 0.0, hull.z) * 0.5, Vector3(hull.x, hull.y, hull.z))


## `SpotWouldTelefrag`: any client blocks, living or dead; the health test is commented
## out in the original (g_client.c:131).
static func would_telefrag(feet: Vector3, occupants: Array, hull: Vector3) -> bool:
	var box := hull_box(feet, hull)
	for raw: Variant in occupants:
		var occupant := raw as Dictionary
		if occupant == null:
			continue
		if box.intersects(hull_box(occupant.get("position", Vector3.INF) as Vector3, hull)):
			return true
	return false


## `G_IsAnyClientWithinRadius` (g_utils.c:712-737): a living client, in three dimensions.
## `ignore_team` is the own team under `GT_TEAM`, else empty (g_client.c:366-367).
static func any_client_within(point: Vector3, radius: float, occupants: Array,
		ignore_team: StringName = &"") -> bool:
	var radius_squared := radius * radius
	for raw: Variant in occupants:
		var occupant := raw as Dictionary
		if occupant == null:
			continue
		if not bool(occupant.get("living", true)):
			continue
		if ignore_team != &"" and StringName(str(occupant.get("team", ""))) == ignore_team:
			continue
		if (point - (occupant.get("position", Vector3.INF) as Vector3)).length_squared() <= radius_squared:
			return true
	return false


## Indices of the allowed, non-telefragging starts, furthest from `avoid_point` first
## (g_client.c:307-330). Equal distances keep entity order, as the strict `>` leaves them.
static func furthest_first(pool: Array, avoid_point: Vector3, is_bot: bool,
		occupants: Array, hull: Vector3, honour_nobots: bool = true) -> PackedInt32Array:
	var scored: Array[Array] = []
	for index: int in pool.size():
		var record := pool[index] as Dictionary
		if record == null:
			continue
		var feet := record.get("feet", Vector3.INF) as Vector3
		if not (is_finite(feet.x) and is_finite(feet.y) and is_finite(feet.z)):
			continue
		if would_telefrag(feet, occupants, hull):
			continue
		if not allows(record, is_bot, honour_nobots):
			continue
		scored.append([feet.distance_to(avoid_point), index])
	# `sort_custom` is not stable, so ties are broken on the entity index.
	scored.sort_custom(func(a: Array, b: Array) -> bool:
		if is_equal_approx(float(a[0]), float(b[0])):
			return int(a[1]) < int(b[1])
		return float(a[0]) > float(b[0]))
	var order := PackedInt32Array()
	for entry: Array in scored:
		order.append(int(entry[1]))
	return order


## `{"index", "reason", "perfect"}`; `index` is -1 only for an empty pool. Every `request`
## key has a default. With nothing usable it takes the first start anyway: the original
## would rather telefrag than fail to spawn (g_client.c:343-353). Steps: design document.
static func select(pool: Array, request: Dictionary = {}) -> Dictionary:
	if pool.is_empty():
		return {"index": -1, "reason": REASON_EMPTY, "perfect": false}
	var avoid_point := request.get("avoid_point", Vector3.ZERO) as Vector3
	var occupants: Array = request.get("occupants", [])
	var is_bot := bool(request.get("is_bot", false))
	var ignore_team := StringName(str(request.get("ignore_team", "")))
	var hull := request.get("hull", ORIGINAL_HULL_MAXS - ORIGINAL_HULL_MINS) as Vector3
	var separation := float(request.get("separation", SEPARATION_METRES))
	var honour_nobots := bool(request.get("honour_nobots", true))
	var rng := request.get("rng", null) as RandomNumberGenerator
	if rng == null:
		rng = RandomNumberGenerator.new()
	var order := furthest_first(pool, avoid_point, is_bot, occupants, hull, honour_nobots)
	if order.is_empty():
		return {"index": 0, "reason": REASON_TELEFRAG_FALLBACK, "perfect": false}
	var count := order.size()
	var rolled := int(rng.randf() * float(count / 2))
	rolled = clampi(rolled, 0, count - 1)
	for i: int in range(rolled, -1, -1):
		if not any_client_within(pool[order[i]]["feet"] as Vector3, separation, occupants, ignore_team):
			return {"index": order[i], "reason": REASON_SEPARATED, "perfect": true}
	for i: int in range(rolled + 1, count - 1):
		if not any_client_within(pool[order[i]]["feet"] as Vector3, separation, occupants, ignore_team):
			return {"index": order[i], "reason": REASON_UPWARD, "perfect": true}
	return {"index": order[rolled], "reason": REASON_ROLLED, "perfect": false}


## `SelectInitialSpawnPoint`'s start, or -1 to fall through (`g_client.c:570-587`). Only
## the first allowed flagged start is tried; if it would telefrag, no later one is.
static func initial_index(pool: Array, request: Dictionary = {}) -> int:
	var occupants: Array = request.get("occupants", [])
	var is_bot := bool(request.get("is_bot", false))
	var hull := request.get("hull", ORIGINAL_HULL_MAXS - ORIGINAL_HULL_MINS) as Vector3
	var honour_nobots := bool(request.get("honour_nobots", true))
	for index: int in pool.size():
		var record := pool[index] as Dictionary
		if record == null or not allows(record, is_bot, honour_nobots):
			continue
		if int(record.get("spawnflags", 0)) & SPAWNFLAG_INITIAL == 0:
			continue
		if would_telefrag(record.get("feet", Vector3.INF) as Vector3, occupants, hull):
			return -1
		return index
	return -1


## `SelectInitialSpawnPoint` (g_client.c:562-596): a local client's first life.
static func select_initial(pool: Array, request: Dictionary = {}) -> Dictionary:
	var initial := initial_index(pool, request)
	if initial >= 0:
		return {"index": initial, "reason": REASON_INITIAL, "perfect": true}
	# The original's fall-through avoids `vec3_origin`, not the caller's point.
	var fallback := request.duplicate()
	fallback["avoid_point"] = Vector3.ZERO
	return select(pool, fallback)


## `SelectRandomTeamSpawnPoint` (`g_team.c:1038-1194`): `rand() % count` over the
## non-telefragging points of `request.classname`, not `select` with a filter: no
## distance, no separation, no `nobots`. -1 when the class has no points; the caller
## then falls through to the deathmatch chooser, as `SelectCTFSpawnPoint` does.
static func select_team(pool: Array, request: Dictionary = {}) -> Dictionary:
	var wanted := str(request.get("classname", "")).to_lower()
	var occupants: Array = request.get("occupants", [])
	var hull := request.get("hull", ORIGINAL_HULL_MAXS - ORIGINAL_HULL_MINS) as Vector3
	var rng := request.get("rng", null) as RandomNumberGenerator
	if rng == null:
		rng = RandomNumberGenerator.new()
	var good: Array[int] = []
	var bad: Array[int] = []
	if not wanted.is_empty():
		for index: int in pool.size():
			var record := pool[index] as Dictionary
			if record == null or str(record.get("classname", "")).to_lower() != wanted:
				continue
			if would_telefrag(record.get("feet", Vector3.INF) as Vector3, occupants, hull):
				bad.append(index)
			else:
				good.append(index)
			if good.size() == MAX_TEAM_SPAWN_POINTS or bad.size() == MAX_TEAM_SPAWN_POINTS:
				break
	var reason := REASON_TEAM_CLASS
	var chosen: Array[int] = good
	if chosen.is_empty():
		reason = REASON_TEAM_TELEFRAG
		chosen = bad
	if chosen.is_empty():
		return {"index": -1, "reason": REASON_EMPTY, "perfect": false}
	var roll := rng.randi() % chosen.size()
	return {"index": chosen[roll], "reason": reason, "perfect": reason == REASON_TEAM_CLASS}


## `G_TouchStartpoint` (`g_active.c:444-524`), re-earned every frame: the player's origin
## within ±300 on every axis, height included, of a start point of their side's class.
## Origin against entity origin, not hull against box (`:508-517`). Source units.
static func in_buy_zone(pool: Array, origin_source: Vector3, classname: String) -> bool:
	var wanted := classname.to_lower()
	if wanted.is_empty():
		return false
	for index: int in pool.size():
		var record := pool[index] as Dictionary
		if record == null or str(record.get("classname", "")).to_lower() != wanted:
			continue
		var offset: Vector3 = origin_source - (record.get("source_origin", Vector3.INF) as Vector3)
		var reach := BUY_ZONE_RANGE
		if absf(offset.x) > reach or absf(offset.y) > reach or absf(offset.z) > reach:
			continue
		return true
	return false
