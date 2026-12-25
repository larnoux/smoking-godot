# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Rebinding a key removes its previous action. Persist only overrides so added controls
## get their defaults. Lean defaults come from config/lean.cfg.

signal changed

const Catalogue = preload("res://scripts/domain/input/control_catalogue.gd")
const KeyBindingCodec = preload("res://scripts/adapters/input/key_binding_codec.gd")
const LeanSettingsLoader = preload("res://scripts/adapters/movement/lean_settings_loader.gd")
const BrowserPage = preload("res://scripts/adapters/browser/browser_page.gd")
const BrowserKeys = preload("res://scripts/adapters/browser/browser_keys.gd")
const DEFAULT_PATH := "user://controls.cfg"
const FILE_VERSION := 1
const SLOTS := Catalogue.SLOTS
const META := "meta"
const BINDINGS := "bindings"
const OPTIONS := "options"

const MOUSE_BUTTONS: Dictionary = {
	"left": MOUSE_BUTTON_LEFT, "right": MOUSE_BUTTON_RIGHT, "middle": MOUSE_BUTTON_MIDDLE,
	"x1": MOUSE_BUTTON_XBUTTON1, "x2": MOUSE_BUTTON_XBUTTON2,
}
const WHEEL_BUTTONS: Dictionary = {
	"up": MOUSE_BUTTON_WHEEL_UP, "down": MOUSE_BUTTON_WHEEL_DOWN,
	"left": MOUSE_BUTTON_WHEEL_LEFT, "right": MOUSE_BUTTON_WHEEL_RIGHT,
}
const MOUSE_LABELS: Dictionary = {
	"left": "Mouse left", "right": "Mouse right", "middle": "Mouse middle", "x1": "Mouse 4", "x2": "Mouse 5",
}
const WHEEL_LABELS: Dictionary = {
	"up": "Wheel up", "down": "Wheel down", "left": "Wheel left", "right": "Wheel right",
}

## Tests only: set before the first `shared()`, so the player's own file is never touched.
static var path_override: String = ""

static var _shared: RefCounted = null
## Only these actions are ever changed: `ui_*` and the rest belong to the engine and the menus.
static var _created: Dictionary = {}

var _path: String = DEFAULT_PATH
var _actions: Array[Dictionary] = []
var _action_index: Dictionary = {}
var _options: Array[Dictionary] = []
var _option_index: Dictionary = {}
var _reserved: Dictionary = {}
var _fixed: Array[Dictionary] = []
## id -> Array[String] of SLOTS entries, "" for an empty slot.
var _defaults: Dictionary = {}
var _bindings: Dictionary = {}
var _option_values: Dictionary = {}
var _problems: Array[String] = []


static func shared() -> RefCounted:
	if _shared == null:
		var made: RefCounted = load("res://scripts/adapters/input/control_bindings.gd").new()
		made.call("_load", path_override if not path_override.is_empty() else DEFAULT_PATH)
		_shared = made
		made.call("_install")
	return _shared


static func ensure_installed() -> void:
	shared()


## The defaults in force: the lean keys as `config/lean.cfg` gives them.
func actions() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for action: Dictionary in _actions:
		var row: Dictionary = action.duplicate()
		row["defaults"] = _compact(_defaults[action["id"]] as Array[String])
		rows.append(row)
	return rows


func groups() -> Array[Dictionary]:
	return Catalogue.groups()


## The groups that hold options and no control.
func option_groups() -> Array[Dictionary]:
	return Catalogue.option_groups()


func options() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for option: Dictionary in _options:
		rows.append(option.duplicate())
	return rows


## As a float's readout says it ("1.00x", "140°/s", "Off"); "" for an unknown id or a bool.
func option_text(id: String) -> String:
	var declaration: Dictionary = _option_index.get(id, {})
	if str(declaration.get("type", "")) != "float":
		return ""
	return Catalogue.format_option(declaration, float(_option_values[id]))


## The keys the player cannot change.
func fixed_keys() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for row: Dictionary in _fixed:
		rows.append(row.duplicate())
	return rows


func load_problems() -> Array[String]:
	return _problems.duplicate()


## "" for an empty slot, [] for an unknown id.
func bindings_of(id: String) -> Array[String]:
	var slots: Array[String] = []
	if _bindings.has(id):
		slots.assign(_bindings[id] as Array[String])
	return slots


