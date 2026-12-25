# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived Duel part and spawn rules: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_main.c (G_InitGame's
# mappart count 838-860, FindIntermissionPoint 1460-1512, ClearItems' spawn
# reset 2089-2161 and its Duel session call 3225), code/game/g_client.c
# (SelectRandomFurthestSpawnPoint's Duel short circuit 264-290 and its
# "couldn't find duel-spawnpoint" exit 333-338, SelectSpectatorSpawnPoint
# 608-609), code/game/g_spawn.c (the part/trio/name entity keys 117-119),
# code/qcommon/q_shared.h MAX_MAPPARTS 1089, code/game/g_local.h
# MAX_MAPPARTS_NAME_LENGTH 1206, code/qcommon/q_shared.c Q_strncpyz 723.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2010 Smokin' Guns. GNU GPL version 2 or later, as published by the Free Software Foundation.
# Distributed WITHOUT ANY WARRANTY. See the GPL for details.
extends RefCounted
## Claim points without RNG or actor IDs (g_client.c:264-290). Keep Quake coordinates
## (+X forward, +Y left, Z up) and angles in pitch, yaw, roll order in degrees.

const SourceMath = preload("res://scripts/domain/combat/source_math.gd")

## `q_shared.h:1089`.
const MAX_MAPPARTS := 32

## `g_local.h:1206`. `Q_strncpyz(dest, src, 20)` keeps 19 characters
## (`q_shared.c:723-735`): `du_highnoon` part 1 reads "Once Upon a Time St".
const MAX_PART_NAME_LENGTH := 20

## A part with no free point: the original prints "bug! couldn't find duel-spawnpoint!"
## (`g_client.c:333-338`), so a caller must report it, not substitute a spawn.
const NO_SPAWN := -1

## `g_maxmapparts`: `G_InitGame` counts entities with a non-zero `part`, not the largest
## `part` value; parts numbered 1, 2 and 7 count 3.
var _part_count: int = 0

## `intermission_names`, zero-based (`g_main.c:848` writes `[mappart-1]`), at most
## `MAX_MAPPARTS` long.
var _names := PackedStringArray()

var _inter_part := PackedInt32Array()
var _inter_origin := PackedVector3Array()
var _inter_angles := PackedVector3Array()
## part -> index into the intermission arrays, the first entity that claimed that part.
var _inter_by_part: Dictionary = {}

var _spawn_part := PackedInt32Array()
var _spawn_trio := PackedByteArray()
var _spawn_used := PackedByteArray()
var _spawn_origin := PackedVector3Array()
var _spawn_angles := PackedVector3Array()
## part -> PackedInt32Array of spawn indices, in the entity order it was built from.
var _spawn_by_part: Dictionary = {}


## Allocates; runs once per map. `intermissions` and `spawns` are the
## `info_player_intermission` and `info_player_deathmatch` entities, each a dictionary
## of its authored keys `part`, `name` (intermissions), `trio` (spawns), `origin`,
## `angle` (a yaw, `F_ANGLEHACK`) and `target`. They must be in entity order: "first
## unused point" means lowest-numbered (`G_Find`). `target_origins` maps a `targetname`
## to its origin; an unresolved `target` keeps `angle` (`g_client.c:281-289`).
func build(intermissions: Array, spawns: Array, target_origins: Dictionary = {}) -> void:
	_part_count = 0
	_names = PackedStringArray()
	_inter_part = PackedInt32Array()
	_inter_origin = PackedVector3Array()
	_inter_angles = PackedVector3Array()
	_inter_by_part = {}
	_spawn_part = PackedInt32Array()
	_spawn_trio = PackedByteArray()
	_spawn_used = PackedByteArray()
	_spawn_origin = PackedVector3Array()
	_spawn_angles = PackedVector3Array()
	_spawn_by_part = {}

	for raw: Variant in intermissions:
		var record := raw as Dictionary
		if record == null:
			continue
		var part: int = int(record.get("part", 0))
		var origin := record.get("origin", Vector3.ZERO) as Vector3
		var index: int = _inter_part.size()
		_inter_part.append(part)
		_inter_origin.append(origin)
		_inter_angles.append(_look_angles(record, origin, target_origins))
		# `g_main.c:844`.
		if not _is_part(part):
			continue
		_part_count += 1
		if not _inter_by_part.has(part):
			_inter_by_part[part] = index
		# `g_main.c:846-847`: `mappart > 0 && mappart <= MAX_MAPPARTS`.
		var authored_name: String = str(record.get("name", ""))
		if part <= MAX_MAPPARTS and not authored_name.is_empty():
			_store_name(part, authored_name)

	for raw: Variant in spawns:
		var record := raw as Dictionary
		if record == null:
			continue
		var part: int = int(record.get("part", 0))
		var origin := record.get("origin", Vector3.ZERO) as Vector3
		var index: int = _spawn_part.size()
		_spawn_part.append(part)
		_spawn_trio.append(1 if _is_trio_value(record.get("trio", 0)) else 0)
		_spawn_used.append(0)
		_spawn_origin.append(origin)
		_spawn_angles.append(_look_angles(record, origin, target_origins))
		if not _is_part(part):
			continue
		var bucket := PackedInt32Array()
		if _spawn_by_part.has(part):
			bucket = _spawn_by_part[part]
		bucket.append(index)
		_spawn_by_part[part] = bucket


