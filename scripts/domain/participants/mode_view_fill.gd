# SPDX-License-Identifier: GPL-2.0-or-later
## The Duel and round half of a `MatchReplica`, from the local mode runtime's view or a client's
## decoded `MSG_ROUND_STATE` and `MSG_DUEL_STATE`, wire sentinels already back to -1. A slot on no
## side, in no part, without stars, medal or print is left absent.
extends RefCounted

const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")


## `view` is `round_state_view`'s record. The round's clock, roles and announcements are written
## only when it carries `waiting`, which a session leaves out while it has no round rules.
static func fill_round(view: Dictionary, roster_size: int, into: MatchReplica) -> void:
	var teams: PackedByteArray = view.teams
	for index: int in mini(teams.size(), roster_size):
		var side: int = int(teams[index])
		if side != TeamState.TEAM_FREE:
			into.teams[index] = side
	into.red_score = int(view.red_score)
	into.blue_score = int(view.blue_score)
	if not view.has("waiting"):
		return
	into.round_index = int(view.round_index)
	into.round_start_ms = int(view.round_start_ms)
	into.round_end_ms = int(view.round_end_ms)
	into.robber_side = int(view.robber_side)
	into.bag_slot = int(view.bag_slot)
	into.round_waiting = bool(view.waiting)
	into.verdict_event = int(view.verdict_event)
	into.verdict_side = int(view.verdict_side)
	into.verdict_timeout = bool(view.verdict_timeout)
	into.verdict_ms = int(view.verdict_ms)
	# The Bank Robbery wave variant, a port invention: absent under the standard rules.
	if view.has("br_respawns"):
		into.br_respawns = str(view.br_respawns)
		into.tickets_red = int(view.tickets_red)
		into.tickets_blue = int(view.tickets_blue)
		into.next_wave_ms = int(view.next_wave_ms)


## `view` is `duel_state_view`'s record: `epoch` and one `slots` entry per roster slot,
## `{placed, part, order, wins, medal, print}`, `order` -1 outside the part and `print` {} for none.
## `part_names[part - 1]` names a part's arena. The round clock is the caller's.
static func fill_duel(view: Dictionary, part_names: PackedStringArray, round_elapsed_ms: int, roster_size: int,
		into: MatchReplica) -> void:
	into.duel_round_elapsed_ms = round_elapsed_ms
	into.round_index = int(view.epoch)
	var slots: Array = view.slots
	for index: int in mini(slots.size(), roster_size):
		var slot: Dictionary = slots[index]
		var stars: int = int(slot.wins)
		if stars > 0:
			into.duel_stars[index] = stars
		if slot.medal:
			into.duel_medalled[index] = true
		var printed: Dictionary = slot.print
		if not printed.is_empty():
			into.duel_print_kind[index] = int(printed.kind)
			into.duel_print_winner[index] = int(printed.winner)
			into.duel_print_ms[index] = int(printed.ms)
		if not slot.placed:
			continue
		var part: int = int(slot.part)
		into.duel_part[index] = part
		if part <= part_names.size():
			into.duel_arena_name[index] = part_names[part - 1]
		var order: int = int(slot.order)
		if order >= 0:
			into.duel_part_order[index] = order
