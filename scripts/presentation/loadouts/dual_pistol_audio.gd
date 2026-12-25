# SPDX-License-Identifier: GPL-2.0-or-later
extends Node
## Two audio channels, one per pistol hand. The host dispatches each accepted event exactly
## once, synchronously in the command step; this rejects wrong identities but deduplicates nothing.
const WeaponAudio = preload("res://scripts/presentation/weapons/playtest_weapon_audio.gd")
const WeaponCatalogue = preload("res://scripts/adapters/weapons/weapon_catalogue.gd")
var _consumers: Dictionary = {}
var _instances: Dictionary = {}
var _weapons: Dictionary = {}
var _dispatched: int = 0
var _last: Dictionary = {}


func _ready() -> void:
	for hand: String in ["left", "right"]:
		var consumer := WeaponAudio.new()
		consumer.name = hand.capitalize() + "PistolAudio"
		add_child(consumer)
		_consumers[hand] = consumer


func select_pair(left_id: String, right_id: String, left_instance: String, right_instance: String) -> bool:
	var left := _canonical(left_id)
	var right := _canonical(right_id)
	if _consumers.size() != 2 or left.is_empty() or right.is_empty() or left_instance.is_empty() or right_instance.is_empty() or left_instance == right_instance:
		return false
	# On a switch the old pair's equips stop; its shots and reloads ring out.
	_leave_hands()
	_instances = {"left": left_instance, "right": right_instance}
	_weapons = {"left": left, "right": right}
	_consumers.left.select_weapon(left)
	_consumers.right.select_weapon(right)
	# One equip cue per selection: stop only the right equip, before the next audio frame.
	_consumers.right.stop_equip()
	return true


func present_event(event: Dictionary) -> Dictionary:
	var hand := str(event.get("hand", ""))
	if not _instances.has(hand) or str(event.get("instance_id", "")) != str(_instances[hand]) or str(event.get("weapon_id", "")) != str(_weapons[hand]):
		return {"accepted": false, "reason": "unmatched_physical_hand"}
	var kind := str(event.get("kind", ""))
	# PM_ReloadStart withholds the reload sound until the opposite hand is down; the
	# domain marks that boundary with `reload_animation_started`.
	if kind == "reload_started" and bool(event.get("animation_suppressed", false)):
		return {"accepted": false, "reason": "reload_audio_delayed"}
	var semantic: Dictionary = event.duplicate(true)
	if kind == "reload_animation_started":
		semantic.kind = "reload_started"
	elif kind not in ["shot", "reload_started", "reload_inserted", "dry_fire"]:
		return {"accepted": false, "reason": "non_applicable"}
	var result: Dictionary = _consumers[hand].present_event(semantic)
	result.hand = hand
	result.instance_id = str(_instances[hand])
	result.weapon_id = str(_weapons[hand])
	if bool(result.get("player_attached", false)):
		_dispatched += 1
	_last = result.duplicate(true)
	return result


func reset_audio() -> void:
	for consumer: Node in _consumers.values():
		consumer.reset_audio()
	_dispatched = 0
	_last = {}


## Unlike a reset, shots and reloads already sounding ring out.
func clear_pair() -> void:
	_leave_hands()
	_instances.clear()
	_weapons.clear()


func _leave_hands() -> void:
	for consumer: Node in _consumers.values():
		consumer.leave_weapon()


func get_diagnostics() -> Dictionary:
	var hands: Dictionary = {}
	for hand: String in _consumers:
		hands[hand] = _consumers[hand].get_diagnostics()
	return {"instances": _instances.duplicate(), "weapons": _weapons.duplicate(), "hands": hands,
		"dispatched": _dispatched, "last": _last.duplicate(true)}


func _exit_tree() -> void:
	reset_audio()


## Source id of an `akimbo` pistol named by either id; "" for anything else.
func _canonical(id: String) -> String:
	var entry: Variant = WeaponCatalogue.entry_for(id)
	return str(entry.id) if entry != null and bool(entry.akimbo) else ""
