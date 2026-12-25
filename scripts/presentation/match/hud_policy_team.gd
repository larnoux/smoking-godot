extends "res://scripts/presentation/match/hud_mode_policy.gd"
## Show the viewer's team first even after death, defaulting to blue when unassigned
## (CG_FIELD_SCORE1/2, cg_newdraw.c:2016-2041, g_main.c:1349-1351). Followers inherit
## the watched player's order (g_active.c:1911-1925).

const TeamState = preload("res://scripts/domain/modes/team_state.gd")


func add_status(status: Dictionary, read: HudReadModel) -> void:
	if read.match_now == null:
		return
	var red_first: bool = _team_is_red(read)
	status["score1"] = int(read.match_now.red_score) if red_first else int(read.match_now.blue_score)
	status["score2"] = int(read.match_now.blue_score) if red_first else int(read.match_now.red_score)
	if read.crosshair_friend.is_valid() and bool(read.crosshair_friend.call()):
		status["crosshair_friend"] = true


func _team_is_red(read: HudReadModel) -> bool:
	var slot: int = read.owner_replica.slot if read.owner_replica != null else -1
	if read.following and not read.followed_id.is_empty():
		var followed: int = read.roster.find(read.followed_id)
		if followed >= 0:
			slot = followed
	if slot < 0:
		return false
	return TeamState.is_on_side(int(read.match_now.teams.get(slot, TeamState.TEAM_FREE)), TeamState.TEAM_RED)
