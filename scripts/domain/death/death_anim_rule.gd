# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived domain logic: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/g_combat.c:944-1000 (player_die fall-off check and
# death event), 1236-1277 and 1373-1414 (G_LocationDamage direction and death
# clip); code/game/g_client.c:792-839 (CopyToBodyQue hold clips);
# code/cgame/cg_main.c:1003-1015 and cg_event.c:1885-1898 (death sounds);
# code/cgame/cg_players.c:3644-3835 (client fall-off slide and landing);
# code/game/bg_public.h:102 (FALLOFF_RANGE), 1491-1512 (hit locations);
# code/game/bg_misc.c:2612-2616 (TR_GRAVITY_LOW2).
# Original source notices:
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or (at your option) later.
# Distributed WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU GPL for details.
extends RefCounted
## Which death clip a body plays, whether it falls off a ledge, and which clip it then
## holds, as Smokin' Guns decides them; the caller supplies the one physics probe.
## The death clip is `lasthurt_anim`, which ClientSpawn's memset (g_client.c:1902/1918)
## resets to BOTH_DEATH_DEFAULT: a death with no location (a fall, drowning, explosion)
## plays the last located hit's clip of this life. The caller keeps it per participant.
## Source space: Quake units, Z up, yaw in degrees.

const AnimConfig = preload("res://scripts/domain/characters/animation_config.gd")
const DeathRecord = preload("res://scripts/domain/death/death_record.gd")
const MovementSettings = preload("res://scripts/domain/movement/movement_settings.gd")

const HitLocations = preload("res://scripts/domain/combat/hit_locations.gd")
const LocationDamage = preload("res://scripts/domain/damage/location_damage.gd")
const HIT_HEAD := HitLocations.HEAD
const HIT_NECK := HitLocations.NECK
const HIT_SHOULDER_R := HitLocations.SHOULDER_R
const HIT_UPPER_ARM_R := HitLocations.UPPER_ARM_R
const HIT_LOWER_ARM_R := HitLocations.LOWER_ARM_R
const HIT_HAND_R := HitLocations.HAND_R
const HIT_SHOULDER_L := HitLocations.SHOULDER_L
const HIT_UPPER_ARM_L := HitLocations.UPPER_ARM_L
const HIT_LOWER_ARM_L := HitLocations.LOWER_ARM_L
const HIT_HAND_L := HitLocations.HAND_L
const HIT_CHEST := HitLocations.CHEST
const HIT_STOMACH := HitLocations.STOMACH
const HIT_UPPER_LEG_R := HitLocations.UPPER_LEG_R
const HIT_LOWER_LEG_R := HitLocations.LOWER_LEG_R
const HIT_FOOT_R := HitLocations.FOOT_R
const HIT_UPPER_LEG_L := HitLocations.UPPER_LEG_L
const HIT_LOWER_LEG_L := HitLocations.LOWER_LEG_L
const HIT_FOOT_L := HitLocations.FOOT_L
const HIT_PELVIS := HitLocations.PELVIS
const NUM_HIT_LOCATIONS := HitLocations.COUNT

## bg_public.h FALLOFF_RANGE.
const FALLOFF_RANGE := 150.0
## The column that must be free FALLOFF_RANGE ahead or behind.
const FALLOFF_SPACE_MINS := Vector3(-20.0, -20.0, -180.0)
const FALLOFF_SPACE_MAXS := Vector3(20.0, 20.0, 30.0)
## The box swept from the victim to that column: nothing may be in the way.
const FALLOFF_PATH_MINS := Vector3(-20.0, -20.0, -19.0)
const FALLOFF_PATH_MAXS := Vector3(20.0, 20.0, 20.0)

## cg_players.c client slide: nothing for 200 ms, then an eased push of
## FALLOFF_RANGE along the legs' forward axis over 1500 ms, continuing linearly.
const FALLOFF_ACCEL_START_MS := 200
const FALLOFF_ACCEL_LENGTH_MS := 1500
## TR_GRAVITY_LOW2: z drops by 0.4 * DEFAULT_GRAVITY * t^2 (bg_public.h:41).
const FALLOFF_GRAVITY_SCALE := 0.4
## The landing clip starts once the body is > 100 u below its start and ground (normal
## z > 0.75) is < 130 u below it.
const FALLOFF_LAND_MIN_DROP := 100.0
const FALLOFF_LAND_MAX_GROUND_DISTANCE := 130.0
## The slide's collision box.
const FALLOFF_BODY_MINS := Vector3(-20.0, -20.0, -24.0)
const FALLOFF_BODY_MAXS := Vector3(20.0, 20.0, 15.0)

