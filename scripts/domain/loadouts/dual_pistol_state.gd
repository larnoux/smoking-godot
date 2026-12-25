# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived composition: Smokin' Guns v1.1, commit
# 633725a6276cf2ab1be878d37fde0c953e79668a. Relevant source paths are
# code/game/bg_pmove.c PM_ReloadStart/PM_ReloadEnd/PM_WeaponAction and the
# weapon-change guard at 3272-3276. Original weapon rules remain in the
# injected pistol states; this class owns only two-hand composition.
class_name DualPistolState
extends RefCounted

const HAND_LEFT := "left"
const HAND_RIGHT := "right"
const HANDS: Array[String] = [HAND_LEFT, HAND_RIGHT]
const WeaponTraits = preload("res://scripts/domain/weapons/weapon_traits.gd")
const FIRING_EVENT_KINDS: Array[String] = ["shot", "dry_fire"]

var left_state: RefCounted
var right_state: RefCounted
var left_id: String = ""
var right_id: String = ""
var left_instance_id: String = "pistol_instance_1"
var right_instance_id: String = "pistol_instance_2"
var validation_error: String = ""

# RMB drives the right pistol's normal-fire latch, never its alternate (fanning) latch.
var shots_fired: int:
	get:
		return int(left_state.shots_fired) + int(right_state.shots_fired) if is_valid() else 0
var previous_primary: bool:
	get:
		return _primary_latch(left_state)
	set(value):
		_set_primary_latch(left_state, value)
var previous_alternate: bool:
	get:
		return _primary_latch(right_state)
	set(value):
		_set_primary_latch(right_state, value)


func _primary_latch(state: RefCounted) -> bool:
	if state == null:
		return false
	for name: String in ["previous_primary", "_previous_primary"]:
		if _has_property(state, name):
			return bool(state.get(name))
	return false


func _set_primary_latch(state: RefCounted, value: bool) -> void:
	if state == null:
		return
	for name: String in ["previous_primary", "_previous_primary"]:
		if _has_property(state, name):
			state.set(name, value)

var loaded: int:
	get:
		return int(left_state.loaded) if is_valid() else 0
	set(value):
		if is_valid():
			left_state.loaded = maxi(0, value)

var reserve: int:
	get:
		return _shared_reserve
	set(value):
		set_shared_reserve(value)

var reloading: bool:
	get:
		return not _reload_hand.is_empty()

var cooldown_ms: int:
	get:
		if not is_valid():
			return 0
		return maxi(
			maxi(int(left_state.cooldown_ms), int(right_state.cooldown_ms)),
			maxi(_lower_remaining_ms, _raise_remaining_ms)
		)

var _left_recipe: Dictionary = {}
var _right_recipe: Dictionary = {}
var _initial_shared_reserve: int = 0
var _shared_reserve: int = 0
var _reload_hand: String = ""
var _reload_phase: String = ""
var _lowering_hand: String = ""
var _lower_remaining_ms: int = 0
var _raise_hand: String = ""
var _raise_remaining_ms: int = 0
var _firing_locks := {HAND_LEFT: false, HAND_RIGHT: false}


func _init(
		in_left_state: RefCounted,
		in_right_state: RefCounted,
		in_left_id: String,
		in_right_id: String,
		in_left_recipe: Dictionary,
		in_right_recipe: Dictionary,
		initial_shared_reserve: int
) -> void:
	left_state = in_left_state
	right_state = in_right_state
	left_id = in_left_id
	right_id = in_right_id
	_left_recipe = in_left_recipe.duplicate(true)
	_right_recipe = in_right_recipe.duplicate(true)
	validation_error = _validate(initial_shared_reserve)
	if not validation_error.is_empty():
		return
	_initial_shared_reserve = initial_shared_reserve
	_shared_reserve = initial_shared_reserve
	_sync_reserve_to_hands()


func is_valid() -> bool:
	return validation_error.is_empty() and left_state != null and right_state != null


func set_shared_reserve(value: int) -> bool:
	if not is_valid() or value < 0:
		return false
	_shared_reserve = value
	_sync_reserve_to_hands()
	return true


