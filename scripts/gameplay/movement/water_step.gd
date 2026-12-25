# SPDX-License-Identifier: GPL-2.0-or-later
# Derived from Smokin' Guns 1.1 (633725a6276cf2ab1be878d37fde0c953e79668a): g_active.c, cg_view.c,
# cg_main.c.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2010 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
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