## `cgs.media.snd_death`, indexed by `death_sound_index`.
const DEATH_SOUNDS: PackedStringArray = [
	"sound/player/death_default.wav", "sound/player/death_head.wav",
	"sound/player/death_arm.wav", "sound/player/death_arm.wav",
	"sound/player/death_chest.wav", "sound/player/death_stomach.wav",
	"sound/player/death_leg.wav", "sound/player/death_leg.wav",
	"sound/player/death_falloff.wav", "sound/player/death_falloff.wav",
	"sound/player/death_land.wav",
]
const LAND_SOUND_INDEX := 10


## G_LocationDamage's second switch. Only BACK turns a chest or stomach hit into the
## default clip; NONE acts as FRONT, as `direction != LOCATION_BACK` does.
static func death_anim_for_hit(location: int, direction: int) -> int:
	match location:
		HIT_HEAD:
			return AnimConfig.BOTH_DEATH_HEAD
		HIT_CHEST:
			return AnimConfig.BOTH_DEATH_DEFAULT if direction == DeathRecord.DIRECTION_BACK else AnimConfig.BOTH_DEATH_CHEST
		HIT_STOMACH:
			return AnimConfig.BOTH_DEATH_DEFAULT if direction == DeathRecord.DIRECTION_BACK else AnimConfig.BOTH_DEATH_STOMACH
		HIT_UPPER_ARM_L, HIT_LOWER_ARM_L, HIT_HAND_L:
			return AnimConfig.BOTH_DEATH_ARM_L
		HIT_UPPER_ARM_R, HIT_LOWER_ARM_R, HIT_HAND_R:
			return AnimConfig.BOTH_DEATH_ARM_R
		HIT_UPPER_LEG_L, HIT_LOWER_LEG_L, HIT_FOOT_L:
			return AnimConfig.BOTH_DEATH_LEG_L
		HIT_UPPER_LEG_R, HIT_LOWER_LEG_R, HIT_FOOT_R:
			return AnimConfig.BOTH_DEATH_LEG_R
	return AnimConfig.BOTH_DEATH_DEFAULT


## `location_flag` is `LocationDamage.impact_direction`'s, or 0 for a hit not located.
static func record_direction(location_flag: int) -> int:
	if location_flag == LocationDamage.LOCATION_FRONT:
		return DeathRecord.DIRECTION_FRONT
	if location_flag == LocationDamage.LOCATION_BACK:
		return DeathRecord.DIRECTION_BACK
	return DeathRecord.DIRECTION_NONE


static func death_anim_for_impact(location: int, target_origin: Vector3, impact_point: Vector3, target_view_yaw: float) -> int:
	var flag: int = LocationDamage.impact_direction(target_origin, impact_point, target_view_yaw)
	return death_anim_for_hit(location, record_direction(flag))


## player_die's ledge check; only a grounded victim falls off. `probe(start, end, mins,
## maxs)` answers {"fraction", "start_solid", "all_solid"} for a MASK_SHOT box trace that
## ignores the victim, as the original's three traces do.
static func decide_falloff(origin: Vector3, view_yaw: float, grounded: bool, probe: Callable) -> Dictionary:
	var result := {"anim": -1, "falloff": DeathRecord.FALLOFF_NONE, "target": origin}
	if not grounded:
		return result
	var yaw_radians := deg_to_rad(view_yaw)
	var forward := Vector3(cos(yaw_radians), sin(yaw_radians), 0.0)
	var target := origin + forward * FALLOFF_RANGE
	var anim := -1
	if _box_is_free(probe, target):
		anim = AnimConfig.BOTH_FALL
	else:
		target = origin - forward * FALLOFF_RANGE
		if _box_is_free(probe, target):
			anim = AnimConfig.BOTH_FALL_BACK
	if anim < 0:
		# The original still sweeps to the rear column here, to no effect.
		return result
	var sweep: Dictionary = probe.call(origin, target, FALLOFF_PATH_MINS, FALLOFF_PATH_MAXS)
	if float(sweep.get("fraction", 0.0)) != 1.0:
		return result
	result["anim"] = anim
	result["falloff"] = DeathRecord.FALLOFF_FORWARD if anim == AnimConfig.BOTH_FALL else DeathRecord.FALLOFF_BACK
	result["target"] = target
	return result


