extends RefCounted
## Build the local pause or online match menu in a shared order. The host supplies its
## wording and actions. Omit rows with no action.

const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const MatchPanelLook = preload("res://scripts/presentation/ui/match_panel_look.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")

## Row ids. Tests find rows by their node names.
const RESUME := "resume"
const SETTINGS := "settings"
const SUICIDE := "suicide"
const RESPAWN := "respawn"
const SPECTATE := "spectate"
const TEAM := "team"
const ADMIN := "admin"
const RESTART := "restart"
const LEAVE := "leave"

const RESUME_NODE := "ResumeButton"
const SETTINGS_NODE := "SettingsButton"

const NODES: Dictionary = {
	RESUME: RESUME_NODE, SETTINGS: SETTINGS_NODE, SUICIDE: "SuicideButton", RESPAWN: "RespawnButton",
	SPECTATE: "SpectateButton", ADMIN: "AdminPanelButton", RESTART: "RestartMatchButton",
	LEAVE: "MainMenuButton",
}

## The local menu's words. "−" in the Respawn row is U+2212, where the online menu's is ASCII.
const LOCAL_WORDS: Dictionary = {
	"title": "Match paused", "subtitle": "The local match clock is stopped.",
	RESUME: "Resume", SETTINGS: "Settings", SUICIDE: "Respawn (−1 score)", RESPAWN: "Respawn",
	SPECTATE: "Spectate", "rejoin": "Rejoin the game", ADMIN: "Server admin",
	RESTART: "Restart match", LEAVE: "Main menu",
}

## The online menu's words: it pauses nothing, so it says so.
const ONLINE_WORDS: Dictionary = {
	"title": "Match menu", "subtitle": "The match is still running.",
	RESUME: "Resume", SETTINGS: "Settings", SUICIDE: "Respawn (-1 score)", RESPAWN: "Respawn",
	SPECTATE: "Spectate", "rejoin": "Rejoin the game", ADMIN: "Server admin",
	RESTART: "Restart match", LEAVE: "Leave match",
}

## The overlay's layer: under the client's connection screen (20), which never shares the screen
## with this menu, and over the HUD, which does.
const LAYER: int = 19


## What one host's menu holds. Every action is a Callable taking no argument except `switch_team`,
## which takes the row's team token (`MatchHudText.team_switch_rows_for`'s `team`).
class Spec:
	var words: Dictionary
	var resume: Callable
	var settings: Callable
	## Alive: dying costs a point.
	var suicide: Callable
	## Dead and not watching: the ordinary respawn request.
	var respawn: Callable
	var spectate: Callable
	var spectating: bool = false
	## `MatchHudText.team_switch_rows_for`'s rows: `{team, text, node, enabled}`.
	var team_rows: Array[Dictionary] = []
	var switch_team: Callable
	var admin: Callable
	## More rows of the host's, below Server admin: `{node, text, enabled, action}`. Each closes the menu first.
	var extra_rows: Array[Dictionary] = []
	var restart: Callable
	var leave: Callable

	func _init(host_words: Dictionary) -> void:
		words = host_words


## The menu as data, in its order, rows with no action left out.
static func rows(spec: Spec) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	_add(out, spec, RESUME, spec.resume)
	_add(out, spec, SETTINGS, spec.settings)
	_add(out, spec, SUICIDE, spec.suicide)
	_add(out, spec, RESPAWN, spec.respawn)
	if spec.spectate.is_valid():
		out.append(_row(SPECTATE, NODES[SPECTATE], str(spec.words["rejoin" if spec.spectating else SPECTATE]), true, spec.spectate))
	if spec.switch_team.is_valid():
		for team_row: Dictionary in spec.team_rows:
			out.append(_row(TEAM, str(team_row.node), str(team_row.text), bool(team_row.enabled),
				spec.switch_team.bind(str(team_row.team))))
	_add(out, spec, ADMIN, spec.admin)
	for extra: Dictionary in spec.extra_rows:
		out.append(_row("extra", str(extra.node), str(extra.text), bool(extra.enabled), func() -> void:
			spec.resume.call()
			(extra.action as Callable).call()))
	_add(out, spec, RESTART, spec.restart)
	_add(out, spec, LEAVE, spec.leave)
	return out


