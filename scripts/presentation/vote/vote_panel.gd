# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/presentation/admin/admin_tabbed_panel.gd"
## "Call a vote": the host's panel, but every change goes into `ClientVote.draft`, listed beside the
## tabs until it is sent as one package. The controls show what the draft would make of the match.

const ClientVote = preload("res://scripts/gameplay/vote/client_vote.gd")
const Glyph = preload("res://scripts/presentation/ui/admin_glyph.gd")
const VotePackage = preload("res://scripts/domain/vote/vote_package.gd")
const VoteWords = preload("res://scripts/domain/vote/vote_words.gd")

const PANEL_SIZE := Vector2(1840.0, 960.0)
const MAP_COLUMNS := 3
const PACKAGE_WIDTH := 480.0
const SEAT_OPS: Array[String] = ["add_bot", "remove_bot"]
const LEAVING := "leaves if the vote passes"

var _votes: ClientVote
var _state: Dictionary = {}
var _lines: Array[Control] = []
var _hint := Label.new()
var _verdict := Label.new()
var _call := Button.new()
## The last refusal, until the player changes something.
var _said: String = ""


func _init() -> void:
	super("Call a vote", PANEL_SIZE, SEAT_OPS, MAP_COLUMNS)
	name = "VotePanel"
	_middle.add_child(_build_package())


func setup(votes: ClientVote) -> void:
	_votes = votes


func open() -> void:
	if _is_open:
		return
	_said = ""
	_state = {}
	_tab = "map"
	super()


## Redraws the match only when it changed; the package can be out of date without it.
func refresh() -> void:
	var state: Dictionary = _votes.base_state()
	if state == _state:
		_draw_package()
	else:
		_draw_state(state)


func say(text: String) -> void:
	_said = text
	_draw_package()


func _build_package() -> Control:
	var section := PanelContainer.new()
	section.name = "Package"
	section.theme_type_variation = MenuLook.SECTION
	section.custom_minimum_size.x = UiScale.space(PACKAGE_WIDTH)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", UiScale.gap(8))
	section.add_child(column)
	var title := Label.new()
	title.text = "Your vote"
	title.theme_type_variation = Look.COLUMN_TITLE_FREE
	column.add_child(title)
	_hint.name = "Hint"
	_hint.text = "Pick what to change. Everybody votes on all of it at once."
	_hint.theme_type_variation = Look.DIM_LABEL
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	column.add_child(_hint)
	for index: int in VotePackage.MAX_CHANGES:
		_lines.append(_build_line(index))
		column.add_child(_lines[index])
	_verdict.name = "Verdict"
	_verdict.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_verdict.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_verdict.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	column.add_child(_verdict)
	_call.name = "CallButton"
	_call.text = "Call vote"
	_call.theme_type_variation = MenuLook.PRIMARY_BUTTON
	_call.pressed.connect(_call_vote)
	column.add_child(_call)
	return section


func _build_line(index: int) -> Control:
	var row := HBoxContainer.new()
	row.name = "Change_%d" % index
	row.add_theme_constant_override("separation", UiScale.gap(8))
	row.visible = false
	var text := Label.new()
	text.name = "ChangeText"
	text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	text.clip_text = true
	text.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	row.add_child(text)
	var remove := Button.new()
	remove.name = "RemoveChange"
	remove.theme_type_variation = MenuLook.ICON_BUTTON
	remove.icon = Glyph.texture("cross")
	remove.add_theme_constant_override("icon_max_width", UiScale.gap(20))
	remove.tooltip_text = "Leave this out"
	remove.pressed.connect(_remove_change.bind(index))
	row.add_child(remove)
	return row


## Asked again for a bot already on the list, a removal is taken back.
func _send(command: Dictionary) -> void:
	var removals: Dictionary = _votes.draft.removals()
	if command["op"] == "remove_bot" and removals.has(command["slot"]):
		_remove_change(removals[command["slot"]])
		return
	var state: Dictionary = _votes.base_state()
	_said = VoteWords.refusal_text(_votes.draft.add(command, state), 0)
	_draw_state(state)


func _remove_change(index: int) -> void:
	var state: Dictionary = _votes.base_state()
	_votes.draft.remove_at(index, state)
	_said = ""
	_draw_state(state)


func _call_vote() -> void:
	_said = ""
	_votes.call_vote()


func _draw_state(state: Dictionary) -> void:
	_state = state
	# The overlay closes the panel of a match that has gone.
	if not state.is_empty():
		_draw_pages(state, _votes.draft.next_mode(state), _votes.draft.next_map(state), _drafted_options(), _leaving())
	_draw_package()


## The options a vote can change, each at the value drafted for it.
func _drafted_options() -> Array[Dictionary]:
	var options: Array[Dictionary] = []
	for option: Dictionary in Copy.match_options(_state):
		if VotePackage.VOTABLE_OPTIONS.has(option["id"]):
			var drafted: Dictionary = _votes.draft.change_for("set_option", option["id"])
			options.append(option.merged({"value": drafted.get("value", option["value"])}, true))
	return options


func _leaving() -> Dictionary:
	var notes: Dictionary = {}
	for slot: int in _votes.draft.removals():
		notes[slot] = LEAVING
	return notes


func _draw_package() -> void:
	var texts: Array[String] = _votes.draft.texts()
	_w.shown(_hint, texts.is_empty())
	for index: int in _lines.size():
		_w.shown(_lines[index], index < texts.size())
		if index < texts.size():
			_w.text(_lines[index].get_node("ChangeText") as Label, texts[index])
	var package: Dictionary = _votes.draft.view(_state)
	var is_ready: bool = str(package["reason"]).is_empty()
	_w.text(_verdict, _verdict_text(package))
	_w.tone(_verdict, MenuLook.MUTED_LABEL if is_ready and _said.is_empty() else MenuLook.WARNING_LABEL)
	_w.disabled(_call, not is_ready or _votes.is_calling() or not _votes.can_call())


func _verdict_text(package: Dictionary) -> String:
	if not _said.is_empty():
		return _said
	if not _votes.draft.has_changes():
		return ""
	if _votes.is_calling():
		return "Asking the server..."
	if str(package["reason"]).is_empty():
		return "The vote will read: %s" % ", ".join(PackedStringArray(package["lines"]))
	return VoteWords.refusal_text(package["reason"], 0)