## Refused (`ok` false, `reason` for the player) for an unknown id or slot, or a malformed or
## reserved binding. Otherwise every other slot holding it is emptied and listed in `displaced`;
## `reason` is "" or why the file could not be written, the binding in force either way.
## An empty `binding` clears the slot.
func set_binding(id: String, slot: int, binding: String) -> Dictionary:
	var displaced: Array = []
	if not _bindings.has(id):
		return {"ok": false, "reason": "There is no control called %s." % id, "displaced": displaced}
	if slot < 0 or slot >= SLOTS:
		return {"ok": false, "reason": "A control has %d slots; there is no slot %d." % [SLOTS, slot], "displaced": displaced}
	if binding.is_empty():
		clear_binding(id, slot)
		return {"ok": true, "reason": "", "displaced": displaced}
	var canonical := canonical_binding(binding)
	if not Catalogue.binding_error(canonical, KeyBindingCodec.is_known_key_name).is_empty():
		return {"ok": false, "reason": "That is not a key or a mouse button the game can bind.", "displaced": displaced}
	var reserved := reserved_reason(canonical)
	if not reserved.is_empty():
		return {"ok": false, "reason": "%s cannot be bound: it %s." % [display_name(canonical), reserved], "displaced": displaced}
	var slots: Array[String] = _bindings[id]
	if slots[slot] == canonical:
		return {"ok": true, "reason": "", "displaced": displaced}
	displaced = _take(canonical, id, slot)
	slots[slot] = canonical
	return {"ok": true, "reason": _commit(), "displaced": displaced}


func clear_binding(id: String, slot: int) -> void:
	if not _bindings.has(id) or slot < 0 or slot >= SLOTS:
		return
	var slots: Array[String] = _bindings[id]
	slots[slot] = ""
	_commit()


## Takes the defaults back from whichever control held them since.
func reset_action(id: String) -> void:
	if not _bindings.has(id):
		return
	var defaults: Array[String] = _defaults[id]
	for slot: int in SLOTS:
		if not defaults[slot].is_empty():
			_take(defaults[slot], id, -1)
	var slots: Array[String] = []
	slots.assign(defaults)
	_bindings[id] = slots
	_commit()


func reset_all() -> void:
	_reset_bindings()
	for option: Dictionary in _options:
		_option_values[option["id"]] = option["default"]
	_commit()


## A key by its physical key, or its key code when it carries none; "" for anything that is
## not a press of a key or button.
func binding_from_event(event: InputEvent) -> String:
	var key := event as InputEventKey
	if key != null:
		if not key.pressed:
			return ""
		var code: Key = key.physical_keycode if key.physical_keycode != KEY_NONE else key.keycode
		if code == KEY_NONE or code == KEY_UNKNOWN:
			return ""
		return "key:" + OS.get_keycode_string(code)
	var button := event as InputEventMouseButton
	if button != null and button.pressed:
		for name: String in MOUSE_BUTTONS:
			if int(MOUSE_BUTTONS[name]) == int(button.button_index):
				return "mouse:" + name
		for name: String in WHEEL_BUTTONS:
			if int(WHEEL_BUTTONS[name]) == int(button.button_index):
				return "wheel:" + name
	return ""


## "" when it may be bound or is empty; else why not, as a sentence's end: "opens the menu".
func reserved_reason(binding: String) -> String:
	if binding.is_empty():
		return ""
	var canonical := canonical_binding(binding)
	if _reserved.has(canonical):
		return str(_reserved[canonical])
	if not Catalogue.binding_error(canonical, KeyBindingCodec.is_known_key_name).is_empty():
		return "is not a key or a mouse button the game can bind"
	return ""


## A key as the player's layout labels that physical key, the US name where the platform
## cannot say.
func display_name(binding: String) -> String:
	if binding.is_empty():
		return "(none)"
	var parts := Catalogue.split(binding)
	if parts.is_empty():
		return binding
	match parts[0]:
		"key":
			var code: Key = OS.find_keycode_from_string(parts[1])
			if code == KEY_NONE:
				return parts[1]
			if BrowserPage.is_here():
				return BrowserKeys.label(code)
			# The headless display server cannot answer, and says so as an engine error.
			if DisplayServer.get_name() != "headless":
				var label: Key = DisplayServer.keyboard_get_label_from_physical(code)
				if label != KEY_NONE:
					return OS.get_keycode_string(label)
			return OS.get_keycode_string(code)
		"mouse":
			return str(MOUSE_LABELS.get(parts[1], binding))
		"wheel":
			return str(WHEEL_LABELS.get(parts[1], binding))
	return binding


