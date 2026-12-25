extends RefCounted
## The ordered mode policies (`hud_mode_policy.gd`) that serve each gametype's HUD.

const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const RoundAnnouncements = preload("res://scripts/presentation/hud/round_announcements.gd")
const FreeForAll = preload("res://scripts/presentation/match/hud_policy_free_for_all.gd")
const Team = preload("res://scripts/presentation/match/hud_policy_team.gd")
const Round = preload("res://scripts/presentation/match/hud_policy_round.gd")
const Duel = preload("res://scripts/presentation/match/hud_policy_duel.gd")
const Spectator = preload("res://scripts/presentation/match/hud_policy_spectator.gd")

static var _lists: Dictionary = {}


static func for_gametype(gametype: int) -> Array:
	if not _lists.has(gametype):
		_lists[gametype] = _build(gametype)
	return _lists[gametype]


static func _build(gametype: int) -> Array:
	var spectator: Object = Spectator.new(gametype != Gametype.GT_DUEL)
	var free_for_all: Object = FreeForAll.new()
	if gametype == Gametype.GT_DUEL:
		return [Duel.new(), free_for_all, spectator]
	if not Gametype.is_team_gametype(gametype):
		return [free_for_all, spectator]
	var team: Object = Team.new()
	if RoundAnnouncements.is_round_mode(gametype):
		return [team, Round.new(), spectator]
	return [team, free_for_all, spectator]
