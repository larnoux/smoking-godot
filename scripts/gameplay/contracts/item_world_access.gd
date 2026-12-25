# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Lends the item service facts and trace hits until that method's next call.
## Read immediately without writing. Misses and unknown IDs share an empty result.


## The roster in slot order, borrowed: never change or keep it. A contested item goes by it.
func actor_ids() -> Array[String]:
	return []


## `{}` outside the roster; else exactly `id`, `alive`, `vacant`, `has_body`, `origin` (feet,
## metres; where a dead player fell; zero without a body) and `yaw` (radians about up).
func actor_facts(_id: String) -> Dictionary:
	return {}


## Never empty: `has_session_team`, `session_team`, `has_robber_side`, `robber_side` (as at
## round start; 0 when none) and `switch_block` (why the gun cannot be put away, or "").
## Asked at a drop and a Bank Robbery touch, never per seat per tick.
func pickup_context(_id: String) -> Dictionary:
	return {}


## One ray, never a shape cast. `_request` sets `from`, `to`, `mask`, `hit_from_inside`,
## `exclude_actor` and `shot` (MASK_SHOT: clip brushes are no wall, `g_items.c:796`). A miss
## is `{}`; a hit is `position` and `normal`, a zero normal when it starts inside.
func trace(_request: Dictionary) -> Dictionary:
	return {}


## At once, in the caller's order.
func publish(_event: Dictionary) -> void:
	pass
