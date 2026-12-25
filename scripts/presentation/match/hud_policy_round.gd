extends "res://scripts/presentation/match/hud_mode_policy.gd"
## Round Teamplay and Bank Robbery: the round's centre print and "Waiting for players", the Tab
## table's role, tickets and round clock, and the death panel of a player nothing returns inside a
## round. The Bank Robbery wave variant is a port invention; its arms are in `death_panel`.

const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const RoundAnnouncements = preload("res://scripts/presentation/hud/round_announcements.gd")
const RoundState = preload("res://scripts/domain/modes/round_state.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const WaveRespawns = preload("res://scripts/domain/modes/wave_respawns.gd")
const MatchHudText = preload("res://scripts/presentation/match/match_hud_text.gd")


func add_status(status: Dictionary, read: HudReadModel) -> void:
	if read.match_now == null:
		return
	var print_now: Dictionary = RoundAnnouncements.center_print(read.match_now, read.viewer_team(), read.now_ms())
	status["center_print"] = print_now.text
	status["center_print_age_ms"] = print_now.age_ms
	status["center_print_key"] = print_now.key
	var waiting: String = RoundAnnouncements.waiting_text(read.match_now)
	if not waiting.is_empty():
		status["waiting_text"] = waiting
	if not read.escape_angle.is_valid():
		return
	var angle: Variant = read.escape_angle.call()
	if angle != null:
		status["escape_angle"] = angle


func scoreboard_lines(read: HudReadModel) -> Dictionary:
	if read.match_now == null or read.owner_replica == null:
		return {}
	return {
		"role": RoundAnnouncements.role_line(read.match_now, read.viewer_team()),
		"tickets": RoundAnnouncements.tickets_line(read.match_now, read.viewer_team()),
		"clock": RoundAnnouncements.round_clock_text(read.match_now, read.now_ms()),
	}


## From death + 3000 ms a press moves the dead player to their side's spectators, and past 4000 ms more they
## go by themselves (`g_active.c:1779-1817`, `g_combat.c:944`), so the panel offers that press.
## Under waves: a running clock waits for the wave; no clock and their side's pool at 0 is the
## standard wording and why; no clock with tickets left is the wave's instant or the verdict's gap.
func death_panel(read: HudReadModel) -> Dictionary:
	var match_now: MatchReplica = read.match_now
	if match_now == null or str(match_now.br_respawns) != WaveRespawns.RESPAWNS_WAVES:
		return _standard_death_panel(read)
	var wave_wait_ms: int = read.respawn_wait_ms()
	if wave_wait_ms > 0:
		return {
			"text": MatchHudText.TEXT_WAVE_WAITING + "\n" + RoundAnnouncements.wave_text(match_now, read.now_ms()),
			"button_text": "Next wave in %d…" % ceili(float(wave_wait_ms) / 1000.0),
			"button_disabled": true,
		}
	if _own_side_tickets(read) == 0:
		var held_out: Dictionary = _standard_death_panel(read)
		held_out.text = str(held_out.text) + "\n" + MatchHudText.TEXT_NO_TICKETS_LEFT
		return held_out
	var wave: String = RoundAnnouncements.wave_text(match_now, read.now_ms())
	return {
		"text": MatchHudText.TEXT_WAVE_WAITING + ("\n" + wave if not wave.is_empty() else ""),
		"button_text": "Next wave…",
		"button_disabled": true,
	}


func _standard_death_panel(read: HudReadModel) -> Dictionary:
	var wait_ms: int = _exit_wait_ms(read)
	return {
		"text": MatchHudText.round_out_text(),
		"button_text": "Spectate (%s)" % read.bound_name.call("jump") if wait_ms <= 0 else "Spectate in %d…" % ceili(float(wait_ms) / 1000.0),
		"button_disabled": wait_ms > 0,
	}


## The tickets left to the owner's side (a dead player watching their side counts as it), or -1 for no
## limit or no side.
func _own_side_tickets(read: HudReadModel) -> int:
	var side: int = RoundAnnouncements.playing_side_of(read.viewer_team())
	if side == TeamState.TEAM_RED:
		return int(read.match_now.tickets_red)
	if side == TeamState.TEAM_BLUE:
		return int(read.match_now.tickets_blue)
	return -1


## Until death + `DEATH_RESPAWN_DELAY_MS` + 1 on the match clock; zero with no death filed.
func _exit_wait_ms(read: HudReadModel) -> int:
	if read.match_now == null or read.owner_replica == null or read.owner_replica.death_anim < 0:
		return 0
	return maxi(0, read.owner_replica.death_time_ms + RoundState.DEATH_RESPAWN_DELAY_MS + 1 - read.now_ms())
