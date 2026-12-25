# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived rules: Smokin' Guns v1.1, 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/bg_public.h GATLING_RANGE, GATLING_UP/DOWN and
# ACTIVATE_RANGE; code/game/bg_pmove.c:3515-3625 (the gunner's view clamp and
# orbit); code/game/g_sg_utils.c Gatling_Think and G_CanEntityBeActivated;
# code/game/bg_misc.c gatling_mins/maxs and gatling_mins2/maxs2.
# Original source notices:
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later.
# Distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends RefCounted
## Where a gunner stands at a Gatling in the world, how far they may look, what makes them
## let go, and whether they can reach one to take it over. Geometry on values only.

const UNIT: float = 1.0 / 32.0
## The gunner is held this far behind the gun's pivot along their view yaw.
const RANGE: float = 20.0 * UNIT
## GATLING_UP and GATLING_DOWN, both 23 degrees.
const PITCH_LIMIT: float = 23.0 * PI / 180.0
## Activate reaches this far from the player to the gun.
const ACTIVATE_RANGE: float = 45.0 * UNIT
## gatling_maxs: the gun's column is 35 units tall.
const HEIGHT: float = 35.0 * UNIT
## gatling_mins2/maxs2. Port choice: Activate accepts a view ray this close to the column,
## where the source traces the view against the entity itself.
const AIM_RADIUS: float = 20.0 * UNIT
## A forwardmove or rightmove beyond 40 of 127 lets go (Gatling_Think).
const LEAVE_MOVE: float = 40.0 / 127.0
## gatling_mins/maxs: the built gun is a 6-unit column, solid to shots
## (MASK_SHOT when free, CONTENTS_CORPSE while worked; g_sg_utils.c:285,421,458).
const COLUMN_HALF_WIDTH: float = 3.0 * UNIT
## Gatling_Think traces 40 units down from a standing gun; nothing there means the
## ground under it is gone (g_sg_utils.c:312-355).
const GROUND_PROBE: float = 40.0 * UNIT
## The orbit traces the gunner 10 units down from where the swing would put them; no ground
## there turns the swing back (bg_pmove.c:3575-3595).
const ORBIT_GROUND_PROBE: float = 10.0 * UNIT
## TRIPOD_TIME and STAGE_TIME (bg_public.h:78-79): building and packing each take
## TRIPOD_TIME + 4*STAGE_TIME.
const TRIPOD_MS: int = 750
const STAGE_MS: int = 500
const BUILD_MS: int = TRIPOD_MS + 4 * STAGE_MS

## The gun head, measured on the shipped model (models/weapons2/gatling, frame 0, ready pose;
## md3 axes +x forward, +y left, +z up; source units). Only the non-vanilla mounted shot reads
## these; the source's own shot never does.
## On the yaw axis over the origin: g_tripod's tag_tripod plus g_middle's tag_gatling.
const HEAD_PIVOT_HEIGHT: float = (21.6283 + 5.9404) * UNIT
## The barrel cluster's spin axis in the head's frame from the pivot: g_gatling's tag_barrel,
## about whose +x g_barrel turns. md3 axes, source units.
const BARREL_AXIS_MD3: Vector3 = Vector3(-3.6177, 0.2214, 4.5030)
## The muzzle plane: the front faces of g_barrel's six tubes, this far along the spin axis from
## tag_barrel (22.4844 units: 0.5896 m ahead of the yaw axis; tag_flash stands at 0.5875 m).
const MUZZLE_AHEAD: float = 22.4844
## A barrel's centre from the spin axis: the mean of the six front cap centres (2.000 to 2.172).
const BARREL_RADIUS: float = 2.0622
## The bottom barrel's muzzle opening, six o'clock straight below the spin axis, in the head's
## frame from the pivot (md3 axes, source units).
const BOTTOM_MUZZLE_MD3: Vector3 = BARREL_AXIS_MD3 + Vector3(MUZZLE_AHEAD, 0.0, -BARREL_RADIUS)


static func forward(yaw: float) -> Vector3:
	return Vector3(-sin(yaw), 0.0, -cos(yaw))