func state_for_hand(hand: String) -> RefCounted:
	if hand == HAND_LEFT:
		return left_state
	if hand == HAND_RIGHT:
		return right_state
	return null


func id_for_hand(hand: String) -> String:
	if hand == HAND_LEFT:
		return left_id
	if hand == HAND_RIGHT:
		return right_id
	return ""


func instance_id_for_hand(hand: String) -> String:
	if hand == HAND_LEFT:
		return left_instance_id
	if hand == HAND_RIGHT:
		return right_instance_id
	return ""


func select_instance_as_left(instance_id: String) -> bool:
	if not is_valid():
		return false
	if instance_id == left_instance_id:
		return true
	if instance_id != right_instance_id:
		return false
	return swap_hands()


func swap_hands() -> bool:
	if not is_valid() or reloading or not _raise_hand.is_empty() or not switch_block_reason().is_empty():
		return false
	var old_left_state := left_state
	left_state = right_state
	right_state = old_left_state
	var old_left_id := left_id
	left_id = right_id
	right_id = old_left_id
	var old_left_recipe := _left_recipe
	_left_recipe = _right_recipe
	_right_recipe = old_left_recipe
	var old_left_instance_id := left_instance_id
	left_instance_id = right_instance_id
	right_instance_id = old_left_instance_id
	var old_left_lock: bool = bool(_firing_locks[HAND_LEFT])
	_firing_locks[HAND_LEFT] = bool(_firing_locks[HAND_RIGHT])
	_firing_locks[HAND_RIGHT] = old_left_lock
	_sync_reserve_to_hands()
	return true


func step(elapsed_ms: int, primary: bool, alternate: bool, reload_held: bool) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	if not is_valid() or elapsed_ms < 0:
		return events

	_advance_raise(elapsed_ms, events)
	if not _reload_hand.is_empty():
		_advance_reload(elapsed_ms, primary, alternate, reload_held, events)
		return events

	var left_input: bool = primary and _raise_hand != HAND_LEFT
	var right_input: bool = alternate and _raise_hand != HAND_RIGHT
	var left_reload: bool = reload_held and left_input
	var right_reload: bool = reload_held and right_input
	var left_events := _step_hand(HAND_LEFT, elapsed_ms, left_input, left_reload)
	_append_hand_events(events, HAND_LEFT, left_events)
	if _started_reload(left_events):
		_begin_dual_reload(HAND_LEFT, events)
		_step_hand(HAND_RIGHT, elapsed_ms, false, false)
		return events

	var right_events := _step_hand(HAND_RIGHT, elapsed_ms, right_input, right_reload)
	_append_hand_events(events, HAND_RIGHT, right_events)
	if _started_reload(right_events):
		_begin_dual_reload(HAND_RIGHT, events)
	return events


func fire_block_reason(hand: String) -> String:
	if not is_valid():
		return "invalid"
	if hand not in HANDS:
		return "unknown_hand"
	if not _reload_hand.is_empty():
		return "reloading" if hand == _reload_hand else "suppressed"
	if hand == _raise_hand and _raise_remaining_ms > 0:
		return "raising"
	var state := state_for_hand(hand)
	if _firing_lock_active(hand, state):
		return "firing"
	if int(state.cooldown_ms) > 0:
		return "cooldown"
	return ""


func switch_block_reason() -> String:
	if not is_valid():
		return "invalid"
	var left_firing := _firing_lock_active(HAND_LEFT, left_state)
	var right_firing := _firing_lock_active(HAND_RIGHT, right_state)
	if left_firing and right_firing:
		return "both_firing"
	if left_firing:
		return "left_firing"
	if right_firing:
		return "right_firing"
	return ""


func get_reload_progress() -> float:
	if _reload_hand.is_empty() or _reload_phase == "lowering_opposite":
		return 0.0
	var state := state_for_hand(_reload_hand)
	return float(state.get_reload_progress()) if state != null and state.has_method("get_reload_progress") else 0.0


