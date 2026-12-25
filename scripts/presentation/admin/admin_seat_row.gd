extends HBoxContainer
## Keep one row per seat and let the panel send its actions. Preserve column spacing
## with invisible placeholders where collapsing a control would shift the row.

signal command_requested(command: Dictionary)
signal picker_requested(picker: Button)

const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const Glyph = preload("res://scripts/presentation/ui/admin_glyph.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")
const Write = preload("res://scripts/presentation/ui/admin_write.gd")
const Picker = preload("res://scripts/presentation/ui/admin_picker.gd")

const PREFIX: Dictionary = {"red": "Red", "blue": "Blue", "free": "Free", "spec": "Spec"}

## Fixed for life.
var slot: int = -1
## "red", "blue", "free" or "spec".
var column: String = "red"
var viewer_mark: bool = false:
	set(value):
		if viewer_mark != value:
			viewer_mark = value
			queue_redraw()

var mark: TextureRect
var name_label: Label
var model_picker: Picker
var skill_picker: Picker
var move_button: Button
var spectate_button: Button
var remove_button: Button
var close_button: Button
var to_red_button: Button
var to_blue_button: Button
var join_button: Button

var _w: Write
var _ops: Array[String] = []
var _note: String = ""
var _seat: Dictionary = {}
var _modes: Dictionary = {}
var _mark_kind: String = ""


func build(slot_index: int, column_kind: String, writer: Write, ops: Array[String]) -> void:
	slot = slot_index
	column = column_kind
	_w = writer
	_ops = ops
	name = "%sRow_%02d" % [PREFIX[column], slot]
	add_theme_constant_override("separation", UiScale.gap(8))
	custom_minimum_size = Vector2(0.0, UiScale.space(44.0))
	visible = false

	mark = TextureRect.new()
	mark.name = "Mark"
	mark.custom_minimum_size = Vector2(UiScale.space(36.0), UiScale.space(36.0))
	mark.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	mark.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	mark.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	mark.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(mark)

	name_label = Label.new()
	name_label.name = "NameLabel"
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_label.custom_minimum_size = Vector2(UiScale.space(80.0), 0.0)
	name_label.clip_text = true
	name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	name_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	add_child(name_label)

	model_picker = _picker("ModelPicker", "set_model", "model", UiScale.space(156.0))
	if column != "spec":
		skill_picker = _picker("SkillPicker", "set_skill", "skill", UiScale.space(150.0))

	match column:
		"red", "blue":
			var other: String = "blue" if column == "red" else "red"
			move_button = _icon("MoveButton", "arrow_right" if column == "red" else "arrow_left",
				{"op": "move", "slot": slot, "side": other})
			spectate_button = _icon("SpectateButton", "eye", {"op": "move", "slot": slot, "side": "spectator"})
			remove_button = _icon("RemoveButton", "cross", {"op": "remove_bot", "slot": slot})
			close_button = _icon("CloseButton", "no_entry", {"op": "close_seat", "slot": slot})
		"free":
			spectate_button = _icon("SpectateButton", "eye", {"op": "move", "slot": slot, "side": "spectator"})
			remove_button = _icon("RemoveButton", "cross", {"op": "remove_bot", "slot": slot})
			close_button = _icon("CloseButton", "no_entry", {"op": "close_seat", "slot": slot})
		"spec":
			to_red_button = _word("ToRedButton", {"op": "move", "slot": slot, "side": "red"})
			to_blue_button = _word("ToBlueButton", {"op": "move", "slot": slot, "side": "blue"})
			join_button = _word("JoinButton", {"op": "move", "slot": slot, "side": "free"})
	# Everything optional starts collapsed; `show_seat` decides.
	for control: Control in _optional_controls():
		control.visible = false


func _optional_controls() -> Array[Control]:
	var all: Array[Control] = []
	for control: Control in [model_picker, skill_picker, move_button, spectate_button, remove_button,
			close_button, to_red_button, to_blue_button, join_button]:
		if control != null:
			all.append(control)
	return all


func _picker(picker_name: String, op: String, field: String, width: float) -> Picker:
	if not _ops.has(op):
		return null
	var picker := Picker.new()
	picker.name = picker_name
	picker.custom_minimum_size = Vector2(width, 0.0)
	picker.pressed.connect(func() -> void: picker_requested.emit(picker))
	picker.chosen.connect(func(index: int) -> void:
		command_requested.emit({"op": op, "slot": slot, field: picker.ids[index]}))
	add_child(picker)
	return picker


func _icon(button_name: String, glyph_kind: String, command: Dictionary) -> Button:
	if not _ops.has(command["op"]):
		return null
	var button := Button.new()
	button.name = button_name
	button.theme_type_variation = MenuLook.ICON_BUTTON
	button.focus_mode = Control.FOCUS_ALL
	button.custom_minimum_size = Vector2(UiScale.space(54.0), UiScale.space(36.0))
	button.expand_icon = true
	_show_glyph(button, glyph_kind)
	button.pressed.connect(func() -> void: command_requested.emit(command.duplicate()))
	add_child(button)
	return button


func _show_glyph(button: Button, glyph_kind: String) -> void:
	var picture: Texture2D = Glyph.texture(glyph_kind)
	_w.property(button, "icon", picture)
	_w.text(button, Glyph.fallback_text(glyph_kind) if picture == null else "")


func _word(button_name: String, command: Dictionary) -> Button:
	if not _ops.has(command["op"]):
		return null
	var button := Button.new()
	button.name = button_name
	button.theme_type_variation = MenuLook.ICON_BUTTON
	button.clip_text = true
	button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	button.custom_minimum_size = Vector2(UiScale.space(132.0), 0.0)
	button.pressed.connect(func() -> void: command_requested.emit(command.duplicate()))
	add_child(button)
	return button


