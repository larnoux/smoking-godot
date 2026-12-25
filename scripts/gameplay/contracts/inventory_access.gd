# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Lends the economy one facts dictionary per method, reused on the next call.
## Read it immediately without writing, including the shared empty result for unknown IDs.


## `{}` outside the roster; else exactly `id`, `slot` (roster index), `alive`, `vacant`,
## `dormant` (a sleeping bot slot), `spectating`, `team_spectator` (a round mode's corpse).
func actor_facts(_id: String) -> Dictionary:
	return {}


## The seat's loadout or null. The economy's only write boundary, handed to no other consumer.
func loadout_for(_id: String) -> RefCounted:
	return null


## Never empty: `phase`, `paused`, `gametype`, `default_id`, `participant_ids` (the roster in
## slot order, borrowed: never change or keep it) and `score` (`_id`'s, 0 for none).
func mode_facts(_id: String) -> Dictionary:
	return {}


## Duel's `PERS_SCORE` (kills less suicides and world deaths); 0 in other modes and outside
## the roster. A read only.
func kill_tally_of(_id: String) -> int:
	return 0


## At once, in the caller's order.
func publish(_event: Dictionary) -> void:
	pass
