## Serializable movement state, shared by every host that moves an actor. Godot physics
## nodes stay with the adapter.
extends RefCounted


const WaterMovementRules = preload("res://scripts/domain/movement/water_movement_rules.gd")

var position: Vector3 = Vector3.ZERO
var velocity: Vector3 = Vector3.ZERO
var grounded: bool = false
var crouched: bool = false
## -1 fully left, +1 fully right. A port addition, not a source rule.
var lean: float = 0.0
var jump_latched: bool = false
## PM_SetWaterLevel's 0..3 depth classification and the content bits it found.
var water_level: int = 0
var water_type: int = 0
var previous_water_level: int = 0
## PMF_TIME_WATERJUMP's remaining pm_time, in milliseconds.
var water_jump_time_ms: int = 0
## ps.stats[STAT_KNOCKTIME], ms: <0 after a PART_LOWER hit, >0 after another located hit
## (g_combat.c:1821-1827); its magnitude grows to KNOCKTIME 500, which ends it (g_active.c:1511-1521).
## Quarters PM_Accelerate (bg_pmove.c:401-404); halves the legs clip's speed (g_active.c:1657-1671).
var knock_time_ms: int = 0
## PMF_TIME_KNOCKBACK's pm_time, ms: `knockback * 2` clamped to 50..200 (g_combat.c:1874-1886).
## While it runs the ground has no friction (bg_pmove.c:319-326) and PM_WalkMove accelerates
## and falls as if airborne (bg_pmove.c:986-999).
var knockback_time_ms: int = 0
## P_WorldEffects' airOutTime and the escalating drowning damage beside it.
var air_remaining_ms: int = WaterMovementRules.SOURCE_AIR_MS
var drown_damage: int = WaterMovementRules.SOURCE_DROWN_BASE_DAMAGE


func to_dictionary() -> Dictionary:
	return {
		"position": position,
		"velocity": velocity,
		"grounded": grounded,
		"crouched": crouched,
		"lean": lean,
		"jump_latched": jump_latched,
		"water_level": water_level,
		"water_type": water_type,
		"water_jump_time_ms": water_jump_time_ms,
		"air_remaining_ms": air_remaining_ms,
		"knock_time_ms": knock_time_ms,
		"knockback_time_ms": knockback_time_ms,
	}
