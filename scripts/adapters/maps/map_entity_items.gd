# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived item placement: SG 1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/game/g_items.c (G_SpawnItem, FinishSpawningItem), server/sv_world.c
# SV_ClipMoveToEntities, qcommon/cm_trace.c CM_Trace. Copyright 1999-2005 Id
# Software; 2000-2003 Iron Claw; 2005-2012 Smokin' Guns. GNU GPL version 2 or
# later; without warranty.
extends RefCounted
## Where every pickup a map places comes to rest, read once per map load: each item's
## `G_SetItemBox` box swept 4096 units down against the BSP's brushes and the brush
## entities already solid. `map_item_rules.gd` decides the rest from these rows.
##
## A row is `{entity_index, item_class, origin_source, startsolid, fields}`, with
## `fields` limited to `map_item_rules.RULE_FIELDS`. Rows carry no game type, so one baked
## set serves every mode, and every pickup entity gets one, start-solid included.

const Rules = preload("res://scripts/domain/maps/map_item_rules.gd")
const MapItemBrushWorld = preload("res://scripts/adapters/maps/map_item_brush_world.gd")


## Returns `{"error", "world", "rows", "startsolid"}`. `startsolid` counts rows the
## original frees outright: a fact about the map, not a failure. The world has no light grid.
static func drops(records: Array, bsp_path: String) -> Dictionary:
	var empty: Array[Dictionary] = []
	if records.is_empty():
		return {"error": "item_world_no_entities", "world": null, "rows": empty, "startsolid": 0}
	var world: RefCounted = MapItemBrushWorld.from_bsp(bsp_path)
	var error := str(world.get("error"))
	if not error.is_empty():
		return {"error": error, "world": null, "rows": empty, "startsolid": 0}
	# SV_ClipMoveToEntities: the drop lands on linked brush entities as well as on the
	# world, such as dm_train's func_static bar.
	for record: Dictionary in records:
		var solid_fields: Dictionary = record.get("fields", {})
		if Rules.blocks_item_drop(solid_fields):
			world.call("add_brush_model",
				str(solid_fields.model).substr(1).to_int(),
				_source_vector(solid_fields.get("origin", "0 0 0")))
	var rows: Array[Dictionary] = []
	var startsolid := 0
	for record: Dictionary in records:
		var fields: Dictionary = record.get("fields", {})
		var classname := str(fields.get("classname", ""))
		if not Rules.ITEMS.has(classname):
			continue
		var rest: Dictionary = Rules.rest_origin(world, classname,
			_source_vector(fields.get("origin", "0 0 0")))
		if bool(rest.startsolid):
			startsolid += 1
		rows.append({
			"entity_index": int(record.get("index", -1)),
			"item_class": classname,
			"origin_source": rest.origin as Vector3,
			"startsolid": bool(rest.startsolid),
			"fields": Rules.rule_fields(fields),
		})
	return {"error": "", "world": world, "rows": rows, "startsolid": startsolid}


## Anything short of three numbers is the origin. Not the arena's copy, which
## maps tabs to spaces: these rows are baked, so the parse must not change.
static func _source_vector(value: Variant) -> Vector3:
	var parts := str(value).split_floats(" ", false)
	if parts.size() < 3:
		return Vector3.ZERO
	return Vector3(parts[0], parts[1], parts[2])