## Where the gunner stands for a view yaw: RANGE behind the pivot, at their own height.
static func gunner_position(pivot: Vector3, yaw: float, height: float) -> Vector3:
	var at: Vector3 = pivot - forward(yaw) * RANGE
	return Vector3(at.x, height, at.z)


static func clamp_pitch(pitch: float) -> float:
	return clampf(pitch, -PITCH_LIMIT, PITCH_LIMIT)


## The view plus the boxed-aim (F7) lead, pitch-limited as a sum, so the view, the drawn gun
## and the shot stay inside GATLING_UP/DOWN. The source fires along the clamped view
## (g_weapon.c:1987,2050); the lead is the port's, zero in vanilla.
static func shot_aim(view: Vector2, lead: Vector2 = Vector2.ZERO) -> Vector2:
	return Vector2(view.x + lead.x, clamp_pitch(view.y + lead.y))


## The untilted head at `aim` (yaw, pitch): -Z along the barrels, +X right, +Y up. The same
## basis a shot along `aim` takes.
static func head_basis(aim: Vector2) -> Basis:
	return Basis(Vector3.UP, aim.x) * Basis(Vector3.RIGHT, aim.y)


## Where the head pitches about.
static func head_pivot(origin: Vector3) -> Vector3:
	return origin + Vector3.UP * HEAD_PIVOT_HEIGHT


## The bottom barrel's muzzle: the non-vanilla mounted shot's origin. From numbers only, so a
## host, a client and a bot agree whatever model is drawn.
static func muzzle_origin(origin: Vector3, aim: Vector2) -> Vector3:
	var local := Vector3(-BOTTOM_MUZZLE_MD3.y, BOTTOM_MUZZLE_MD3.z, -BOTTOM_MUZZLE_MD3.x) * UNIT
	return head_pivot(origin) + head_basis(aim) * local


## Any upmove lets go: Gatling_Think tests `client->pers.cmd.upmove`, so crouching does as
## well as jumping, whatever the source's comment beside it says.
static func leaves(move: Vector2, jump_held: bool, crouch_held: bool = false) -> bool:
	return jump_held or crouch_held or absf(move.x) > LEAVE_MOVE or absf(move.y) > LEAVE_MOVE


## The yaw a blocked swing settles at: the source turns the view back by the part
## of the swing its trace did not travel, `(1 - fraction) * delta`
## (bg_pmove.c:3597-3612). A fraction of zero is a full turn back.
static func goback_yaw(wanted: float, previous: float, fraction: float) -> float:
	var delta: float = angle_difference(previous, wanted)
	return wanted - (1.0 - clampf(fraction, 0.0, 1.0)) * delta


static func reaches(feet: Vector3, eye: Vector3, look: Vector3, gun: Vector3) -> bool:
	return reach_distance(feet, eye, look, gun) < INF


## INF when out of reach or not looked at. G_CanEntityBeActivated (g_sg_utils.c:602) takes
## only the first entity the eye trace meets, so a host activates the nearer of this and a
## door the same ray hits.
static func reach_distance(feet: Vector3, eye: Vector3, look: Vector3, gun: Vector3) -> float:
	if feet.distance_to(gun) > ACTIVATE_RANGE + HEIGHT:
		return INF
	if Vector2(feet.x - gun.x, feet.z - gun.z).length() > ACTIVATE_RANGE:
		return INF
	return _ray_to_column(eye, look.normalized(), gun)


## The miss allowed at a point is AIM_RADIUS or the distance to it, whichever is less, so a
## player closer than AIM_RADIUS must still look within 45 degrees of the column. Port
## choice: the source traces the view against the gun's own 6-unit box.
static func _ray_to_column(eye: Vector3, look: Vector3, gun: Vector3) -> float:
	var best: float = INF
	for step: int in 9:
		var point: Vector3 = gun + Vector3.UP * HEIGHT * float(step) / 8.0
		var along: float = (point - eye).dot(look)
		if along <= 0.0:
			continue
		if (eye + look * along).distance_to(point) <= minf(AIM_RADIUS, along):
			best = minf(best, along)
	return best
