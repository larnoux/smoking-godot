# SPDX-License-Identifier: GPL-2.0-or-later
# Derived from Smokin' Guns 1.1 (633725a6276cf2ab1be878d37fde0c953e79668a): bg_public.h,
# bg_pmove.c, g_active.c.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
extends RefCounted
## The box a shot line meets before the hit model runs: the movement box with only its top raised,
## for the length of a trace, so movement must never see it. A dead player stops no trace before
## they respawn (g_combat.c:869); after that the queued body is solid, to shots only.

## MAXS_Z_BBOX_UPDATE, source units, above the top of the movement box.
const HEAD_ROOM_UNITS: float = 10.0

## The queued body's box. player_die sets `r.maxs[2] = -8` (g_combat.c:884) and the head
## room makes the top 2; CopyToBodyQue copies it (g_client.c:843-844) as CONTENTS_CORPSE
## (g_client.c:849), in MASK_SHOT (bg_public.h:1346) and no movement mask, with no damage
## (g_client.c:862, 873). From the feet, MINS_Z = 24 u below the origin: top 26 u up.
const CORPSE_TOP_UNITS: float = 26.0
## The width is the player's own; PM_CheckDuck never touches mins[0..1]/maxs[0..1].
const CORPSE_WIDTH_UNITS: float = 28.0
