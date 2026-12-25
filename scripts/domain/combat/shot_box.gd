# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived constant: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, game/bg_public.h MAXS_Z_BBOX_UPDATE
# (145), game/bg_pmove.c UpdateBoundingBox (3763-3776, called at the end of
# Pmove, 4090) and PM_CheckDuck (1647-1697), game/g_active.c ClientThink_real
# (1683-1684).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## The box a shot line meets before the hit model runs, which is not the movement box.
## After each move UpdateBoundingBox raises only `maxs[2]`, by MAXS_Z_BBOX_UPDATE "to include the
## head model", and ClientThink_real links that box for every trace until the next move,
## unlagged history included (g_unlagged.c:76): 62 u standing, 46 u crouched, against the
## 52 u and 36 u movement box. The port raises its box only for the length of a trace.
## A dead player's box is empty (`r.contents = 0`, g_combat.c:869, SMOKINGUNS branch), so
## no trace meets the player before respawn; only the body the queue keeps is solid, to shots only.

## MAXS_Z_BBOX_UPDATE, source units, above the top of the movement box.
const HEAD_ROOM_UNITS: float = 10.0

## The queued body's box. player_die sets `r.maxs[2] = -8` (g_combat.c:884) and the head
## room makes the top 2; CopyToBodyQue copies it (g_client.c:843-844) as CONTENTS_CORPSE
## (g_client.c:849), in MASK_SHOT (bg_public.h:1346) and no movement mask, with no damage
## (g_client.c:862, 873). From the feet, MINS_Z = 24 u below the origin: top 26 u up.
const CORPSE_TOP_UNITS: float = 26.0
## The width is the player's own; PM_CheckDuck never touches mins[0..1]/maxs[0..1].
const CORPSE_WIDTH_UNITS: float = 28.0
