extends RefCounted
## The HUD supplies results and decides visibility. Apply the menu theme only to the
## panel root so the original HUD underneath retains its own theme.

const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const MatchPanelLook = preload("res://scripts/presentation/ui/match_panel_look.gd")
const MenuTable = preload("res://scripts/presentation/ui/menu_table.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")

## The score table's text size, in base units.
const SCORE_FONT: int = 19
## The tallest the score table grows before it scrolls, in base units: a sixteen-seat match's table
## (seventeen rows) and the rest of the panel, a network client's next-match line and two buttons
## included, still fit a 1280x720 window; only a larger roster scrolls.
const SCORES_CAP: float = 620.0

var _results: Control
var _results_content: VBoxContainer
## The flat table's text the screen was filled with, which `results_text` reads back.
var _scores_text: String = ""
## The HUD's makers, `(value: String, font_size: int, centered: bool) -> Label` and
## `(value: String, action: Callable, button_name: String) -> Button`.
var _make_label: Callable
var _make_button: Callable


func _init(make_label: Callable, make_button: Callable) -> void:
	_make_label = make_label
	_make_button = make_button


## Builds the screen, hidden, as the next child of `host`; the HUD adds it first, so it sits under
## everything else.
func build(host: Control) -> void:
	_results = Control.new()
	_results.name = "Results"
	_results.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_results.mouse_filter = Control.MOUSE_FILTER_IGNORE
	host.add_child(_results)
	var backdrop: ColorRect = ColorRect.new()
	backdrop.name = "ResultsBackdrop"
	backdrop.color = MenuLook.scrim()
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_results.add_child(backdrop)
	var results_center: CenterContainer = CenterContainer.new()
	results_center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	results_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_results.add_child(results_center)
	var results_panel: PanelContainer = PanelContainer.new()
	results_panel.name = "ResultsPanel"
	MatchPanelLook.dress_panel(results_panel)
	results_center.add_child(results_panel)
	_results_content = VBoxContainer.new()
	# The column's width rather than the panel's, as the shell's small menus set it (`_screen_column`):
	# the panel's padding goes round it.
	_results_content.custom_minimum_size.x = UiScale.space(MatchPanelLook.COLUMN_WIDTH)
	_results_content.add_theme_constant_override("separation", UiScale.gap(MatchPanelLook.COLUMN_GAP))
	results_panel.add_child(_results_content)
	_results.hide()


## Whether `build` has made the screen and it has not been freed with its host.
func is_built() -> bool:
	return is_instance_valid(_results)


func is_shown() -> bool:
	return _results.visible


func hide() -> void:
	_results.hide()


## Fills the panel and puts the screen up, replacing whatever it showed before. `scores` is the table:
## its rows, which of them are the player's and the winner's, and its text, which `results_text`
## reads back; the table's height sizes the scroll box. `next_match_text`, when not empty, is the network
## client's line about the next match, under the reason. `buttons` are `{text, action, name}` in
## order, and `primary: true` on the one that is the screen's accent action (none may be); the one at
## `focused_index` takes the focus.
func show_results(title_text: String, mode_text: String, scores: MenuTable.ScoreRows,
		reason_text: String, next_match_text: String, buttons: Array[Dictionary], focused_index: int) -> void:
	for child: Node in _results_content.get_children():
		_results_content.remove_child(child)
		child.queue_free()
	var title: Label = _label(title_text, MatchPanelLook.TITLE_SIZE)
	title.name = "ResultsTitle"
	_results_content.add_child(title)
	var subtitle: Label = _label(mode_text, MatchPanelLook.LINE_SIZE)
	subtitle.name = "ResultsMode"
	_results_content.add_child(subtitle)
	MatchPanelLook.dress_head(title, subtitle)
	_scores_text = scores.text
	var results_scroll: ScrollContainer = ScrollContainer.new()
	results_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var results_scores: Control = MenuTable.score_table("ResultsScores")
	results_scroll.add_child(results_scores)
	_results_content.add_child(results_scroll)
	MenuTable.fill_table(results_scores, scores, SCORE_FONT)
	# As tall as the table, up to a cap past which it scrolls, measured once it is in the tree and
	# its words have a font: a padded row is taller than 30 units.
	var rows_height: float = maxf(UiScale.space(30.0) * (scores.cells.size() + 1), results_scores.get_combined_minimum_size().y)
	results_scroll.custom_minimum_size.y = minf(UiScale.space(SCORES_CAP), rows_height)
	var reason_label: Label = _label(reason_text, MatchPanelLook.LINE_SIZE)
	reason_label.name = "ResultsReason"
	MenuLook.set_tone(reason_label, MenuLook.MUTED_LABEL)
	_results_content.add_child(reason_label)
	if not next_match_text.is_empty():
		var next: Label = _label(next_match_text, MatchPanelLook.LINE_SIZE)
		next.name = "NextMatchNotice"
		MenuLook.set_tone(next, MenuLook.MUTED_LABEL)
		_results_content.add_child(next)
	var focused: Button = null
	for index: int in buttons.size():
		var spec: Dictionary = buttons[index]
		var button: Button = _make_button.call(str(spec["text"]), spec["action"] as Callable, str(spec["name"])) as Button
		MenuLook.menu_row(button, bool(spec.get("primary", false)))
		_results_content.add_child(button)
		if index == focused_index:
			focused = button
	_results.show()
	if focused != null and focused.is_inside_tree():
		focused.grab_focus()


## The network client's next-match line, or null when the screen has none.
func next_match_notice() -> Label:
	if not is_instance_valid(_results_content):
		return null
	return _results_content.get_node_or_null("NextMatchNotice") as Label


## The results screen's text, for hosts and tests: title, table, reason, mode; empty while it is
## not up. The HUD forwards it as `results_text()`.
func results_text() -> Dictionary:
	if not _results.visible:
		return {}
	return {
		"title": (_results_content.get_node("ResultsTitle") as Label).text,
		"scores": _scores_text,
		"reason": (_results_content.get_node("ResultsReason") as Label).text,
		"mode": (_results_content.get_node("ResultsMode") as Label).text,
	}


## A label made by the HUD's maker, so the screen's text looks like the rest of the HUD's.
func _label(value: String, font_size: int = 20, centered: bool = false) -> Label:
	return _make_label.call(value, font_size, centered) as Label