func get_reload_phase() -> String:
	if not _reload_hand.is_empty():
		if _reload_phase == "lowering_opposite":
			return _reload_phase
		var state := state_for_hand(_reload_hand)
		var base_phase := str(state.get_reload_phase()) if state != null and state.has_method("get_reload_phase") else ""
		return base_phase if not base_phase.is_empty() else "reloading"
	if not _raise_hand.is_empty():
		return "raising_opposite"
	return ""


func cancel_actions() -> void:
	if not is_valid():
		return
	_cancel_state_actions(left_state)
	_cancel_state_actions(right_state)
	_reload_hand = ""
	_reload_phase = ""
	_lowering_hand = ""
	_lower_remaining_ms = 0
	_raise_hand = ""
	_raise_remaining_ms = 0
	_firing_locks[HAND_LEFT] = false
	_firing_locks[HAND_RIGHT] = false
	_sync_reserve_to_hands()


func on_death() -> void:
	cancel_actions()


func reset() -> void:
	if not is_valid():
		return
	left_state.reset()
	right_state.reset()
	_shared_reserve = _initial_shared_reserve
	_reload_hand = ""
	_reload_phase = ""
	_lowering_hand = ""
	_lower_remaining_ms = 0
	_raise_hand = ""
	_raise_remaining_ms = 0
	_firing_locks[HAND_LEFT] = false
	_firing_locks[HAND_RIGHT] = false
	_sync_reserve_to_hands()


func snapshot() -> Dictionary:
	return {
		"valid": is_valid(),
		"validation_error": validation_error,
		"dual_wield": true,
		"loaded": loaded,
		"reserve": reserve,
		"reloading": reloading,
		"reload_hand": _reload_hand,
		"reload_phase": get_reload_phase(),
		"reload_progress": get_reload_progress(),
		"lowering_hand": _lowering_hand,
		"lower_remaining_ms": _lower_remaining_ms,
		"raising_hand": _raise_hand,
		"raise_remaining_ms": _raise_remaining_ms,
		"cooldown_ms": cooldown_ms,
		"switch_block_reason": switch_block_reason(),
		"left": _hand_snapshot(HAND_LEFT),
		"right": _hand_snapshot(HAND_RIGHT),
	}


func _validate(initial_shared_reserve: int) -> String:
	if left_state == null or right_state == null:
		return "Both pistol states are required"
	if left_state == right_state:
		return "Dual wield requires two distinct physical state instances"
	if initial_shared_reserve < 0:
		return "Shared reserve cannot be negative"
	var left_error := _validate_hand(left_state, left_id, _left_recipe, HAND_LEFT)
	if not left_error.is_empty():
		return left_error
	return _validate_hand(right_state, right_id, _right_recipe, HAND_RIGHT)


func _validate_hand(state: RefCounted, range_id: String, recipe: Dictionary, hand: String) -> String:
	var row: Variant = recipe.get(WeaponTraits.ROW_KEY, null)
	if not (row is Dictionary) or (row as Dictionary).is_empty():
		return "%s hand recipe carries no weapon registry row" % hand
	if str((row as Dictionary).get("short_id", "")) != range_id:
		return "%s hand recipe does not match %s" % [hand, range_id]
	if not bool((row as Dictionary).get("akimbo", false)):
		return "%s hand has unsupported pistol id: %s" % [hand, range_id]
	if str(recipe.get("gameplay", {}).get("type", "")) != "WPS_PISTOL":
		return "%s hand recipe is not a pistol" % hand
	var animations: Variant = recipe.get("animations")
	if not animations is Dictionary:
		return "%s hand recipe has no animation table" % hand
	for animation_name: String in ["DROP", "CHANGE"]:
		var animation: Variant = animations.get(animation_name)
		if not animation is Dictionary or not animation.has("duration_ms") or int(animation.duration_ms) <= 0:
			return "%s hand recipe lacks a positive %s duration" % [hand, animation_name]
	for property_name: String in ["loaded", "reserve", "reloading", "cooldown_ms", "shots_fired"]:
		if not _has_property(state, property_name):
			return "%s hand state lacks %s" % [hand, property_name]
	for method_name: String in ["step", "reset", "get_reload_progress"]:
		if not state.has_method(method_name):
			return "%s hand state lacks %s()" % [hand, method_name]
	return ""


