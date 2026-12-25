# SPDX-License-Identifier: GPL-2.0-or-later
# Placement and wording after `CG_DrawVote`: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/cgame/cg_draw.c:3083-3114.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
# This adaptation is free software under the GNU General Public License as
# published by the Free Software Foundation, version 2 or later. It is
# distributed WITHOUT ANY WARRANTY; see the GPL for details.
extends VBoxContainer
## The running vote and one passing line under it, top left over the match.

const ControlBindings = preload("res://scripts/adapters/input/control_bindings.gd")
const HitReport = preload("res://scripts/presentation/match/hit_report.gd")
const MatchVote = preload("res://scripts/domain/vote/match_vote.gd")
const VoteWords = preload("res://scripts/domain/vote/vote_words.gd")

const DESIGN_SIZE := Vector2(640.0, 480.0)
## The original draws at x 0, where this font's outline would be cut off.
const DESIGN_PLACE := Vector2(5.0, 58.0)
## Wide enough for a common vote, short of the scoreboard in the middle. A longer one wraps.
const DESIGN_WIDTH := 232.0
const MAX_NAMED_CHANGES := 3
const HUD_GAP := 6.0
const NOTE_COLOR := Color("ffe9b0")

var _vote_line: Label = _line("VoteLine")
var _answer_line: Label = _line("AnswerLine")
var _note_line: Label = _line("NoteLine")
var _top: float = 0.0


func _init() -> void:
	name = "VotePrompt"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_theme_constant_override("separation", 2)
	_note_line.modulate = NOTE_COLOR
	for line: Label in [_vote_line, _answer_line, _note_line]:
		add_child(line)


## `answer` is `ClientVote.my_answer()`; a player who can neither answer nor has is only watching.
func show_vote(state: Dictionary, can_answer: bool, answer: int, note: String) -> void:
	_set_line(_vote_line, vote_text(state))
	_set_line(_answer_line, answer_text(state, can_answer, answer))
	_set_line(_note_line, note)
	visible = _vote_line.visible or _note_line.visible


## `taken_to` is how far down the HUD's own lines reach. The prompt gives way to them, and does not
## jump back while it is read.
func place(viewport_size: Vector2, taken_to: float) -> void:
	var unit: Vector2 = viewport_size / DESIGN_SIZE
	_top = maxf(_top if visible else 0.0, maxf(DESIGN_PLACE.y * unit.y, taken_to + HUD_GAP))
	position = Vector2(DESIGN_PLACE.x * unit.x, _top)
	size = Vector2(DESIGN_WIDTH * unit.x, 0.0)


func text() -> String:
	var shown: PackedStringArray = []
	for line: Label in [_vote_line, _answer_line, _note_line]:
		if visible and line.visible:
			shown.append(line.text)
	return "\n".join(shown)


static func vote_text(state: Dictionary) -> String:
	var left_ms: int = state["remaining_ms"]
	match state["phase"]:
		MatchVote.PHASE_OPEN:
			return "VOTE (%d): %s   yes: %d  no: %d" % [
				floori(left_ms / 1000.0), package_text(state["lines"]), state["yes"], state["no"]]
		MatchVote.PHASE_PASSED:
			return "%s The match changes in %d" % [VoteWords.outcome_text(state), ceili(left_ms / 1000.0)]
	return ""


static func called_text(state: Dictionary) -> String:
	var by: String = state["by"]
	return "" if by.is_empty() or state["phase"] != MatchVote.PHASE_OPEN else "%s called a vote." % by


static func package_text(changes: PackedStringArray) -> String:
	var named: String = ", ".join(changes.slice(0, MAX_NAMED_CHANGES))
	var more: int = changes.size() - MAX_NAMED_CHANGES
	return named if more <= 0 else "%s and %d more" % [named, more]


static func answer_text(state: Dictionary, can_answer: bool, answer: int) -> String:
	if state["phase"] != MatchVote.PHASE_OPEN:
		return ""
	if can_answer:
		return "%s yes   %s no" % [_bound_name("vote_yes"), _bound_name("vote_no")]
	return "" if answer < 0 else "You voted %s" % ("yes" if answer == 1 else "no")


static func _bound_name(action: String) -> String:
	var bindings: ControlBindings = ControlBindings.shared() as ControlBindings
	for binding: String in bindings.bindings_of(action):
		if not binding.is_empty():
			return bindings.display_name(binding)
	return bindings.display_name("")


static func _line(line_name: String) -> Label:
	var label := Label.new()
	label.name = line_name
	label.visible = false
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_font_size_override("font_size", HitReport.FONT_SIZE)
	label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	label.add_theme_constant_override("outline_size", 4)
	return label


static func _set_line(label: Label, value: String) -> void:
	label.text = value
	label.visible = not value.is_empty()
