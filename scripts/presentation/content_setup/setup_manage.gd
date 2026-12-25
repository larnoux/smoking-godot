# SPDX-License-Identifier: GPL-2.0-or-later
extends Control
## The native supervisor owns the files. This view requests a separate
## default-No confirmation after the game has released its open resources.
const Look := preload("res://scripts/presentation/content_setup/setup_tabletop.gd")

signal shortcut_requested()
signal action_requested(action: int)

var _windows_install := OS.get_environment("SG_WINDOWS_INSTALL") == "1"
var _look := Look.new(OS.get_environment("SG_SETUP_ART"))
var _list: VBoxContainer
var _shortcut: Button
var _review: VBoxContainer
var _home: VBoxContainer
var _back: Button
var _uninstall: Button


func _ready() -> void:
	name = "ManageGame"
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = _look.theme()
	_look.build_backdrop(self)
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", Look.box(Look.PANEL, 34, 24))
	add_child(panel)
	var position_panel := func() -> void: Look.place_panel(panel, size, Vector2(690, 538))
	resized.connect(position_panel)
	position_panel.call()
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.follow_focus = true
	panel.add_child(scroll)
	_home = _page(scroll, "Manage Smokin’ Guns" if _windows_install else "Manage game")
	if not _windows_install:
		_text("Keep this folder together. Hold Shift while opening Smokin’ Guns to return here.")
	_folder()
	var play := _button("Play" if _windows_install else "Open game", func() -> void: action_requested.emit(40), true)
	_button("Import or repair 1.1 assets", func() -> void: action_requested.emit(42))
	var folder := OS.get_environment("SG_SETUP_APP_ROOT")
	if _windows_install and folder.is_absolute_path():
		_button("Open game folder", func() -> void: OS.shell_open(folder))
	_shortcut = _button("Create desktop shortcut", func() -> void: shortcut_requested.emit())
	if not OS.get_environment("SG_SETUP_SHORTCUT_PATH").is_empty():
		shortcut_result(true)
	_uninstall = _button("Uninstall…", _show_removal)
	_button("Exit" if _windows_install else "Close", func() -> void: action_requested.emit(0))
	_review = _page(scroll, "Uninstall Smokin’ Guns?" if _windows_install else "Uninstall this copy?")
	if _windows_install:
		_text("Uninstall removes verified game files, downloads and imported assets owned by this installation, its shortcuts and its entry in Installed apps.")
		_folder()
		_text("Your separate Smokin’ Guns 1.1 installation, shared imported assets, settings, saves and unrelated files stay.")
	else:
		_text("Remove only the verified game, menus and installer files in this folder’s GameData directory.")
		_folder()
		_text("Keep your original game, downloads, prepared content shared with other versions, settings, saves and unrelated files.")
		_text("After closing, delete Smokin’ Guns.exe and any shortcut yourself. Empty folders may remain.")
	_back = _button("Keep game", _keep)
	_button("Continue to uninstall…", func() -> void: action_requested.emit(43))
	_review.hide()
	play.grab_focus()
	print("SETUP_V2_MANAGE")


func _page(scroll: ScrollContainer, title: String) -> VBoxContainer:
	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", 10)
	scroll.add_child(_list)
	_look.kicker(_text("Smokin’ Guns    /    " + OS.get_environment("SG_SETUP_VERSION")))
	_look.headline(_text(title))
	return _list


func _text(value: String) -> Label:
	var label := Label.new()
	label.text = value
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_list.add_child(label)
	return label


func _folder() -> void:
	var path := LineEdit.new()
	path.editable = false
	path.text = OS.get_environment("SG_SETUP_APP_ROOT")
	path.tooltip_text = path.text
	_list.add_child(path)


func _button(title: String, callback: Callable, primary: bool = false) -> Button:
	var button := Button.new()
	button.text = title
	button.pressed.connect(callback)
	_look.style_action(button, primary)
	_list.add_child(button)
	return button


func _show_removal() -> void:
	_home.hide()
	_review.show()
	_back.grab_focus()


func _keep() -> void:
	_review.hide()
	_home.show()
	_uninstall.grab_focus()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		if _review.visible:
			_keep()
		else:
			action_requested.emit(0)


func shortcut_result(ok: bool) -> void:
	_shortcut.disabled = ok
	_shortcut.text = "Desktop shortcut ready" if ok else "Couldn’t create shortcut · Check Desktop and retry"