## At least 1: a map with no parts plays as one (`g_main.c:855-858`).
func part_count() -> int:
	return maxi(_part_count, 1)


## Whether `part_count` is a count rather than the floor of 1.
func has_authored_parts() -> bool:
	return _part_count > 0


## One-based, as the entity key is; the only place the zero-based array is crossed.
func part_name(part: int) -> String:
	var slot: int = part - 1
	if slot < 0 or slot >= _names.size():
		return ""
	return _names[slot]


## Zero-based, as cgame indexes it (`g_main.c:3242-3243`). A copy.
func part_names() -> PackedStringArray:
	return _names.duplicate()


## `FindIntermissionPoint(part)`: a part with no intermission entity of its own uses the
## map's first one (`g_main.c:1474-1486`). `NO_SPAWN` only when the map has none.
func intermission_index(part: int) -> int:
	if _inter_by_part.has(part):
		return int(_inter_by_part[part])
	return 0 if _inter_part.size() > 0 else NO_SPAWN


func has_own_intermission(part: int) -> bool:
	return _inter_by_part.has(part)


## The part's spectator camera (`g_client.c:608-617`).
func intermission_origin(part: int) -> Vector3:
	var index: int = intermission_index(part)
	if index == NO_SPAWN:
		return Vector3.ZERO
	return _inter_origin[index]


## `level.intermission_angle`.
func intermission_look_angles(part: int) -> Vector3:
	var index: int = intermission_index(part)
	if index == NO_SPAWN:
		return Vector3.ZERO
	return _inter_angles[index]


## In entity order.
func part_spawn_indices(part: int) -> PackedInt32Array:
	if not _spawn_by_part.has(part):
		return PackedInt32Array()
	var bucket: PackedInt32Array = _spawn_by_part[part]
	return bucket.duplicate()


func part_trio_spawn_indices(part: int) -> PackedInt32Array:
	return _filter_by_trio(part, true)


## The points a trio player is refused.
func part_non_trio_spawn_indices(part: int) -> PackedInt32Array:
	return _filter_by_trio(part, false)


func spawn_count() -> int:
	return _spawn_part.size()


func spawn_part(index: int) -> int:
	return _spawn_part[index] if index >= 0 and index < _spawn_part.size() else 0


func is_trio_spawn(index: int) -> bool:
	return index >= 0 and index < _spawn_trio.size() and _spawn_trio[index] != 0


## `spot->used`.
func is_claimed(index: int) -> bool:
	return index >= 0 and index < _spawn_used.size() and _spawn_used[index] != 0


func claimed_count() -> int:
	var total: int = 0
	for value: int in _spawn_used:
		if value != 0:
			total += 1
	return total


func spawn_origin(index: int) -> Vector3:
	if index < 0 or index >= _spawn_origin.size():
		return Vector3.ZERO
	return _spawn_origin[index]


## The point's `target` when it has one, otherwise its `angle` (`g_client.c:276-289`).
func spawn_look_angles(index: int) -> Vector3:
	if index < 0 or index >= _spawn_angles.size():
		return Vector3.ZERO
	return _spawn_angles[index]


## `SelectRandomFurthestSpawnPoint`'s Duel branch (`g_client.c:264-290`): the first
## unused point in entity order, with no telefrag test and no randomness. The trio test
## is one-sided: a trio player is refused a plain point, not the converse.
func claim_spawn(part: int, is_trio: bool) -> int:
	if not _spawn_by_part.has(part):
		return NO_SPAWN
	var bucket: PackedInt32Array = _spawn_by_part[part]
	for index: int in bucket:
		if _spawn_used[index] != 0:
			continue
		if is_trio and _spawn_trio[index] == 0:
			continue
		_spawn_used[index] = 1
		return index
	return NO_SPAWN


## `ClearItems`' Duel clause (`g_main.c:2158-2161`), run at each session start
## (`:3225`): the only release; no single point is ever released.
func release_all_claims() -> void:
	for index: int in _spawn_used.size():
		_spawn_used[index] = 0


## The original tests non-zero (`g_main.c:844`); the port's spawn records write -1 for an
## absent key, and no authored point carries a negative value. Likewise for `trio`.
static func _is_part(part: int) -> bool:
	return part > 0


static func _is_trio_value(raw: Variant) -> bool:
	if raw is bool:
		return bool(raw)
	return int(raw) > 0


func _store_name(part: int, authored_name: String) -> void:
	while _names.size() < part:
		_names.append("")
	_names[part - 1] = authored_name.substr(0, MAX_PART_NAME_LENGTH - 1)


func _filter_by_trio(part: int, want_trio: bool) -> PackedInt32Array:
	var picked := PackedInt32Array()
	if not _spawn_by_part.has(part):
		return picked
	var bucket: PackedInt32Array = _spawn_by_part[part]
	for index: int in bucket:
		if (_spawn_trio[index] != 0) == want_trio:
			picked.append(index)
	return picked


func _look_angles(record: Dictionary, origin: Vector3, target_origins: Dictionary) -> Vector3:
	# F_ANGLEHACK: `angle` is a yaw and the rest of `s.angles` stays zero.
	var angles := Vector3(0.0, float(record.get("angle", 0.0)), 0.0)
	var target: String = str(record.get("target", ""))
	if target.is_empty() or not target_origins.has(target):
		return angles
	var aim_point := target_origins[target] as Vector3
	return SourceMath.vectoangles(aim_point - origin)
