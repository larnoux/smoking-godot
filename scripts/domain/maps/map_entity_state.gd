# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived mover and breakable state: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, g_mover.c and g_combat.c.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU General Public License version 2 or (at your option) later.
## Engine-independent state for one imported source-map entity. Transforms are in source
## units; the map adapter applies the (-x, z, y) / 32 conversion.
extends RefCounted


var id: String = ""
var source_fields: Dictionary = {}
# An older name for `source_fields`; new code reads `source_fields`.
var raw_fields: Dictionary = {}
var kind: String = "unknown"
var bounds_source: AABB = AABB()
var material_hint: String = "unknown"

var offset_source: Vector3 = Vector3.ZERO
var angles_source: Vector3 = Vector3.ZERO
var health: int = 0
var broken: bool = false
var status: String = "idle"

var open_offset_source: Vector3 = Vector3.ZERO
var open_angles_source: Vector3 = Vector3.ZERO
var travel_duration_ms: int = 1
var travel_elapsed_ms: int = 0
var wait_remaining_ms: int = -1
var wait_ms: int = 0
var rotation_axis: int = 1
var rotation_distance: float = 0.0
var automatic_return: bool = false
var trigger_only: bool = false
var crusher: bool = false
var opened_once: bool = false
var start_open: bool = false
var at_initial_position: bool = true
var moving_to_initial: bool = false
var motion_delay_ms: int = 0
## A door's `dmg`, dealt as `MOD_CRUSH` to a client it is blocked by, every blocked server
## frame (g_mover.c:1053-1077). Defaults to 0 for both door kinds (g_mover.c:1239-1242, :1394).
var blocked_damage: int = 0

## func_button with `health`: `takedamage` and no touch function (g_mover.c:1969-1975).
var shootable: bool = false

## trigger_hurt: what `hurt_touch` reads on each touch (g_trigger.c:415-441).
var hurt_damage: int = 0
var hurt_silent: bool = false
var hurt_no_protection: bool = false

## Periodic movers: `mover` holds the `pos` and `apos` trajectories; `offset_source` is
## relative to `mover_origin`. `mover_time_ms`/`mover_duration_ms` are the moving
## trajectory's `trTime`/`trDuration`, which a blocked mover backs up (g_mover.c:479-484).
var mover: Dictionary = {}
var mover_origin: Vector3 = Vector3.ZERO
## The `ent->damage` G_MoverPush reads.
var mover_damage: int = 0
var mover_time_ms: int = 0
var mover_duration_ms: int = 0
## Whether something stopped it on the last tick.
var mover_held: bool = false
var mover_initial_time_ms: int = 0
## What the last published record said.
var mover_published_time_ms: int = 0
var mover_published_held: bool = false
var mover_published_at_ms: int = 0

var initial_offset_source: Vector3 = Vector3.ZERO
var initial_angles_source: Vector3 = Vector3.ZERO
var initial_health: int = 0
var initial_status: String = "idle"


func snapshot() -> Dictionary:
	return {
		"id": id,
		"source_fields": source_fields.duplicate(true),
		"raw_fields": raw_fields.duplicate(true),
		"kind": kind,
		"bounds_source": bounds_source,
		"material_hint": material_hint,
		"offset_source": offset_source,
		"angles_source": angles_source,
		"health": health,
		"broken": broken,
		"status": status,
		"open_offset_source": open_offset_source,
		"open_angles_source": open_angles_source,
		"travel_duration_ms": travel_duration_ms,
		"travel_elapsed_ms": travel_elapsed_ms,
		"wait_remaining_ms": wait_remaining_ms,
		"wait_ms": wait_ms,
		"rotation_axis": rotation_axis,
		"rotation_distance": rotation_distance,
		"automatic_return": automatic_return,
		"trigger_only": trigger_only,
		"crusher": crusher,
		"start_open": start_open,
		"at_initial_position": at_initial_position,
		"moving_to_initial": moving_to_initial,
		"motion_delay_ms": motion_delay_ms,
		"blocked_damage": blocked_damage,
	}
