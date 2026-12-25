extends "res://scripts/presentation/match/hud_mode_policy.gd"
## Duel: the owner's stars, the centre print their wave or its result is showing them, and the intro
## crosshair fade. The words and the print schedule are `match_hud_text.gd`'s.

const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const DuelIntro = preload("res://scripts/domain/modes/duel_intro.gd")
const MatchHudText = preload("res://scripts/presentation/match/match_hud_text.gd")


func add_status(status: Dictionary, read: HudReadModel) -> void:
	var match_now: MatchReplica = read.match_now
	if match_now == null:
		return
	var slot: int = read.owner_replica.slot
	status["duel_stars"] = int(match_now.duel_stars.get(slot, 0))
	var elapsed: int = match_now.duel_round_elapsed_ms
	if elapsed >= 0:
		elapsed += read.running_ms
	var print_now: Dictionary = MatchHudText.duel_center_print(elapsed, str(match_now.duel_arena_name.get(slot, "")), MatchHudText.duel_vs_text(_vs_names(slot, read)))
	# A later `cp` replaces the print on screen (`CG_CenterPrint`): the newest of the two wins.
	var result_print: Dictionary = _result_print(slot, read)
	if not result_print.is_empty() and (str(print_now.text).is_empty() or int(result_print.age_ms) <= int(print_now.age_ms)):
		print_now = result_print
		status["center_print_key"] = result_print.key
	status["center_print"] = print_now.text
	status["center_print_age_ms"] = print_now.age_ms
	# `cg_draw.c:2749-2757`: outside the window the HUD draws its ordinary reticle.
	if elapsed >= 0 and DuelIntro.crosshair_in_fade_window(elapsed):
		status["crosshair_alpha"] = DuelIntro.crosshair_blend(elapsed)


## A wave's print names the instant it was sent: the round-elapsed time less its age.
func center_print_key(text: String, age_ms: int, read: HudReadModel) -> String:
	return "duel|%d|%s" % [read.match_now.duel_round_elapsed_ms + read.running_ms - age_ms, text]


## The result `cp` this slot was last sent, `{text, age_ms, key}`, or empty.
func _result_print(slot: int, read: HudReadModel) -> Dictionary:
	var match_now: MatchReplica = read.match_now
	var kind: int = int(match_now.duel_print_kind.get(slot, MatchReplica.DUEL_PRINT_NONE))
	if kind == MatchReplica.DUEL_PRINT_NONE:
		return {}
	var said_at: int = int(match_now.duel_print_ms.get(slot, -1))
	if said_at < 0:
		return {}
	var winner: int = int(match_now.duel_print_winner.get(slot, -1))
	var text: String = MatchHudText.duel_result_text(kind, str(read.actor_name.call(read.roster[winner])) if winner >= 0 and winner < read.roster.size() else "")
	if text.is_empty():
		return {}
	return {"text": text, "age_ms": read.now_ms() - said_at, "key": "duel_result|%d|%s" % [said_at, text]}


## The owner's part in `du_mapparts[].players` order (`duel_part_order`), not slot order.
func _vs_names(slot: int, read: HudReadModel) -> PackedStringArray:
	var match_now: MatchReplica = read.match_now
	var part: int = int(match_now.duel_part.get(slot, 0))
	if part <= 0:
		return PackedStringArray()
	var ordered: Array[int] = []
	for other: Variant in match_now.duel_part:
		if int(match_now.duel_part[other]) == part:
			ordered.append(int(other))
	var order: Dictionary = match_now.duel_part_order
	ordered.sort_custom(func(a: int, b: int) -> bool:
		return int(order.get(a, a)) < int(order.get(b, b)))
	var names := PackedStringArray()
	for index: int in ordered:
		names.append(str(read.actor_name.call(read.roster[index])) if index >= 0 and index < read.roster.size() else "")
	return names
