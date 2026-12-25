extends "res://scripts/presentation/match/hud_mode_policy.gd"
## What a player who is watching is told (`CG_DrawSpectator`, `CG_DrawFollow`), in every mode. The
## lines are skipped while the table is up (`cg_draw.c:3047`). Duel's second line is about map
## parts, not the previous player (`cg_draw.c:3060-3064`), and no host binds it, so it is left out.

var _previous_line: bool = true


func _init(previous_line: bool = true) -> void:
	_previous_line = previous_line


func add_status(status: Dictionary, read: HudReadModel) -> void:
	if not read.spectating:
		# A Duel winner holding `SF_DU_WON` is told what their press does (`cg_draw.c:3066-3074`).
		if read.medalled and not read.scoreboard_up:
			status["duel_watch_prompt"] = true
		return
	status["spectating"] = true
	status["spectator_prompt"] = not read.scoreboard_up
	status["spectator_previous"] = read.match_now != null and _previous_line
	status["spectator_following"] = read.following
	if read.following and not read.followed_id.is_empty():
		status["spectator_follow_name"] = read.name_of.call(read.followed_id)
