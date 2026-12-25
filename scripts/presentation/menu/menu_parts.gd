# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Build reusable page controls once, then change visibility or styling. Keep the page
## stack's minimum height fixed as tabs and groups change.

const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const Write = preload("res://scripts/presentation/ui/admin_write.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")

## Base units: two lines of status text or one button. Fixed, so a status line that wraps,
## empties or reappears never moves the bar.
const BAR_HEIGHT: float = 64.0
const BAR_NOTES: String = "BarNotes"


## At most one context line. A row with an empty `HeaderControls` box for selectors, or with
## `stacked` a centred column without one. The labels keep their builder's sizes and colours,
## which only the skin knows.
static func header(title: Label, context: Label, stacked: bool = false) -> BoxContainer:
	var box: BoxContainer = VBoxContainer.new() if stacked else HBoxContainer.new()
	box.name = "Header"
	if not stacked:
		box.add_theme_constant_override("separation", UiScale.gap(16))
	for label: Label in [title, context]:
		if label == null:
			continue
		if not stacked:
			label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
			label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		box.add_child(label)
	if stacked:
		return box
	var controls := HBoxContainer.new()
	controls.name = "HeaderControls"
	controls.add_theme_constant_override("separation", UiScale.gap(10))
	box.add_child(controls)
	return box


## Cut with an ellipsis rather than grown, so a long map name never pushes the selectors out
## of the window.
static func context_line() -> Label:
	var context := Label.new()
	context.name = "Context"
	context.theme_type_variation = MenuLook.MUTED_LABEL
	context.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	context.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	context.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	context.clip_text = true
	context.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	return context


## `pages` is `[{"id", "label"}]`. Returns `{"strip": HBoxContainer, "buttons": {id: Button}}`,
## none pressed until `show_page`. A second level of tabs passes `MenuLook.SUB_PAGE_TAB`.
static func page_tabs(pages: Array[Dictionary], on_pressed: Callable,
		variation: StringName = MenuLook.PAGE_TAB) -> Dictionary:
	var strip := HBoxContainer.new()
	strip.name = "PageTabs"
	strip.add_theme_constant_override("separation", UiScale.gap(6))
	var buttons: Dictionary = {}
	for page: Dictionary in pages:
		var id := str(page.get("id", ""))
		var button := Button.new()
		button.name = "PageTab_" + id
		button.text = str(page.get("label", id))
		button.theme_type_variation = variation
		button.toggle_mode = true
		button.focus_mode = Control.FOCUS_ALL
		button.pressed.connect(on_pressed.bind(id))
		strip.add_child(button)
		buttons[id] = button
	return {"strip": strip, "buttons": buttons}


## A MarginContainer, so its minimum height is the shown page's floored at `floor_height`: a
## short page does not pull up what is below, and a tall one still says so when measured.
## Returns `{"stack": Container, "pages": {id: VBoxContainer}}`, every page hidden.
static func page_stack(ids: Array[String], floor_height: float) -> Dictionary:
	var stack := MarginContainer.new()
	stack.name = "Pages"
	stack.custom_minimum_size = Vector2(0.0, floor_height)
	for side: String in ["margin_left", "margin_right", "margin_top", "margin_bottom"]:
		stack.add_theme_constant_override(side, 0)
	var pages: Dictionary = {}
	for id: String in ids:
		var page := VBoxContainer.new()
		page.name = "Page_" + id
		page.add_theme_constant_override("separation", UiScale.gap(10))
		page.visible = false
		stack.add_child(page)
		pages[id] = page
	return {"stack": stack, "pages": pages}


## Writes `visible` and the pressed state only, so switching pages adds, frees and restyles
## nothing.
static func show_page(tabs: Dictionary, stack: Dictionary, id: String, writer: Write) -> void:
	var buttons: Dictionary = tabs.get("buttons", {})
	for key: Variant in buttons:
		writer.pressed(buttons[key] as Button, str(key) == id)
	var pages: Dictionary = stack.get("pages", {})
	for key: Variant in pages:
		writer.shown(pages[key] as Control, str(key) == id)


