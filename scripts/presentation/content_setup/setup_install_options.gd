# SPDX-License-Identifier: GPL-2.0-or-later
extends VBoxContainer
## Source and destination information, with optional portable install controls.

const Tabletop := preload("res://scripts/presentation/content_setup/setup_tabletop.gd")
const MenuLook := preload("res://scripts/presentation/ui/menu_look.gd")

signal capacity_recheck_requested()
signal destination_requested()
signal expanded_changed()

var expanded := false
var _change: Button
var _location_warning: Label

var _expanded: VBoxContainer
var _shortcut: CheckBox
var _store: LineEdit
var _download: LineEdit
var _original: LineEdit
var _space: Label
var _blocked: Label
var _check: Button


func build(shortcut_available: bool, shortcut_exists: bool, windows_install: bool) -> void:
	name = "InstallOptions"
	add_theme_constant_override("separation", 8)
	_blocked = _label("SpaceWarning", self)
	_blocked.add_theme_color_override("font_color", Color("ffd5bc"))
	_blocked.hide()
	_check = Button.new()
	_check.name = "CheckSpaceButton"
	_check.text = "Check again"
	_check.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_check.theme_type_variation = Tabletop.QUIET
	_check.pressed.connect(func() -> void: capacity_recheck_requested.emit())
	add_child(_check)
	_check.hide()
	var disclosure := CheckBox.new()
	disclosure.name = "OptionsToggle"
	disclosure.theme_type_variation = MenuLook.DISCLOSURE_TOGGLE
	disclosure.text = "Import options" if windows_install else "Installation options"
	disclosure.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	add_child(disclosure)
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", Tabletop.box(Tabletop.INSET, 12, 9))
	add_child(panel)
	panel.hide()
	disclosure.toggled.connect(func(on: bool) -> void:
		expanded = on
		panel.visible = on
		expanded_changed.emit())
	_expanded = VBoxContainer.new()
	_expanded.add_theme_constant_override("separation", 8)
	panel.add_child(_expanded)
	if shortcut_available:
		_shortcut = CheckBox.new()
		_shortcut.name = "DesktopShortcut"
		_shortcut.text = "Create a desktop shortcut" if not shortcut_exists else "Desktop shortcut already exists"
		_shortcut.button_pressed = shortcut_exists
		_shortcut.disabled = shortcut_exists
		_expanded.add_child(_shortcut)
	_original = _path_field("DetectedSourcePath", "Smokin’ Guns 1.1 folder · Read only")
	_store = _path_field("ContentStore", "Imported assets")
	if not windows_install:
		_change = Button.new()
		_change.name = "ChangeDestination"
		_change.text = "Change location…"
		_change.theme_type_variation = Tabletop.QUIET
		_change.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		_change.pressed.connect(func() -> void: destination_requested.emit())
		_expanded.add_child(_change)
		_location_warning = _label("LocationWarning", _expanded)
		_location_warning.add_theme_color_override("font_color", Color("ffd5bc"))
		_location_warning.hide()
	_download = _path_field("OriginalDestination", "Downloaded 1.1 files")
	_space = _label("Capacity", _expanded)


func location_warning(message: String) -> void:
	_location_warning.text = message
	_location_warning.visible = not message.is_empty()


func allow_change(allowed: bool) -> void:
	if _change != null:
		_change.visible = allowed


func wants_shortcut() -> bool:
	return _shortcut != null and _shortcut.button_pressed and not _shortcut.disabled


func present(store: String, download: String, original: String, capacity: Dictionary) -> void:
	_store.text = store
	_store.tooltip_text = store
	_download.text = download
	_download.tooltip_text = download
	_download.get_parent().visible = not download.is_empty()
	_original.text = original
	_original.tooltip_text = original
	_original.get_parent().visible = not original.is_empty()
	_space.text = String(capacity.get("message", ""))
	_space.visible = not _space.text.is_empty()
	var blocked := not bool(capacity.get("ok", true))
	_blocked.visible = blocked
	_blocked.text = _space.text if blocked else ""
	_check.visible = blocked
	_space.visible = not blocked and not _space.text.is_empty()


func _path_field(node_name: String, caption: String) -> LineEdit:
	var row := VBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	_expanded.add_child(row)
	_label(node_name + "Caption", row).text = caption
	var field := LineEdit.new()
	field.name = node_name
	field.editable = false
	field.accessibility_name = caption
	row.add_child(field)
	return field


func _label(node_name: String, parent: Control) -> Label:
	var label := Label.new()
	label.name = node_name
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	parent.add_child(label)
	return label
