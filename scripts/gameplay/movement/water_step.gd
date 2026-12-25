# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed cue routing: Smokin' Guns 1.1 GPL-2.0-or-later commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_active.c P_WorldEffects
# (the lethal drowning voice against a gurgle), code/cgame/cg_view.c CG_CalcFovs
# (the underwater wobble) and cg_main.c (the local EV_UNDERWATER loop).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
## One actor's water step, the authority's half: only the owner of health can mark a
## drowning tick lethal. `lethal_for(event, key)` takes the key rather than a `bind()`,
## which would allocate for every actor, every tick.
extends RefCounted


func collect(actor: CharacterBody3D, key: String, lethal_for: Callable) -> Array:
	var events: Array = actor.call("consume_water_events")
	for event: Dictionary in events:
		if str(event.get("kind", "")) == "drown":
			event["lethal"] = bool(lethal_for.call(event, key))
	return events