## Returns `{"toggle", "rows", "label"}`, rows hidden; the caller places both, connects
## `toggle.toggled` and calls `set_open`. The toggle is as wide as its mark and words, so its
## words start where the rows under it do.
static func collapsible(toggle_name: String, rows_name: String, label: String) -> Dictionary:
	var toggle := CheckBox.new()
	toggle.name = toggle_name
	toggle.text = label
	toggle.theme_type_variation = MenuLook.DISCLOSURE_TOGGLE
	toggle.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	var rows := VBoxContainer.new()
	rows.name = rows_name
	rows.add_theme_constant_override("separation", UiScale.gap(10))
	rows.visible = false
	return {"toggle": toggle, "rows": rows, "label": label}


## Sets the toggle's pressed state without emitting `toggled`.
static func set_open(group: Dictionary, open: bool, writer: Write) -> void:
	var toggle: Button = group["toggle"]
	writer.pressed(toggle, open)
	writer.shown(group["rows"] as Control, open)


static func is_open(group: Dictionary) -> bool:
	return (group["rows"] as Control).visible


## Fixed height, so nothing in it moves what is above it. The caller adds its rows, then
## calls `arrange_bar`.
static func action_bar(bar_name: String) -> HBoxContainer:
	var bar := HBoxContainer.new()
	bar.name = bar_name
	bar.custom_minimum_size = Vector2(0.0, UiScale.space(BAR_HEIGHT))
	bar.add_theme_constant_override("separation", UiScale.gap(14))
	var notes := HBoxContainer.new()
	notes.name = BAR_NOTES
	notes.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	notes.add_theme_constant_override("separation", UiScale.gap(14))
	bar.add_child(notes)
	return bar


## Pads nothing, so the bar keeps its fixed height and the page measures as without the band.
static func footer_band(bar: HBoxContainer) -> PanelContainer:
	var band := PanelContainer.new()
	band.name = "FooterBand"
	band.theme_type_variation = MenuLook.FOOTER_BAND
	band.add_child(bar)
	return band


## The stretching box that holds the bar's text.
static func bar_notes(bar: HBoxContainer) -> HBoxContainer:
	return bar.get_node_or_null(BAR_NOTES) as HBoxContainer


## Every bar's rule, left to right: `leave`, the stretching `notes`, `actions`, `primary`.
## It moves nodes, so call it once while the screen is built: rule 2 of `menu_renderer.gd`
## forbids moving nodes afterwards.
static func arrange_bar(bar: HBoxContainer, leave: Control, notes: Array[Control],
		actions: Array[Control], primary: Control) -> void:
	var box := bar_notes(bar)
	for note: Control in notes:
		_move_into(note, box)
		box.move_child(note, box.get_child_count() - 1)
	var order: Array[Control] = []
	if leave != null:
		order.append(leave)
	order.append(box)
	for action: Control in actions:
		if action != null and action != leave and action != primary:
			order.append(action)
	if primary != null:
		order.append(primary)
	for at: int in order.size():
		_move_into(order[at], bar)
		bar.move_child(order[at], at)


## One piece, so every small menu, from the manifest or a host, sits in the same panel.
static func centred_panel(content: Control) -> CenterContainer:
	var centre := CenterContainer.new()
	centre.name = "PanelCentre"
	centre.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	centre.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var panel := PanelContainer.new()
	panel.name = "Panel"
	panel.theme_type_variation = MenuLook.MENU_PANEL
	panel.add_child(content)
	centre.add_child(panel)
	return centre


static func backdrop(frame: ScrollContainer) -> void:
	frame.theme_type_variation = MenuLook.MENU_BACKDROP


static func page_surface(frame: ScrollContainer) -> void:
	frame.theme_type_variation = MenuLook.PAGE_SURFACE


static func _move_into(node: Control, parent: Node) -> void:
	if node.get_parent() == parent:
		return
	if node.get_parent() != null:
		node.get_parent().remove_child(node)
	parent.add_child(node)