## The catalogue's and the file's one spelling: a key by the engine's name (`key:w` is `key:W`),
## a button in lower case. An unreadable one comes back unchanged, for validation to refuse.
static func canonical_binding(binding: String) -> String:
	var parts := Catalogue.split(binding.strip_edges())
	if parts.is_empty():
		return binding
	var kind := parts[0].to_lower()
	if kind == "key":
		var code: Key = OS.find_keycode_from_string(parts[1])
		if code == KEY_NONE or (int(code) & int(KEY_MODIFIER_MASK)) != 0:
			return binding
		return "key:" + OS.get_keycode_string(code)
	return kind + ":" + parts[1].to_lower()


## A key by its physical key code, with key code 0 and no modifiers, so Shift+W still walks
## forward. Every device.
static func event_for(binding: String) -> InputEvent:
	var parts := Catalogue.split(binding)
	if parts.is_empty():
		return null
	match parts[0]:
		"key":
			var code: Key = OS.find_keycode_from_string(parts[1])
			if code == KEY_NONE:
				return null
			var key := InputEventKey.new()
			key.physical_keycode = code
			key.keycode = KEY_NONE
			key.device = -1
			return key
		"mouse", "wheel":
			var table: Dictionary = MOUSE_BUTTONS if parts[0] == "mouse" else WHEEL_BUTTONS
			if not table.has(parts[1]):
				return null
			var button := InputEventMouseButton.new()
			button.button_index = int(table[parts[1]]) as MouseButton
			button.device = -1
			return button
	return null


func option(id: String) -> Variant:
	return _option_values.get(id, null)


## "" when accepted (a float is clamped into range); else why not, and nothing changes. An
## accepted value whose file cannot be written answers why, and is in force anyway.
func set_option(id: String, value: Variant) -> String:
	if not _option_index.has(id):
		return "There is no option called %s." % id
	var declaration: Dictionary = _option_index[id]
	if str(declaration["type"]) == "bool":
		if not (value is bool):
			return "%s is on or off." % str(declaration["label"])
		_option_values[id] = value
	else:
		if value is bool or not (value is int or value is float) or not is_finite(float(value)):
			return "%s is a number." % str(declaration["label"])
		_option_values[id] = clampf(float(value), float(declaration["minimum"]), float(declaration["maximum"]))
	return _commit()


## "" when written, else why not.
func save() -> String:
	var file := ConfigFile.new()
	file.set_value(META, "version", FILE_VERSION)
	for action: Dictionary in _actions:
		var id: String = action["id"]
		if _bindings[id] != _defaults[id]:
			var plain: Array = []
			plain.assign(_bindings[id] as Array[String])
			file.set_value(BINDINGS, id, plain)
	for option: Dictionary in _options:
		var id: String = option["id"]
		if _option_values[id] != option["default"]:
			file.set_value(OPTIONS, id, _option_values[id])
	var error := file.save(_path)
	if error != OK:
		return "Could not save the controls to %s: %s." % [_path, error_string(error)]
	return ""


func _load(path: String) -> void:
	_path = path
	_read_catalogue()
	_reset_bindings()
	for option: Dictionary in _options:
		_option_values[option["id"]] = option["default"]
	if not FileAccess.file_exists(_path):
		# The first run, which is not a problem.
		return
	var file := ConfigFile.new()
	var error := file.load(_path)
	if error != OK:
		_problems.append("%s could not be read (%s); using the default controls" % [_path, error_string(error)])
		return
	var version: Variant = file.get_value(META, "version", null)
	if version is bool or not (version is int or version is float) or int(version) != FILE_VERSION:
		_problems.append("%s is not a version %d controls file (version %s); using the default controls"
			% [_path, FILE_VERSION, str(version)])
		return
	_read_bindings(file)
	_read_options(file)


