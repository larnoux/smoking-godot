# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived Duel spawn inputs: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_client.c -- the Duel spawn
# walk (:264-290) and a point facing its target (:276-289); q_math.c vectoangles (:460-466).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later. It is
# distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends RefCounted
## What `duel_parts.gd` is built from, made out of the arena's plain records, and the view a
## spawn point's look angles give. Reads only its arguments.


## In entity order, which the Duel spawn pick depends on: it takes the first unused point of the
## part, as `G_Find` walks. `proven` is not required: the original probes nothing here, not even
## `SpotWouldTelefrag` (`g_client.c:264-290`).
static func part_spawn_records(authored: Array) -> Array[Dictionary]:
	var picked: Array[Dictionary] = []
	for raw: Variant in authored:
		var record := raw as Dictionary
		if record == null or int(record.get("part", -1)) <= 0:
			continue
		picked.append(record)
	picked.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.get("entity_index", 0)) < int(b.get("entity_index", 0)))
	return picked


## `origin` stays in source space, the frame `duel_parts` resolves look directions in. A point
## with a `target` faces it (`g_client.c:276-289`), not its raw `angle`.
static func part_spawns(records: Array[Dictionary]) -> Array:
	var spawns: Array = []
	for record: Dictionary in records:
		spawns.append({
			"origin": record["source_origin"],
			"angle": float(record["angle_degrees"]),
			"part": int(record["part"]),
			"trio": int(record["trio"]),
			"target": str(record.get("target", "")),
		})
	return spawns


## Kept in entity order: the arena builds these straight off the entity lump.
static func intermission_points(spots: Array) -> Array:
	var intermissions: Array = []
	for raw: Variant in spots:
		var point := raw as Dictionary
		if point == null:
			continue
		intermissions.append({
			"origin": point.get("source_origin", Vector3.ZERO) as Vector3,
			"angle": float(point.get("angle_degrees", 0.0)),
			"part": int(point.get("part", -1)),
			"name": str(point.get("name", "")),
			"target": str(point.get("target", "")),
		})
	return intermissions


static func view_yaw(look_yaw_degrees: float) -> float:
	return deg_to_rad(look_yaw_degrees + 90.0)


## Source pitch is positive downwards and wrapped into 0..360 by `vectoangles` (`q_math.c:460-466`): unwrap, negate
## for an upward-positive aim, clamp to `limit` radians.
static func view_pitch(look_pitch_degrees: float, limit: float) -> float:
	var source_pitch: float = wrapf(look_pitch_degrees, -180.0, 180.0)
	return clampf(deg_to_rad(-source_pitch), -limit, limit)