## The rows as buttons, appended to `box`, each made by the host's own
## `make_button(text: String, action: Callable, node_name: String) -> Button` and dressed as a small
## menu's row (`MenuLook.menu_row`), Resume the accent. Before the first row that ends the match
## (Restart match, or the way out) comes `MatchPanelLook.way_out_gap()`, a space and not a button,
## when any row stands above it.
static func fill(box: Node, spec: Spec, make_button: Callable) -> void:
	var spaced: bool = false
	var above: int = 0
	for row: Dictionary in rows(spec):
		if not spaced and str(row.id) in [RESTART, LEAVE]:
			spaced = true
			if above > 0:
				box.add_child(MatchPanelLook.way_out_gap())
		var button: Button = make_button.call(str(row.text), row.action as Callable, str(row.node))
		button.disabled = not bool(row.enabled)
		MenuLook.menu_row(button, str(row.id) == RESUME)
		box.add_child(button)
		above += 1


## The keyboard on the row named `node_name`, or on Resume when the menu has no such row.
static func focus(box: Node, node_name: String) -> void:
	var focused := box.get_node_or_null(node_name) as Button
	(focused if focused != null else box.get_node(RESUME_NODE) as Button).grab_focus()


## The online overlay: its own layer over the match, a backdrop that takes the clicks, and the local
## pause menu's panel (`MatchPanelLook.dress_panel`) holding the title, the subtitle and the rows,
## added under `parent` with the keyboard on Resume. Sizes are `UiScale`'s, as the local menu's are.
static func open_layer(parent: Node, spec: Spec) -> CanvasLayer:
	var layer := CanvasLayer.new()
	layer.name = "MatchMenu"
	layer.layer = LAYER
	var backdrop := ColorRect.new()
	backdrop.name = "Backdrop"
	backdrop.color = MenuLook.scrim()
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# STOP, where the connection screen's backdrop is IGNORE: a click meant for a button here must
	# not also reach the world behind it.
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	layer.add_child(backdrop)
	var centre := CenterContainer.new()
	centre.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	centre.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(centre)
	var panel := PanelContainer.new()
	panel.name = "Panel"
	MatchPanelLook.dress_panel(panel)
	centre.add_child(panel)
	var box := VBoxContainer.new()
	box.name = "Rows"
	# The local pause menu's column (`local_match_app.gd` `_build_shell`): its width and spacing.
	box.custom_minimum_size.x = UiScale.space(MatchPanelLook.COLUMN_WIDTH)
	box.add_theme_constant_override("separation", UiScale.gap(MatchPanelLook.COLUMN_GAP))
	panel.add_child(box)
	var title := _overlay_label(str(spec.words.title), MatchPanelLook.TITLE_SIZE)
	var subtitle := _overlay_label(str(spec.words.subtitle), MatchPanelLook.LINE_SIZE)
	MatchPanelLook.dress_head(title, subtitle)
	box.add_child(title)
	box.add_child(subtitle)
	fill(box, spec, func(text: String, action: Callable, node_name: String) -> Button:
		return _overlay_button(text, action, node_name))
	parent.add_child(layer)
	focus(box, RESUME_NODE)
	return layer


static func _add(out: Array[Dictionary], spec: Spec, id: String, action: Callable) -> void:
	if action.is_valid():
		out.append(_row(id, NODES[id], str(spec.words[id]), true, action))


static func _row(id: String, node: String, text: String, enabled: bool, action: Callable) -> Dictionary:
	return {"id": id, "node": node, "text": text, "enabled": enabled, "action": action}


## A label as the local app makes one (`local_match_app.gd` `_label`): `size` in base units, the words'
## colour the look's.
static func _overlay_label(text: String, size: int) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", UiScale.font(size))
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


## A row's button as the local app makes one (`local_match_app.gd` `_button`): the look's size and words.
static func _overlay_button(text: String, action: Callable, node_name: String) -> Button:
	var button := Button.new()
	button.name = node_name
	button.text = text
	button.custom_minimum_size.y = UiScale.space(MatchPanelLook.ROW_HEIGHT)
	button.pressed.connect(action)
	return button
