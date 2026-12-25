class_name MouseCapture
extends RefCounted
## Owns the OS mouse mode. Hidden runs share the desktop cursor, so they only remember it.

const BrowserPage = preload("res://scripts/adapters/browser/browser_page.gd")
const DevSwitches = preload("res://scripts/adapters/settings/dev_switches.gd")
const VIRTUAL_ENV := DevSwitches.HIDDEN_RUN

static var _virtual_known: bool = false
static var _virtual: bool = false
static var _mode_known: bool = false
static var _mode: Input.MouseMode = Input.MOUSE_MODE_VISIBLE


static func is_virtual() -> bool:
	if not _virtual_known:
		_virtual = DevSwitches.flag(DevSwitches.HIDDEN_RUN)
		_virtual_known = true
	return _virtual


static func remember_only(on: bool) -> void:
	var virtual: bool = on or DevSwitches.flag(DevSwitches.HIDDEN_RUN)
	if virtual == is_virtual():
		return
	set_mode(Input.MOUSE_MODE_VISIBLE)
	_virtual = virtual
	set_mode(Input.MOUSE_MODE_VISIBLE)


static func set_mode(mode: Input.MouseMode) -> void:
	if is_virtual():
		_mode = mode
		_mode_known = true
		return
	# Godot says nothing to a page whose browser already let the mouse go.
	BrowserPage.want_mouse(mode == Input.MOUSE_MODE_CAPTURED)
	Input.mouse_mode = mode


static func get_mode() -> Input.MouseMode:
	if is_virtual():
		if not _mode_known:
			_mode = Input.mouse_mode
			_mode_known = true
		return _mode
	return Input.mouse_mode


static func is_captured() -> bool:
	return get_mode() == Input.MOUSE_MODE_CAPTURED