func _draw() -> void:
	MenuLook.draw_seat_row(self, viewer_mark)


func hide_row() -> void:
	_w.shown(self, false)


func _offer(control: Control, mode: String, tip: String) -> void:
	if control == null:
		return
	_modes[String(control.name)] = mode
	_w.presence(control, mode)
	_w.tooltip(control, tip)


func _fill_picker(picker: Picker, context: Dictionary, entries: String, selected: String) -> void:
	if picker == null:
		return
	_w.items(picker, context.get(entries, []), str(context.get(entries + "_signature", "")))
	_w.selected_id(picker, selected)


## `context`: `has_teams`, `models`/`models_signature`, `skills`/`skills_signature`, `red_name`,
## `blue_name`. With a `note` on what is about to happen, the remove button takes that back.
func show_seat(seat: Dictionary, context: Dictionary, note: String = "") -> void:
	_w.shown(self, true)
	_seat = seat
	_note = note
	var kind: String = str(seat.get("kind", "closed"))
	var occupied: bool = bool(seat.get("occupied", false))
	var is_viewer: bool = bool(seat.get("is_viewer", false))
	var is_bot: bool = kind == "bot"
	var is_open: bool = kind == "human" and not occupied
	_w.property(self, "viewer_mark", is_viewer)
	_draw_mark("bot" if is_bot else ("open_seat" if is_open else "person"))
	_draw_name(is_open, is_viewer)
	_fill_picker(model_picker, context, "models", str(seat.get("model", "")))
	_offer(model_picker, "present" if occupied else "ghost", "Body")
	_fill_picker(skill_picker, context, "skills", str(seat.get("skill", "")))
	_offer(skill_picker, "present" if is_bot else "ghost", "Skill")
	if column == "spec":
		_draw_ways_in(occupied, context)
		return
	var other_name: String = str(context.get("blue_name" if column == "red" else "red_name", ""))
	_offer(move_button, "present" if occupied else "ghost", "Move to %s" % other_name)
	_draw_seat_buttons(is_bot, is_open, kind == "human" and occupied)


func _draw_mark(glyph_kind: String) -> void:
	_mark_kind = glyph_kind
	_w.texture(mark, Glyph.texture(glyph_kind))
	var tint: Color = {"red": MenuLook.TEAM_RED, "blue": MenuLook.TEAM_BLUE}.get(column, MenuLook.TEXT)
	_w.property(mark, "self_modulate", MenuLook.muted() if glyph_kind == "open_seat" else tint)


func _draw_name(is_open: bool, is_viewer: bool) -> void:
	var label: String = "Open seat" if is_open else str(_seat.get("name", ""))
	var tone: Color = MenuLook.muted() if is_open else MenuLook.TEXT
	if is_viewer:
		label += " (you)"
		tone = MenuLook.ACCENT
	if not _note.is_empty():
		label += ": " + _note
		tone = MenuLook.tone_color(MenuLook.WARNING_LABEL)
	_w.text(name_label, label)
	_w.colour(name_label, "font_color", tone)


func _draw_ways_in(occupied: bool, context: Dictionary) -> void:
	if join_button == null:
		return
	var has_teams: bool = bool(context.get("has_teams", false))
	for way: Array in [[to_red_button, "red_name", MenuLook.TEAM_RED], [to_blue_button, "blue_name", MenuLook.TEAM_BLUE]]:
		var button: Button = way[0]
		var team: String = str(context.get(way[1], ""))
		_w.text(button, team)
		_w.colour(button, "font_color", way[2])
		_w.colour(button, "font_hover_color", (way[2] as Color).lightened(0.3))
		_offer(button, "present" if occupied and has_teams else "collapsed", "Move to %s" % team)
	_w.text(join_button, "Join game")
	_offer(join_button, "present" if occupied and not has_teams else "collapsed", "Move onto the floor")


## A bot cannot watch. A person's last cell is a ghost of Remove, so the buttons before
## it keep their place.
func _draw_seat_buttons(is_bot: bool, is_open: bool, is_person: bool) -> void:
	_offer(spectate_button, "present" if is_person else "ghost", "Move to the spectators")
	_offer(remove_button, "present" if is_bot else ("collapsed" if is_open else "ghost"),
		"Remove this bot" if _note.is_empty() else "Keep this bot")
	_offer(close_button, "present" if is_open else "collapsed", "Close this seat")
	if remove_button != null:
		_show_glyph(remove_button, "cross" if _note.is_empty() else "undo")


## For a suite that must not trust labels alone.
func read_back() -> Dictionary:
	var controls: Dictionary = {}
	var enabled: Dictionary = {}
	for pair: Array in [["model", model_picker], ["skill", skill_picker], ["move", move_button],
			["spectate", spectate_button], ["remove", remove_button], ["close", close_button],
			["to_red", to_red_button], ["to_blue", to_blue_button], ["join", join_button]]:
		var control: Control = pair[1]
		var present: bool = control != null and str(_modes.get(String(control.name), "collapsed")) == "present" and control.visible
		controls[pair[0]] = present
		enabled[pair[0]] = present and not (control as BaseButton).disabled
	return {
		"slot": slot, "row": String(name), "column": column,
		"name": str(_seat.get("name", "")), "text": name_label.text, "note": _note,
		"kind": str(_seat.get("kind", "")), "occupied": bool(_seat.get("occupied", false)),
		"mark": _mark_kind,
		"is_viewer": viewer_mark,
		"model": _selected(model_picker), "skill": _selected(skill_picker),
		"controls": controls, "enabled": enabled,
	}


static func _selected(picker: Picker) -> String:
	return "" if picker == null else picker.selected_id