func _read_catalogue() -> void:
	var text := FileAccess.get_file_as_string(Catalogue.PATH)
	var parsed: Dictionary = Catalogue.parse(text, Catalogue.PATH, KeyBindingCodec.is_known_key_name)
	for problem: String in parsed["errors"] as Array[String]:
		_problems.append(problem)
		push_error(problem)
	_actions = parsed["actions"] as Array[Dictionary]
	_options = parsed["options"] as Array[Dictionary]
	_fixed = parsed["fixed"] as Array[Dictionary]
	for action: Dictionary in _actions:
		_action_index[action["id"]] = action
		var slots: Array[String] = []
		slots.assign(action["defaults"] as Array[String])
		while slots.size() < SLOTS:
			slots.append("")
		_defaults[action["id"]] = slots
	for option: Dictionary in _options:
		_option_index[option["id"]] = option
	for row: Dictionary in parsed["reserved"] as Array[Dictionary]:
		_reserved[row["binding"]] = row["reason"]
	_apply_lean_defaults()


## The key `config/lean.cfg` names becomes the first default, unless it is reserved or another
## control's default: that is reported and the catalogue's default kept.
func _apply_lean_defaults() -> void:
	var lean: RefCounted = LeanSettingsLoader.shared()
	var wanted: Dictionary = {
		"lean_left": int(lean.get("lean_left_key")),
		"lean_right": int(lean.get("lean_right_key")),
	}
	var others: Dictionary = {}
	for id: Variant in _defaults:
		if wanted.has(id):
			continue
		for binding: String in _defaults[id] as Array[String]:
			if not binding.is_empty():
				others[binding] = id
	for id: String in wanted:
		if not _defaults.has(id) or int(wanted[id]) == KEY_NONE:
			continue
		var binding := "key:" + OS.get_keycode_string(int(wanted[id]) as Key)
		if _reserved.has(binding) or others.has(binding):
			_problems.append("config/lean.cfg binds %s to %s, which is %s; the %s default stays %s"
				% [id, binding, "reserved" if _reserved.has(binding) else str(others[binding]) + "'s default",
					id, (_defaults[id] as Array[String])[0]])
			continue
		var slots: Array[String] = _defaults[id]
		slots[0] = binding
	# Two lean keys swapped in the file would leave both on one action's slots otherwise.
	var left: Array[String] = _defaults.get("lean_left", [] as Array[String])
	var right: Array[String] = _defaults.get("lean_right", [] as Array[String])
	if not left.is_empty() and not right.is_empty() and left[0] == right[0]:
		_problems.append("the lean keys are the same key; using the catalogue's defaults for both")
		for action: Dictionary in _actions:
			if wanted.has(action["id"]):
				var slots: Array[String] = _defaults[action["id"]]
				slots.assign(action["defaults"] as Array[String])
				while slots.size() < SLOTS:
					slots.append("")


func _reset_bindings() -> void:
	_bindings.clear()
	for action: Dictionary in _actions:
		var slots: Array[String] = []
		slots.assign(_defaults[action["id"]] as Array[String])
		_bindings[action["id"]] = slots


## The file's bindings over the defaults. A row naming no control, or holding something that is
## not two readable bindings, is reported and that control keeps its defaults. A binding the
## file gives two controls stays on the first in catalogue order. A control the file does not
## name keeps its defaults, less any the file gave to another control.
func _read_bindings(file: ConfigFile) -> void:
	if not file.has_section(BINDINGS):
		return
	var explicit: Dictionary = {}
	for id: String in file.get_section_keys(BINDINGS):
		if not _action_index.has(id):
			_problems.append("%s binds `%s`, which is not a control; ignored" % [_path, id])
			continue
		var slots := _slots_from(file.get_value(BINDINGS, id), id)
		if slots.is_empty():
			continue
		explicit[id] = slots
	var taken: Dictionary = {}
	for action: Dictionary in _actions:
		var id: String = action["id"]
		if not explicit.has(id):
			continue
		var slots: Array[String] = explicit[id]
		for slot: int in SLOTS:
			var binding := slots[slot]
			if binding.is_empty():
				continue
			if taken.has(binding):
				_problems.append("%s binds %s to both %s and %s; it stays on %s"
					% [_path, binding, str(taken[binding]), id, str(taken[binding])])
				slots[slot] = ""
				continue
			taken[binding] = id
	for action: Dictionary in _actions:
		var id: String = action["id"]
		if explicit.has(id):
			_bindings[id] = explicit[id]
			continue
		var slots: Array[String] = _bindings[id]
		for slot: int in SLOTS:
			if taken.has(slots[slot]):
				slots[slot] = ""