## `falloff_anim` is `decide_falloff(...)["anim"]`.
static func choose_death_anim(last_hurt_anim: int, falloff_anim: int) -> int:
	if falloff_anim >= 0:
		return falloff_anim
	return last_hurt_anim


## CopyToBodyQue's one-frame hold clip.
static func dead_hold_anim(anim: int) -> int:
	match anim & ~AnimConfig.ANIM_TOGGLEBIT:
		AnimConfig.BOTH_DEATH_HEAD, AnimConfig.BOTH_DEAD_HEAD:
			return AnimConfig.BOTH_DEAD_HEAD
		AnimConfig.BOTH_DEATH_ARM_L, AnimConfig.BOTH_DEAD_ARM_L:
			return AnimConfig.BOTH_DEAD_ARM_L
		AnimConfig.BOTH_DEATH_ARM_R, AnimConfig.BOTH_DEAD_ARM_R:
			return AnimConfig.BOTH_DEAD_ARM_R
		AnimConfig.BOTH_DEATH_CHEST, AnimConfig.BOTH_DEAD_CHEST:
			return AnimConfig.BOTH_DEAD_CHEST
		AnimConfig.BOTH_DEATH_STOMACH, AnimConfig.BOTH_DEAD_STOMACH:
			return AnimConfig.BOTH_DEAD_STOMACH
		AnimConfig.BOTH_DEATH_LEG_L, AnimConfig.BOTH_DEAD_LEG_L:
			return AnimConfig.BOTH_DEAD_LEG_L
		AnimConfig.BOTH_DEATH_LEG_R, AnimConfig.BOTH_DEAD_LEG_R:
			return AnimConfig.BOTH_DEAD_LEG_R
		AnimConfig.BOTH_FALL, AnimConfig.BOTH_FALL_BACK, AnimConfig.BOTH_DEATH_LAND, AnimConfig.BOTH_DEAD_LAND:
			return AnimConfig.BOTH_DEAD_LAND
	return AnimConfig.BOTH_DEAD_DEFAULT


## `EV_DEATH_DEFAULT + anim / 2`, which is also the `snd_death` index. -1 for a
## clip player_die never plays.
static func death_sound_index(anim: int) -> int:
	var base := anim & ~AnimConfig.ANIM_TOGGLEBIT
	if base < AnimConfig.BOTH_DEATH_DEFAULT or base > AnimConfig.BOTH_FALL or base % 2 != 0:
		return -1
	@warning_ignore("integer_division")
	return base / 2


## Along the legs' forward axis, Quake units. The client stops pushing once the body lands.
static func falloff_slide_distance(elapsed_ms: int, falloff: int) -> float:
	var delta := elapsed_ms - FALLOFF_ACCEL_START_MS
	if delta <= 0 or falloff == DeathRecord.FALLOFF_NONE:
		return 0.0
	var phase := float(delta) / float(FALLOFF_ACCEL_LENGTH_MS)
	var factor: float
	if phase < 1.0:
		factor = cos(phase * PI * 0.5 - PI) + 1.0
	else:
		factor = phase
	return factor * float(signi(falloff)) * FALLOFF_RANGE


## Quake units. `trajectory_gravity` is `[world] trajectory_gravity`, from the presenter.
static func falloff_drop(elapsed_ms: int, trajectory_gravity: float = MovementSettings.TRAJECTORY_GRAVITY) -> float:
	if elapsed_ms <= 0:
		return 0.0
	var seconds := float(elapsed_ms) * 0.001
	return FALLOFF_GRAVITY_SCALE * trajectory_gravity * seconds * seconds


static func _box_is_free(probe: Callable, position: Vector3) -> bool:
	var trace: Dictionary = probe.call(position, position, FALLOFF_SPACE_MINS, FALLOFF_SPACE_MAXS)
	return not bool(trace.get("all_solid", false)) and not bool(trace.get("start_solid", false))