func _has_property(state: RefCounted, property_name: String) -> bool:
	for property: Dictionary in state.get_property_list():
		if str(property.get("name", "")) == property_name:
			return true
	return false


func _step_hand(hand: String, elapsed_ms: int, physical_fire: bool, reload_for_hand: bool) -> Array[Dictionary]:
	var state := state_for_hand(hand)
	state.reserve = _shared_reserve
	var raw_events: Array[Dictionary] = state.step(elapsed_ms, physical_fire, false, reload_for_hand)
	_shared_reserve = maxi(0, int(state.reserve))
	_sync_reserve_to_hands()
	return raw_events


func _append_hand_events(output: Array[Dictionary], hand: String, raw_events: Array[Dictionary]) -> void:
	for raw_event: Dictionary in raw_events:
		var event := raw_event.duplicate(true)
		event["hand"] = hand
		event["instance_id"] = instance_id_for_hand(hand)
		event["weapon_id"] = source_id_for_hand(hand)
		event["selected_weapon"] = id_for_hand(hand)
		event["dual_wield"] = true
		event["input"] = "primary" if hand == HAND_LEFT else "alternate"
		if str(event.get("kind", "")) in FIRING_EVENT_KINDS:
			event["alternate"] = false
			event["normal_fire"] = true
			_firing_locks[hand] = true
		elif str(event.get("kind", "")) == "reload_started":
			_firing_locks[hand] = false
		output.append(event)


func _started_reload(events: Array[Dictionary]) -> bool:
	for event: Dictionary in events:
		if str(event.get("kind", "")) == "reload_started":
			return true
	return false


func _begin_dual_reload(hand: String, events: Array[Dictionary]) -> void:
	_reload_hand = hand
	_reload_phase = "lowering_opposite"
	_lowering_hand = _opposite(hand)
	_raise_hand = ""
	_raise_remaining_ms = 0
	_lower_remaining_ms = _animation_duration(_recipe_for_hand(_lowering_hand), "DROP")
	for event: Dictionary in events:
		if str(event.get("kind", "")) == "reload_started" and str(event.get("hand", "")) == hand:
			event["animation_suppressed"] = _lower_remaining_ms > 0
			event["reload_animation_delayed"] = _lower_remaining_ms > 0
			event["opposite_hand"] = _lowering_hand
			event["opposite_animation"] = "DROP"
			event["opposite_duration_ms"] = _lower_remaining_ms
	events.append(_composition_event("hand_lowering", _lowering_hand, {
		"reload_hand": hand,
		"animation": "DROP",
		"duration_ms": _lower_remaining_ms,
		"suppressed": true,
	}))
	if _lower_remaining_ms == 0:
		_finish_lowering(events)


func _advance_reload(elapsed_ms: int, primary: bool, alternate: bool, reload_held: bool, events: Array[Dictionary]) -> void:
	var remaining_ms := elapsed_ms
	if _reload_phase == "lowering_opposite":
		var lower_step := mini(remaining_ms, _lower_remaining_ms)
		_lower_remaining_ms -= lower_step
		remaining_ms -= lower_step
		# The other hand's firing time still runs while it lowers; the reload timer waits
		# until the source's delayed reload animation begins.
		_step_hand(_opposite(_reload_hand), elapsed_ms, false, false)
		if _lower_remaining_ms > 0:
			return
		_finish_lowering(events)
	else:
		_step_hand(_opposite(_reload_hand), elapsed_ms, false, false)

	var reload_hand := _reload_hand
	var matching_fire := primary if reload_hand == HAND_LEFT else alternate
	var raw_events := _step_hand(reload_hand, remaining_ms, matching_fire, reload_held and matching_fire)
	_append_hand_events(events, reload_hand, raw_events)
	if _completed_reload(raw_events):
		_finish_dual_reload(reload_hand, events)