## [] after reporting why the value is unusable.
func _slots_from(value: Variant, id: String) -> Array[String]:
	var slots: Array[String] = []
	if not (value is Array) or (value as Array).size() > SLOTS:
		_problems.append("%s: %s is not a list of up to %d bindings; using its defaults" % [_path, id, SLOTS])
		return slots
	for entry: Variant in value as Array:
		if not (entry is String):
			_problems.append("%s: %s holds %s, which is not a binding; using its defaults" % [_path, id, str(entry)])
			slots.clear()
			return slots
		var text: String = entry as String
		if text.is_empty():
			slots.append("")
			continue
		var canonical := canonical_binding(text)
		if not Catalogue.binding_error(canonical, KeyBindingCodec.is_known_key_name).is_empty():
			_problems.append("%s: %s holds `%s`, which is not a key or a button; using its defaults" % [_path, id, text])
			slots.clear()
			return slots
		if _reserved.has(canonical):
			_problems.append("%s: %s holds %s, which is reserved (it %s); using its defaults"
				% [_path, id, canonical, str(_reserved[canonical])])
			slots.clear()
			return slots
		if slots.has(canonical):
			canonical = ""
		slots.append(canonical)
	while slots.size() < SLOTS:
		slots.append("")
	return slots


func _read_options(file: ConfigFile) -> void:
	if not file.has_section(OPTIONS):
		return
	for id: String in file.get_section_keys(OPTIONS):
		if not _option_index.has(id):
			_problems.append("%s sets `%s`, which is not an option; ignored" % [_path, id])
			continue
		var value: Variant = file.get_value(OPTIONS, id)
		var declaration: Dictionary = _option_index[id]
		if str(declaration["type"]) == "bool":
			if value is bool:
				_option_values[id] = value
			else:
				_problems.append("%s: %s is %s, not true or false; using %s" % [_path, id, str(value), str(declaration["default"])])
			continue
		if value is bool or not (value is int or value is float) or not is_finite(float(value)):
			_problems.append("%s: %s is %s, not a number; using %s" % [_path, id, str(value), str(declaration["default"])])
			continue
		var held := clampf(float(value), float(declaration["minimum"]), float(declaration["maximum"]))
		if held != float(value):
			_problems.append("%s: %s is %s, outside %s..%s; using %s"
				% [_path, id, str(value), str(declaration["minimum"]), str(declaration["maximum"]), str(held)])
		_option_values[id] = held


## Empties and answers every slot but (`id`, `slot`) holding `binding`; a `slot` of -1 spares
## all of `id`'s own slots (reset_action).
func _take(binding: String, id: String, slot: int) -> Array:
	var displaced: Array = []
	for action: Dictionary in _actions:
		var other: String = action["id"]
		var slots: Array[String] = _bindings[other]
		for index: int in SLOTS:
			if slots[index] != binding:
				continue
			if other == id and (slot < 0 or index == slot):
				continue
			slots[index] = ""
			displaced.append({"id": other, "slot": index})
	return displaced


func _commit() -> String:
	_install()
	var error := save()
	changed.emit()
	return error


## An action of the same name this script did not add is left alone and reported.
func _install() -> void:
	for action: Dictionary in _actions:
		var name := StringName(str(action["id"]))
		if not InputMap.has_action(name):
			InputMap.add_action(name)
			_created[name] = true
		elif not _created.has(name):
			var problem := "an InputMap action called %s exists already and is not the controls'; left alone" % name
			if not _problems.has(problem):
				_problems.append(problem)
				push_warning(problem)
			continue
		InputMap.action_erase_events(name)
		for binding: String in _bindings[action["id"]] as Array[String]:
			if binding.is_empty():
				continue
			var event := event_for(binding)
			if event != null:
				InputMap.action_add_event(name, event)


func _compact(slots: Array[String]) -> Array[String]:
	var bound: Array[String] = []
	for binding: String in slots:
		if not binding.is_empty():
			bound.append(binding)
	return bound
