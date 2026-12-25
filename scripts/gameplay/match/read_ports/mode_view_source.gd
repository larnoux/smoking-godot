# SPDX-License-Identifier: GPL-2.0-or-later
## The Duel and round views, one build for the mode runtime's `round_state_view`, a dedicated
## server's encoder and the local read port.
extends RefCounted

const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const DuelSchedule = preload("res://scripts/domain/modes/duel_schedule.gd")
const WaveRespawns = preload("res://scripts/domain/modes/wave_respawns.gd")


## The round view for any holder of the objects; `verdict` answers [event, side, timeout, ms].
static func round_view_of(team_table: TeamState, rules: RefCounted, count: int, state: RefCounted, waiting: Callable,
		robber_side: Callable, bag_slot: Callable, verdict: Callable) -> Dictionary:
	if team_table == null:
		return {}
	var teams := PackedByteArray()
	teams.resize(count)
	for index: int in mini(team_table.size(), count):
		teams[index] = team_table.team_of(index)
	var view: Dictionary = {
		"teams": teams,
		"red_score": team_table.red_score(),
		"blue_score": team_table.blue_score(),
		"round_index": 0,
		"round_start_ms": 0,
		"round_end_ms": 0,
		"robber_side": 0,
		"bag_slot": -1,
	}
	if rules != null:
		view["round_index"] = int(rules.round_index())
		view["round_start_ms"] = maxi(0, int(rules.round_start_ms()))
		view["round_end_ms"] = maxi(0, int(rules.round_end_ms()))
		if rules.has_method(&"robber_side"):
			view["robber_side"] = robber_side.call()
			view["bag_slot"] = bag_slot.call()
		view["waiting"] = waiting.call()
		var said: Array = verdict.call()
		view["verdict_event"] = said[0]
		view["verdict_side"] = said[1]
		view["verdict_timeout"] = said[2]
		view["verdict_ms"] = said[3]
		# The Bank Robbery wave variant only, a port invention: the standard modes' keys are unchanged.
		if rules.has_method(&"tickets_of"):
			view["br_respawns"] = WaveRespawns.RESPAWNS_WAVES
			view["tickets_red"] = int(rules.tickets_of(TeamState.TEAM_RED))
			view["tickets_blue"] = int(rules.tickets_of(TeamState.TEAM_BLUE))
			view["next_wave_ms"] = int(rules.next_wave_ms(state.elapsed_ms))
	return view


## `wave_start_ms` is -1 between waves; `order` is -1 outside the part; {} without a schedule.
static func duel_view_of(schedule: RefCounted, print_of: Callable, count: int, state: RefCounted, epoch: int) -> Dictionary:
	if schedule == null:
		return {}
	var elapsed: int = state.elapsed_ms
	var slots: Array[Dictionary] = []
	for index: int in count:
		var part: int = int(schedule.part_of(index))
		var placed: bool = part != DuelSchedule.NO_PART
		var order: int = Array(schedule.part_players(part)).find(index) if placed else -1
		slots.append({
			"placed": placed, "part": part, "order": order, "wins": int(schedule.wins(index)),
			"medal": schedule.has_medal(index), "print": print_of.call(index),
		})
	var wave_start: int = (elapsed - int(schedule.round_elapsed_ms(elapsed))) if schedule.is_wave_running() else -1
	return {"wave_start_ms": wave_start, "epoch": epoch, "slots": slots}


static func part_names_of(parts: RefCounted) -> PackedStringArray:
	var names := PackedStringArray()
	if parts == null:
		return names
	for part: int in range(1, int(parts.part_count()) + 1):
		names.append(str(parts.part_name(part)))
	return names