func _finish_lowering(events: Array[Dictionary]) -> void:
	events.append(_composition_event("hand_lowered", _lowering_hand, {
		"reload_hand": _reload_hand,
		"suppressed": true,
	}))
	events.append(_composition_event("reload_animation_started", _reload_hand, {
		"animation": "RELOAD",
		"duration_ms": int(state_for_hand(_reload_hand).cooldown_ms),
	}))
	_lowering_hand = ""
	_lower_remaining_ms = 0
	_reload_phase = "reloading"


func _completed_reload(events: Array[Dictionary]) -> bool:
	for event: Dictionary in events:
		if str(event.get("kind", "")) == "reload_completed":
			return true
	return false


func _finish_dual_reload(reload_hand: String, events: Array[Dictionary]) -> void:
	_raise_hand = _opposite(reload_hand)
	_raise_remaining_ms = _animation_duration(_recipe_for_hand(_raise_hand), "CHANGE")
	_reload_hand = ""
	_reload_phase = ""
	events.append(_composition_event("hand_raising", _raise_hand, {
		"reload_hand": reload_hand,
		"animation": "CHANGE",
		"duration_ms": _raise_remaining_ms,
		"suppressed": _raise_remaining_ms > 0,
	}))
	if _raise_remaining_ms == 0:
		events.append(_composition_event("hand_ready", _raise_hand, {}))
		_raise_hand = ""


func _advance_raise(elapsed_ms: int, events: Array[Dictionary]) -> void:
	if _raise_hand.is_empty():
		return
	_raise_remaining_ms = maxi(0, _raise_remaining_ms - elapsed_ms)
	if _raise_remaining_ms == 0:
		events.append(_composition_event("hand_ready", _raise_hand, {}))
		_raise_hand = ""


func _cancel_state_actions(state: RefCounted) -> void:
	var saved_loaded := int(state.loaded)
	var saved_shots := int(state.shots_fired)
	state.reset()
	state.loaded = saved_loaded
	state.shots_fired = saved_shots
	state.reserve = _shared_reserve


func _sync_reserve_to_hands() -> void:
	if left_state != null:
		left_state.reserve = _shared_reserve
	if right_state != null:
		right_state.reserve = _shared_reserve


func _firing_lock_active(hand: String, state: RefCounted) -> bool:
	return bool(_firing_locks.get(hand, false)) and int(state.cooldown_ms) > 0


func _hand_snapshot(hand: String) -> Dictionary:
	var state := state_for_hand(hand)
	if state == null:
		return {}
	var action_reason := fire_block_reason(hand)
	return {
		"hand": hand,
		"instance_id": instance_id_for_hand(hand),
		"id": id_for_hand(hand),
		"weapon_id": source_id_for_hand(hand),
		"loaded": int(state.loaded),
		"reserve": _shared_reserve,
		"reloading": bool(state.reloading),
		"cooldown_ms": int(state.cooldown_ms),
		"action_state": action_reason if not action_reason.is_empty() else "ready",
	}


func _composition_event(kind: String, hand: String, extra: Dictionary) -> Dictionary:
	var event := {
		"kind": kind,
		"hand": hand,
		"instance_id": instance_id_for_hand(hand),
		"weapon_id": source_id_for_hand(hand),
		"selected_weapon": id_for_hand(hand),
		"dual_wield": true,
	}
	event.merge(extra, true)
	return event


func _recipe_for_hand(hand: String) -> Dictionary:
	return _left_recipe if hand == HAND_LEFT else _right_recipe


## The `wp_*` id of the pistol in `hand`; "" when its registry row names another id.
func source_id_for_hand(hand: String) -> String:
	if hand != HAND_LEFT and hand != HAND_RIGHT:
		return ""
	var recipe: Dictionary = _recipe_for_hand(hand)
	var row: Variant = recipe.get(WeaponTraits.ROW_KEY, null)
	if not (row is Dictionary) or str((row as Dictionary).get("short_id", "")) != id_for_hand(hand):
		return ""
	return str(recipe.get("id", ""))


func _animation_duration(recipe: Dictionary, animation: String) -> int:
	return maxi(0, int(recipe.get("animations", {}).get(animation, {}).get("duration_ms", 0)))


func _opposite(hand: String) -> String:
	return HAND_RIGHT if hand == HAND_LEFT else HAND_LEFT
