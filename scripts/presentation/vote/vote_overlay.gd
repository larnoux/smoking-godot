# SPDX-License-Identifier: GPL-2.0-or-later
extends CanvasLayer
## Everything a player sees and presses of match voting: the prompt, the "Call a vote" panel, their
## keys and the Esc menu's rows. A client adds this one node.

signal panel_toggled(open: bool)

const ClientVote = preload("res://scripts/gameplay/vote/client_vote.gd")
const MatchVote = preload("res://scripts/domain/vote/match_vote.gd")
const VotePanel = preload("res://scripts/presentation/vote/vote_panel.gd")
const VotePrompt = preload("res://scripts/presentation/vote/vote_prompt.gd")
const VoteWords = preload("res://scripts/domain/vote/vote_words.gd")

## Over the HUD, under the Esc menu.
const LAYER := 2
const NOTE_SECONDS := 3.0
const POLL_SECONDS := 0.25
## The match HUD's own lines on the left, which grow downwards.
const HUD_LINES: Array[String] = ["NetStats", "AssetWarning", "HitReport"]
const SHORT_REASONS: Dictionary = {"voting_off": "voting is off", "vote_running": "a vote is running"}

var _votes: ClientVote = null
var _is_busy: Callable
var _hud: Callable
var _prompt := VotePrompt.new()
var _panel: VotePanel = null
var _phase: String = MatchVote.PHASE_IDLE
var _note: String = ""
var _note_left: float = 0.0
var _poll_left: float = 0.0


func _init() -> void:
	name = "VoteOverlay"
	layer = LAYER
	add_child(_prompt)


## `is_busy` answers whether another panel has the screen; `hud` answers the match HUD, or null.
func setup(votes: ClientVote, is_busy: Callable = Callable(), hud: Callable = Callable()) -> void:
	_votes = votes
	_is_busy = is_busy
	_hud = hud
	_votes.changed.connect(_on_changed)
	_votes.refused.connect(_on_refused)
	_on_changed()


func is_open() -> bool:
	return _panel != null and _panel.is_open()


func prompt_text() -> String:
	return _prompt.text()


## Says why instead, when no vote can be called.
func open_panel() -> void:
	if not _votes.can_call():
		_say(VoteWords.refusal_text(_votes.call_refusal(), 0))
		return
	if _panel == null:
		_panel = VotePanel.new()
		add_child(_panel)
		_panel.setup(_votes)
		_panel.closed.connect(func() -> void: panel_toggled.emit(false))
	_panel.open()
	panel_toggled.emit(true)


func close_panel() -> void:
	if is_open():
		_panel.close()


func menu_rows() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	# The menu draws its rows once, and the next vote can open under them.
	var vote: int = _votes.state()["vote"]
	if not _votes.is_host():
		var reason: String = _votes.call_refusal()
		var text: String = "Call a vote" if reason.is_empty() else "Call a vote (%s)" % SHORT_REASONS.get(reason, "not now")
		rows.append(_row("CallVoteButton", text, open_panel, reason.is_empty()))
	if _votes.can_answer():
		rows.append(_row("VoteYesButton", "Vote yes", _votes.answer.bind(true, vote)))
		rows.append(_row("VoteNoButton", "Vote no", _votes.answer.bind(false, vote)))
	if _votes.is_host():
		if _votes.is_running():
			rows.append(_row("CancelVoteButton", "Cancel vote", _votes.cancel.bind(vote)))
		var on: bool = _votes.is_enabled()
		rows.append(_row("VotingSwitchButton", "Turn voting %s" % ("off" if on else "on"), _votes.set_enabled.bind(not on)))
	return rows


## Not `_shortcut_input`: the debug panel takes every function key there.
func _input(event: InputEvent) -> void:
	if _votes != null and _take(event):
		get_viewport().set_input_as_handled()


## Not `_input`: a drop-down or a panel over this one has the first word on Esc.
func _shortcut_input(event: InputEvent) -> void:
	var key: InputEventKey = event as InputEventKey
	if is_open() and key != null and key.pressed and not key.echo and key.physical_keycode == KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		close_panel()


func _process(delta: float) -> void:
	if _votes == null:
		return
	_votes.advance(roundi(delta * 1000.0))
	if _note_left > 0.0:
		_note_left -= delta
		if _note_left <= 0.0:
			_say("")
	if is_open():
		_poll_left -= delta
		if _poll_left <= 0.0:
			_poll_left = POLL_SECONDS
			_refresh_panel()
	_prompt.place(get_viewport().get_visible_rect().size, _hud_lines_end())


func _take(event: InputEvent) -> bool:
	if _is_typing():
		return false
	for answer: Array in [[&"vote_yes", true], [&"vote_no", false]]:
		if event.is_action_pressed(answer[0]) and _votes.can_answer():
			_votes.answer(answer[1])
			return true
	if _votes.is_host() or not event.is_action_pressed(&"admin_panel"):
		return false
	if is_open():
		close_panel()
		return true
	if _is_busy.is_valid() and bool(_is_busy.call()):
		return false
	open_panel()
	return true


func _is_typing() -> bool:
	var focused: Control = get_viewport().gui_get_focus_owner()
	return focused is LineEdit or focused is TextEdit


func _on_changed() -> void:
	var phase: String = _votes.state()["phase"]
	var was_running: bool = _phase == MatchVote.PHASE_OPEN or _phase == MatchVote.PHASE_PASSED
	_phase = phase
	if was_running and not _votes.is_running():
		_say(VoteWords.outcome_text(_votes.state()))
	elif not was_running and _votes.is_running():
		_say(VotePrompt.called_text(_votes.state()))
	else:
		_draw_prompt()
	if is_open():
		_refresh_panel()


func _refresh_panel() -> void:
	if _votes.can_call():
		_panel.refresh()
	else:
		close_panel()


func _on_refused(text: String) -> void:
	if is_open():
		_panel.say(text)
	else:
		_say(text)


func _say(text: String) -> void:
	_note = text
	_note_left = 0.0 if text.is_empty() else NOTE_SECONDS
	_draw_prompt()


func _draw_prompt() -> void:
	_prompt.show_vote(_votes.state(), _votes.can_answer(), _votes.my_answer(), _note)


func _hud_lines_end() -> float:
	var hud: Node = _hud.call() as Node if _hud.is_valid() else null
	var end: float = 0.0
	if not is_instance_valid(hud):
		return end
	for line_name: String in HUD_LINES:
		var line: Control = hud.get_node_or_null(line_name) as Control
		if line != null and line.is_visible_in_tree():
			end = maxf(end, line.global_position.y + line.get_combined_minimum_size().y)
	return end


static func _row(node: String, text: String, action: Callable, enabled: bool = true) -> Dictionary:
	return {"node": node, "text": text, "enabled": enabled, "action": action}
