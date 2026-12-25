extends RefCounted
## What the match HUD's score table and results screen show of the cached match and the roster:
## the rows with the owner's and the winner's marked, the results title and the next-match line.

const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const MatchHudText = preload("res://scripts/presentation/match/match_hud_text.gd")
const MenuTable = preload("res://scripts/presentation/ui/menu_table.gd")


## `lead_slot` -1 marks no winner's row.
static func roster_score_rows(match_now: MatchReplica, roster: Array[String], owner_id: String, lead_slot: int, actor_name: Callable) -> MenuTable.ScoreRows:
	var rows: MenuTable.ScoreRows = MenuTable.ScoreRows.new()
	rows.header = MatchHudText.SCORE_COLUMNS
	rows.text = MatchHudText.roster_scores(match_now, roster, actor_name)
	for entry: Dictionary in MatchHudText.roster_score_rows(match_now, roster, actor_name):
		var slot: int = int(entry["slot"])
		if roster[slot] == owner_id:
			rows.own = rows.cells.size()
		if slot == lead_slot:
			rows.lead = rows.cells.size()
		rows.cells.append(PackedStringArray([str(entry["name"]), str(int(entry["score"])), str(int(entry["deaths"]))]))
	return rows


## `{"title", "lead_slot"}`. A team mode has no winning slot (`winner_slot` is -1): the side is read
## from the two tallies, which are on the wire and right for both ways a team match ends. Equal
## tallies is a tie.
static func results_title(match_now: MatchReplica, owner_replica: ParticipantReplica, roster: Array[String], owner_id: String, actor_name: Callable) -> Dictionary:
	var title_text: String = ""
	var lead_slot: int = -1
	if Gametype.is_team_gametype(int(match_now.gametype)):
		title_text = MatchHudText.team_result_title(match_now, owner_replica)
	else:
		var winner: String = ""
		if match_now.winner_slot >= 0 and match_now.winner_slot < roster.size():
			winner = roster[match_now.winner_slot]
			lead_slot = match_now.winner_slot
		var won: bool = not winner.is_empty() and winner == owner_id
		title_text = MatchHudText.free_for_all_result_title(won, winner, actor_name)
	return {"title": title_text, "lead_slot": lead_slot}


const HELD_BY_THE_HOST: String = "Waiting for the host to start the next match"


## `admin_state` is `{}` where no admin answers. `bound_name` is asked for the admin key only when
## the automatic rematch is held.
static func next_match_text(admin_state: Dictionary, bound_name: Callable) -> String:
	for option: Variant in (admin_state.get("options", []) as Array):
		if str((option as Dictionary).get("id", "")) == "auto_rematch" and not bool((option as Dictionary).get("value", true)):
			return "Waiting for a server admin to start the next match (%s)" % bound_name.call("admin_panel")
	return "Next match starting…"
