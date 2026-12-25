# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## G_KillBox ghosts an overlapping arrival instead of killing. Recheck every 500 ms
## for up to 15 s (g_utils.c:563-575, g_active.c:1712-1744).

## `TELEFRAG_CASE_TIME` (`g_active.c:1710`), from the spawn that ghosted the body.
const CASE_TIME_MS: int = 15000

## `TELEFRAG_CASE_CHECK_DELAY` (`g_active.c:1711`).
const CHECK_DELAY_MS: int = 500

## `ent->r.contents = 0` (`g_client.c:2313`, `g_active.c:1714`): nothing sees a ghost.
const GHOST_LAYER: int = 0

## The port's deviation: a ghost also queries no body, only world and liquid, as the
## original's `MASK_PLAYERSOLID` pmove still hits the world.
const GHOST_MASK: int = 5  # world (1) | liquid (4); body (2) removed.


## One per actor.
static func clear_state() -> Dictionary:
	return {"ghosted": false, "elapsed_ms": 0, "residual_ms": 0, "checks": 0, "renewals": 0}


## `G_KillBox` at spawn (`g_client.c:2305`). `occupied` is `spawn_selection.would_telefrag`
## evaluated by the session. Always a fresh state, as `dontTelefrag` is reset first
## (`g_utils.c:551`); the grace period runs from here.
static func on_spawn(occupied: bool) -> Dictionary:
	var state := clear_state()
	state["ghosted"] = occupied
	return state


## `still_occupied` (`func() -> bool`) is asked once per drained 500 ms check, as the
## original's `while` does. `{"state", "solid", "released", "expired"}`: past the cap the
## body stays ghosted while occupied, as in the original; forcing it solid would shove it.
static func tick(state: Dictionary, delta_ms: int, still_occupied: Callable) -> Dictionary:
	if not bool(state.get("ghosted", false)):
		return {"state": state, "solid": true, "released": false, "expired": false}
	var step := maxi(0, delta_ms)
	state["elapsed_ms"] = int(state.get("elapsed_ms", 0)) + step
	var residual := int(state.get("residual_ms", 0)) + step
	var released := false
	while residual >= CHECK_DELAY_MS and bool(state["ghosted"]):
		residual -= CHECK_DELAY_MS
		state["checks"] = int(state.get("checks", 0)) + 1
		if not bool(still_occupied.call()):
			state["ghosted"] = false
			released = true
		else:
			state["renewals"] = int(state.get("renewals", 0)) + 1
	state["residual_ms"] = residual
	return {"state": state, "solid": not bool(state["ghosted"]),
		"released": released, "expired": bool(state["ghosted"]) and expired(state)}


static func expired(state: Dictionary) -> bool:
	return int(state.get("elapsed_ms", 0)) >= CASE_TIME_MS


## The original blanks the weapon while ghosted (`g_active.c:1736-1741`).
static func weapons_allowed(state: Dictionary) -> bool:
	return not bool(state.get("ghosted", false))
