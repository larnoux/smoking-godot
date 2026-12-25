extends RefCounted
## Legacy-shaped participant weapon facade. Selection and advancement stay LoadoutState-owned.

## Property names per state script, cached: `get_property_list` rebuilds its dictionaries on
## every call, and is per-script because no weapon state overrides `_get_property_list`.
static var _property_names: Dictionary = {}

var loadout: RefCounted

var loaded: int:
	get: return _int_property("loaded")
	set(value): _set_property("loaded", value)
var reserve: int:
	get: return _int_property("reserve")
	set(value):
		if loadout != null: loadout.set_selected_reserve(value)
var reloading: bool:
	get: return _bool_property("reloading")
var cooldown_ms: int:
	get: return _int_property("cooldown_ms")
	set(value): _set_property("cooldown_ms", value)
var shots_fired: int:
	get: return _int_property("shots_fired")
var previous_primary: bool:
	get: return _latch("primary")
	set(value): _set_latch("primary", value)
var previous_alternate: bool:
	get: return _latch("alternate")
	set(value): _set_latch("alternate", value)

const _PRIMARY_LATCH_NAMES: Array[String] = ["previous_primary", "_previous_primary"]
const _ALTERNATE_LATCH_NAMES: Array[String] = ["previous_alternate", "_previous_alternate"]

func _init(injected_loadout: RefCounted) -> void:
	loadout = injected_loadout

func reset() -> void:
	loadout.reset()

func step(elapsed_ms: int, primary: bool, alternate: bool, reload_held: bool) -> Array[Dictionary]:
	return loadout.step(elapsed_ms, primary, alternate, reload_held)

func get_reload_progress() -> float:
	var state: RefCounted = _state()
	return float(state.get_reload_progress()) if state != null and state.has_method("get_reload_progress") else 0.0

func clear_input_latches() -> void:
	_set_latch("primary", false)
	_set_latch("alternate", false)

func _state() -> RefCounted:
	return loadout.selected_state() if loadout != null else null

func _int_property(name: String) -> int:
	var state: RefCounted = _state()
	return int(state.get(name)) if _has_property(state, name) else 0

func _bool_property(name: String) -> bool:
	var state: RefCounted = _state()
	return bool(state.get(name)) if _has_property(state, name) else false

func _set_property(name: String, value: Variant) -> void:
	var state: RefCounted = _state()
	if _has_property(state, name): state.set(name, value)

func _latch(kind: String) -> bool:
	var state: RefCounted = _state()
	for name: String in _latch_names(kind):
		if _has_property(state, name): return bool(state.get(name))
	return false

func _set_latch(kind: String, value: bool) -> void:
	var state: RefCounted = _state()
	for name: String in _latch_names(kind):
		if _has_property(state, name): state.set(name, value)

func _latch_names(kind: String) -> Array[String]:
	if kind == "primary": return _PRIMARY_LATCH_NAMES
	if kind == "alternate": return _ALTERNATE_LATCH_NAMES
	return ["previous_" + kind, "_previous_" + kind]

func _has_property(state: RefCounted, name: String) -> bool:
	if state == null: return false
	var script: Variant = state.get_script()
	if script == null: return _walks_property_list(state, name)
	var known: Variant = _property_names.get(script)
	if known == null:
		var names: Dictionary = {}
		for property: Dictionary in state.get_property_list():
			names[str(property.get("name", ""))] = true
		_property_names[script] = names
		known = names
	return (known as Dictionary).has(name)

## An object with no script has no per-script list to share, so it is asked directly.
func _walks_property_list(state: RefCounted, name: String) -> bool:
	for property: Dictionary in state.get_property_list():
		if str(property.get("name", "")) == name: return true
	return false
