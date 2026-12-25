# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed portions retain notices from the Smokin' Guns 1.1 sources named below:
# Copyright (C) 1999-2005 Id Software, Inc.
extends RefCounted
## The areas of a Tech 3 map and the area portals between them, without a node.
## Every area starts apart (cm_load.c:300-305); only a mover standing in two joins them
## (g_mover.c:707, 814). The answer gates which entities the server sends
## (sv_snapshot.c:372-380) and which leaves the renderer marks (cm_test.c:455-482).
## The source quirks it keeps are listed in the design document.

## `cm.numAreas`.
var area_count: int = 0
## `cm.areaPortals`: `area_count` squared reference counts. Nothing but `adjust` writes them.
var portals := PackedInt32Array()
## `cm.areas[i].floodnum`, by area.
var flood := PackedInt32Array()


## `CMod_LoadLeafs` (cm_load.c:292-305): the count is one more than the highest area, every pair apart.
func configure(leaf_areas: PackedInt32Array) -> void:
	area_count = count_areas(leaf_areas)
	portals = PackedInt32Array()
	portals.resize(area_count * area_count)
	portals.fill(0)
	flood = PackedInt32Array()
	flood.resize(area_count)
	flood_connections()


## `cm.numAreas` for a table of leaf areas: cm_load.c:300-301.
static func count_areas(leaf_areas: PackedInt32Array) -> int:
	var count := 0
	for area: int in leaf_areas:
		if area >= count:
			count = area + 1
	return count


## `CM_FloodAreaConnections` (cm_test.c:367-384): every area gets the number of the set it floods into.
func flood_connections() -> void:
	flood.fill(0)
	var number := 0
	for area in range(area_count):
		if flood[area] != 0:
			continue
		number += 1
		_flood_area(area, number)


## `CM_FloodArea_r` (cm_test.c:335-355). A count above zero joins two areas, in either direction.
func _flood_area(area: int, number: int) -> void:
	if flood[area] != 0:
		return
	flood[area] = number
	var row := area * area_count
	for other in range(area_count):
		if portals[row + other] > 0:
			_flood_area(other, number)


## `CM_AdjustAreaPortalState` (cm_test.c:390-410). A negative area is ignored. An area past
## the count or a count going below zero is `ERR_DROP` there (:395-397, :405-407); here it
## is refused with a warning. Returns whether any count changed.
func adjust(area1: int, area2: int, open: bool) -> bool:
	if area1 < 0 or area2 < 0:
		return false
	if area1 >= area_count or area2 >= area_count:
		push_warning("map_area_rules: bad area number %d %d of %d" % [area1, area2, area_count])
		return false
	var there := area1 * area_count + area2
	var back := area2 * area_count + area1
	if not open and portals[back] <= 0:
		push_warning("map_area_rules: negative reference count between areas %d and %d" % [area1, area2])
		return false
	var step := 1 if open else -1
	portals[there] += step
	portals[back] += step
	flood_connections()
	return true


## `CM_AreasConnected` (cm_test.c:418-438).
func connected(area1: int, area2: int) -> bool:
	if area1 < 0 or area2 < 0 or area1 >= area_count or area2 >= area_count:
		return false
	return flood[area1] == flood[area2]


## The area half of `SV_AddEntitiesVisibleFromPoint` (sv_snapshot.c:372-380): "doors can legally
## straddle two areas, so we may need to check another one".
func sends_entity(eye_area: int, area: int, area2: int) -> bool:
	return connected(eye_area, area) or connected(eye_area, area2)


## `tr.refdef.areamask` for an eye in `eye_area`, by area: 1 stops the renderer marking a leaf of
## that area (cm_test.c:455-482, then the inversion at sv_snapshot.c:506).
func area_mask(eye_area: int) -> PackedByteArray:
	var mask := PackedByteArray()
	mask.resize(area_count)
	mask.fill(0)
	if eye_area < 0 or eye_area >= area_count:
		return mask
	var number := flood[eye_area]
	for area in range(area_count):
		if flood[area] != number:
			mask[area] = 1
	return mask


## The loop of `SV_LinkEntity` that sets an entity's areas (sv_world.c:302-316), over the leaves
## `CM_BoxLeafnums` stored, in their order. `Vector2i(areanum, areanum2)`, each -1 for none.
static func link_areas(leaf_list: PackedInt32Array, leaf_areas: PackedInt32Array) -> Vector2i:
	var first := -1
	var second := -1
	for leaf: int in leaf_list:
		var area := leaf_areas[leaf]
		if area != -1:
			if first != -1 and first != area:
				second = area
			else:
				first = area
	return Vector2i(first, second)
