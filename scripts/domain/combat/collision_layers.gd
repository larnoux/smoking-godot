# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived constants: Smokin' Guns v1.1, 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/game/bg_public.h:1339-1347 (MASK_PLAYERSOLID, MASK_SHOT),
# code/qcommon/surfaceflags.h:63 (CONTENTS_CORPSE).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or (at your option) later; WITHOUT ANY WARRANTY.
extends RefCounted
## The port's physics layers: world and brush entities 1, living bodies and dynamite boxes 2,
## a Gatling's column 4, queued corpses 8.

const WORLD_LAYER: int = 1
const WORLD_MASK: int = 1
const SIGHT_MASK: int = 7
## MASK_SHOT: every layer, corpses included.
const SHOT_MASK: int = 15
## CONTENTS_CORPSE: in the shot mask, in no movement or floor mask.
const CORPSE_LAYER: int = 8
