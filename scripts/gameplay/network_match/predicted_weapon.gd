# SPDX-License-Identifier: GPL-2.0-or-later
## Replay PM_Weapon locally (cg_predict.c:1175) without predicting bullets (cg_unlagged.c:41-48).
## Wait for the server on Gatlings, death and weapon changes.
extends RefCounted

const LoadoutState = preload("res://scripts/domain/loadouts/loadout_state.gd")
const ArsenalCatalogue = preload("res://scripts/adapters/loadouts/arsenal_catalogue.gd")
const WeaponSwitch = preload("res://scripts/domain/weapons/weapon_switch_animation.gd")
const DualState = preload("res://scripts/domain/loadouts/dual_pistol_state.gd")

## A guessed change waits this long for the server to name the gun before predicting with
## whatever is really held; the presenter's copy of the clock waits the same.
const SWITCH_ANSWER_WAIT_MS: int = 1500

const GATLING: String = "gatling"

## Off is `--no-predict-weapon`: the client at the server's pace.
var enabled: bool = true

## Only the selected weapon's state is written; the rest stay at catalogue defaults.
var _loadout: RefCounted = null
var _selected: String = ""
var _instance_id: String = ""
var _seeded: bool = false
var _dual: bool = false
var _mounted: bool = false
var _alive: bool = true
var _catalogue_error: bool = false
## The clock refuses the trigger; `_switch_target` is the guess the server has yet to confirm.
var _switch := WeaponSwitch.new()
var _switch_target: String = ""
var _switch_waited_ms: int = 0
## The link's allowance after the two clips: the server began the change only when the
## request landed. Capped so a bad reading cannot hold the trigger shut.
var _switch_link_ms: int = 0
## Source weapon id -> {drop_ms, change_ms}, the session's own table.
var _switch_clips: Dictionary = {}
## `PMF_RESPAWNED` (`g_client.c:2264`, `bg_pmove.c:2971-2974`), a round trip after the server's.
var _respawn_locked: bool = false
var _life_started: bool = false
## Kept so a new life starts from a fresh copy.
var _recipes: Array[Dictionary] = []
## The single gun's copy, set aside while `_loadout` holds a pair.
var _single: RefCounted = null
var _pair_capacity: Dictionary = {}
## The server works a reload this copy never started: its events are drawn until it is over.
var _pair_held: bool = false
## How long the right magazine or the reload has differed; -1 while they agree.
var _pair_doubt_ms: int = -1
## Instance id -> highest shot number seen. The aim runtime refuses a kick numbered below it.
var _shots: Dictionary = {}
var _primary_down: bool = false
var _alternate_down: bool = false


func _init() -> void:
	var recipes: Array[Dictionary] = ArsenalCatalogue.recipes()
	if recipes.is_empty():
		_catalogue_error = true
		return
	_recipes = recipes
	_loadout = LoadoutState.new(recipes)
	_switch_clips = ArsenalCatalogue.switch_clips(recipes)


func predicts() -> bool:
	return _runs() and not switching()


## Everything but the change of gun.
func _runs() -> bool:
	return enabled and _seeded and _alive and not _pair_held and not _mounted and _selected != GATLING and _loadout != null


## The drop and raise still running, or a guess the server has not confirmed: the server
## would refuse a shot for this command.
func switching() -> bool:
	return _switch.running() or not _switch_target.is_empty() or _switch_link_ms > 0


## The keypress. `to_weapon` is "" when the choice was by physical instance and this client
## cannot name it; the raise then waits for the server to say.
func begin_switch(to_weapon: String, link_ms: int = 0) -> void:
	if _loadout == null or _selected.is_empty():
		return
	_switch_target = to_weapon
	_switch_waited_ms = 0
	_switch_link_ms = clampi(link_ms, 0, SWITCH_ANSWER_WAIT_MS)
	if _switch.phase == WeaponSwitch.PHASE_LOWERING:
		# The drop is redirected, not restarted, as the source does with a later `pm->cmd.weapon`.
		_switch.aim_at(to_weapon, _clip_ms(to_weapon, "change_ms"))
		return
	_switch.begin(_selected, _clip_ms(_selected, "drop_ms"))
	_switch.aim_at(to_weapon, _clip_ms(to_weapon, "change_ms"))


## For a change the server charges no clip for: a pair whose left gun is already in hand.
func wait_out_link(link_ms: int) -> void:
	_switch_link_ms = clampi(link_ms, 0, SWITCH_ANSWER_WAIT_MS)


## The server refused the choice: the gun really in hand answers the trigger at once.
func cancel_switch() -> void:
	_switch.clear()
	_switch_target = ""
	_switch_waited_ms = 0
	_switch_link_ms = 0


func switch_state() -> Dictionary:
	if not switching():
		return {}
	return {
		"phase": str(_switch.phase),
		"drawn_weapon": str(_switch.drawn_weapon),
		"target_weapon": str(_switch.target_weapon),
		"remaining_ms": int(_switch.remaining_ms),
		"link_ms": _switch_link_ms,
		"awaiting": _switch_target,
	}


func _clip_ms(weapon: String, field: String) -> int:
	var clips: Variant = _switch_clips.get(_loadout.traits.source_id(weapon) if _loadout != null else "", {})
	if not (clips is Dictionary):
		return 0
	return maxi(0, int((clips as Dictionary).get(field, 0)))


## `weaponTime`'s count-down, before the command reaches the gun (`bg_pmove.c:3041`). A guess
## the server never answered is given up rather than holding the trigger shut for good.
func _advance_switch(elapsed_ms: int) -> void:
	var elapsed: int = maxi(0, elapsed_ms)
	if _switch.running():
		_switch.advance(elapsed)
		if _switch.phase == WeaponSwitch.PHASE_LOWERED and _switch.waited_ms >= SWITCH_ANSWER_WAIT_MS:
			_switch.clear()
	elif _switch_link_ms > 0:
		# The link allowance runs only once both clips are done.
		_switch_link_ms = maxi(0, _switch_link_ms - elapsed)
	if _switch_target.is_empty():
		return
	_switch_waited_ms += elapsed
	if _switch_waited_ms >= SWITCH_ANSWER_WAIT_MS and not _switch.running():
		_switch_target = ""
		_switch_waited_ms = 0


func instance_id() -> String:
	return _instance_id


func selected_weapon() -> String:
	return _selected


## A gun that merely fired needs no seed: its load is the prediction's until the server disagrees.
func needs_seed(inventory: Dictionary) -> bool:
	if inventory.is_empty() or _loadout == null:
		return false
	if not _seeded:
		return true
	if str(inventory.get("selected_weapon", "")) != _selected:
		return true
	if str(inventory.get("selected_instance_id", "")) != _instance_id:
		return true
	if bool(inventory.get("dual_wield", false)) != _dual or bool(inventory.get("mounted", false)) != _mounted:
		return true
	if _dual:
		var dual: Dictionary = inventory.get("dual", {})
		if str((dual.get(DualState.HAND_RIGHT, {}) as Dictionary).get("instance_id", "")) != _pair().right_instance_id:
			return true
		if _pair_held and not _pair_busy(dual):
			return true
	return bool(inventory.get("alive", true)) != _alive


## Puts the copy in the hands and load of the server's `LoadoutState.snapshot()`. The gun's
## timer is not carried: an owner state is a round trip old, so its `cooldown_ms` would refuse
## a shot the server takes.
func adopt(inventory: Dictionary, loaded: int, reserve: int, reloading: bool) -> void:
	if _loadout == null or inventory.is_empty():
		return
	_alive = bool(inventory.get("alive", true))
	if _alive and not _life_started:
		# The first account of a new life; a later correction must not raise the lock again.
		_life_started = true
		_respawn_locked = true
		# `ClientSpawn` memsets `weaponTime`; the lock would not run the last life's clock out.
		_single = null
		_shots.clear()
		if not _recipes.is_empty():
			_loadout = LoadoutState.new(_recipes)
			_selected = ""
	elif not _alive:
		_life_started = false
		_respawn_locked = false
	_dual = bool(inventory.get("dual_wield", false))
	_pair_held = false
	_pair_doubt_ms = -1
	if not _dual:
		_put_pair_away()
	_mounted = bool(inventory.get("mounted", false))
	var selected: String = str(inventory.get("selected_weapon", ""))
	_instance_id = str(inventory.get("selected_instance_id", ""))
	if selected.is_empty():
		_seeded = false
		return
	if _dual:
		if not _equip_pair(inventory.get("dual", {}), reloading):
			_seeded = false
			_selected = ""
			return
	elif selected != _selected and not _loadout.select_weapon(selected):
		# Not in the default kit, or the switch is blocked: predict nothing, not the wrong gun.
		_seeded = false
		_selected = ""
		return
	_selected = selected
	if not _switch_target.is_empty() and selected == _switch_target:
		# Confirmed; only the drop and the raise are left to run out.
		_switch_target = ""
		_switch_waited_ms = 0
	if _switch.running() and _switch.phase != WeaponSwitch.PHASE_RAISING and selected != _switch.target_weapon:
		# `PM_FinishWeaponChange` raises whatever `pm->cmd.weapon` says when the drop ends.
		_switch.aim_at(selected, _clip_ms(selected, "change_ms"))
	if _dual:
		_seeded = true
		return
	var state: RefCounted = _loadout.selected_state()
	if state == null:
		_seeded = false
		return
	state.shots_fired = maxi(int(state.shots_fired), int(_shots.get(_instance_id, 0)))
	state.loaded = maxi(0, loaded)
	state.reserve = maxi(0, reserve)
	if not reloading and bool(state.reloading):
		# Ended now, so the drawn clip does not run past the ammunition; `cancel_reload`,
		# because a Winchester's staged phase and a Sharps' scope live past these fields.
		state.cancel_reload()
	_loadout.set_scope_carried(bool(inventory.get("scope_carried", false)))
	_seeded = true


func holds_pair() -> bool:
	return _dual and _seeded


func pair_snapshot() -> Dictionary:
	return _pair().snapshot() if holds_pair() else {}


func right_loaded() -> int:
	return int(_pair().right_state.loaded) if holds_pair() else -1


func note_server_event(event: Dictionary) -> void:
	_note_shot(event)
	var id: String = str(event.get("instance_id", ""))
	if not _seeded or id.is_empty() or str(event.get("kind", "")) != "shot":
		return
	var hand: String = str(event.get("hand", ""))
	var state: RefCounted = null
	if not _dual:
		state = _loadout.selected_state() if id == _instance_id else null
	elif hand in DualState.HANDS and _pair().instance_id_for_hand(hand) == id:
		state = _pair().state_for_hand(hand)
	if state != null:
		state.shots_fired = maxi(int(state.shots_fired), int(event.get("shot_id", 0)))


## `entries[0]` is the acknowledged command. Its difference is added to all predicted since, as a
## replay would run both clocks twice; what may lag behind it counts only after `patience_ms`.
func correct_pair(entries: Array[Dictionary], inventory: Dictionary, loaded_then: int, reserve_then: int, reloading_then: bool, patience_ms: int) -> bool:
	if not holds_pair() or entries.is_empty():
		return false
	var answered: Dictionary = entries[0]
	var hands: Dictionary = inventory.get("dual", {})
	var right_change: int = int((hands.get(DualState.HAND_RIGHT, {}) as Dictionary).get("loaded", 0)) - int(answered.get("right_loaded", 0))
	var reload_differs: bool = bool(answered.reloading) != reloading_then
	if not reload_differs and right_change == 0:
		_pair_doubt_ms = -1
	elif _pair_doubt_ms < 0:
		_pair_doubt_ms = 0
	var settled: bool = _pair_doubt_ms >= patience_ms
	if reload_differs and not settled:
		return false
	if settled:
		_pair_doubt_ms = -1
	else:
		right_change = 0
	if reload_differs and reloading_then:
		_pair_held = true
		return true
	var left_change: int = loaded_then - int(answered.loaded)
	var reserve_change: int = reserve_then - int(answered.reserve)
	if not reload_differs and left_change == 0 and right_change == 0 and reserve_change == 0:
		return false
	var pair: DualState = _pair()
	if reload_differs and pair.reloading:
		_cancel_pair_reload(pair)
	pair.left_state.loaded = clampi(int(pair.left_state.loaded) + left_change, 0, int(_pair_capacity[DualState.HAND_LEFT]))
	pair.right_state.loaded = clampi(int(pair.right_state.loaded) + right_change, 0, int(_pair_capacity[DualState.HAND_RIGHT]))
	_loadout.set_selected_reserve(int(pair.reserve) + reserve_change)
	for entry: Dictionary in entries:
		if int(entry.loaded) < 0:
			continue
		entry.loaded = maxi(0, int(entry.loaded) + left_change)
		entry.reserve = maxi(0, int(entry.reserve) + reserve_change)
		entry["right_loaded"] = maxi(0, int(entry.get("right_loaded", 0)) + right_change)
		if reload_differs:
			entry.reloading = false
	return true


func _pair() -> DualState:
	return _loadout.selected_state() as DualState


static func _pair_busy(dual: Dictionary) -> bool:
	return bool(dual.get("reloading", false)) or not str(dual.get("raising_hand", "")).is_empty()


func _equip_pair(dual: Dictionary, reloading: bool) -> bool:
	var rows: Dictionary = {}
	for hand: String in DualState.HANDS:
		rows[hand] = dual.get(hand, {})
		if str((rows[hand] as Dictionary).get("instance_id", "")).is_empty():
			return false
	var left_type: String = str(rows.left.get("id", ""))
	var right_type: String = str(rows.right.get("id", ""))
	var fresh := LoadoutState.new(_recipes)
	var right_copy: String = right_type + ":1"
	if left_type == right_type:
		right_copy = right_type + ":2"
		if not fresh.grant_pistol_instance(right_type, right_copy, 0):
			return false
	if not fresh.equip_pistols(left_type + ":1", right_copy):
		return false
	if _single == null:
		_single = _loadout
	_loadout = fresh
	_pair_capacity = {
		DualState.HAND_LEFT: int(fresh.weapon_state(left_type).loaded),
		DualState.HAND_RIGHT: int(fresh.weapon_state(right_type).loaded),
	}
	var pair: DualState = _pair()
	pair.left_instance_id = str(rows.left.instance_id)
	pair.right_instance_id = str(rows.right.instance_id)
	for hand: String in DualState.HANDS:
		var state: RefCounted = pair.state_for_hand(hand)
		state.loaded = maxi(0, int(rows[hand].get("loaded", 0)))
		state.shots_fired = int(_shots.get(pair.instance_id_for_hand(hand), 0))
		# Carried, unlike a single gun's: a pair can be taken up with no clip to wait out.
		state.cooldown_ms = maxi(0, int(rows[hand].get("cooldown_ms", 0)))
	fresh.set_selected_reserve(int(dual.get("reserve", 0)))
	WeaponSwitch.hold_input_latches(pair, _primary_down, _alternate_down)
	_pair_held = reloading or _pair_busy(dual)
	return true


func _put_pair_away() -> void:
	if _single == null:
		return
	_loadout = _single
	_single = null
	_selected = str(_loadout.selected_weapon)


## `cancel_actions` forgets the buttons and both timers; only the reload's own timer is over.
func _cancel_pair_reload(pair: DualState) -> void:
	var primary: bool = pair.previous_primary
	var alternate: bool = pair.previous_alternate
	var other: RefCounted = pair.right_state if str(pair.snapshot().reload_hand) == DualState.HAND_LEFT else pair.left_state
	var other_cooldown: int = int(other.cooldown_ms)
	pair.cancel_actions()
	other.cooldown_ms = other_cooldown
	WeaponSwitch.hold_input_latches(pair, primary, alternate)


func _note_shot(event: Dictionary) -> void:
	if str(event.get("kind", "")) == "shot":
		var id: String = str(event.get("instance_id", ""))
		_shots[id] = maxi(int(_shots.get(id, 0)), int(event.get("shot_id", 0)))


## The shot was refused, or one this copy refused was taken; the caller adopts and counts it.
func disagrees_with(loaded: int, reserve: int, reloading: bool) -> bool:
	var state: RefCounted = _loadout.selected_state() if _loadout != null else null
	if state == null or not _seeded:
		return false
	return int(state.loaded) != loaded or int(state.reserve) != reserve or bool(state.reloading) != reloading


## `silent` is a correction's replay of unacknowledged commands, whose cosmetics already played.
func step(elapsed_ms: int, command: RefCounted, silent: bool = false) -> Array[Dictionary]:
	var none: Array[Dictionary] = []
	_primary_down = bool(command.primary_held)
	_alternate_down = bool(command.alternate_held)
	if _pair_doubt_ms >= 0:
		_pair_doubt_ms += maxi(0, elapsed_ms)
	# PmoveSingle's clear runs before `PM_Weapon` (`bg_pmove.c:3868-3872`, `:4023`): the
	# command that lets go is already unlocked. Replaying it is harmless; the flag only falls.
	if _respawn_locked and _alive and not bool(command.primary_held) and not bool(command.holdable_held):
		_respawn_locked = false
	if not silent and not _respawn_locked:
		# Not on a replay: `adopt` does not rewind the switch clock, so counting the time again
		# would end the refusal early. Under the lock `PM_Weapon` never reaches the count-down.
		_advance_switch(elapsed_ms)
	if not _runs():
		return none
	if _respawn_locked:
		# `PM_Weapon` returns at once (`bg_pmove.c:2971-2974`); the session still records the buttons.
		_loadout.set_holdable_held(false)
		WeaponSwitch.hold_input_latches(_loadout.selected_state(), bool(command.primary_held), bool(command.alternate_held))
		return none
	_loadout.set_holdable_held(bool(command.holdable_held))
	if switching():
		# The clocks go on and the buttons are recorded, nothing more (`bg_pmove.c:2612`). In a
		# pair's link allowance the server may already take the press, so it runs here undrawn.
		var taken: bool = _dual and not _switch.running()
		_loadout.step(maxi(0, elapsed_ms), taken and _primary_down, taken and _alternate_down, taken and bool(command.reload_held))
		WeaponSwitch.hold_input_latches(_loadout.selected_state(), bool(command.primary_held), bool(command.alternate_held))
		return none
	var events: Array[Dictionary] = _loadout.step(
		elapsed_ms, bool(command.primary_held), bool(command.alternate_held), bool(command.reload_held)
	)
	if silent:
		return none
	# This copy holds the catalogue's first instance; name the one the owner really holds.
	for event: Dictionary in events:
		if not _dual and not _instance_id.is_empty():
			event["instance_id"] = _instance_id
		_note_shot(event)
	return events


func loaded() -> int:
	var state: RefCounted = _loadout.selected_state() if _loadout != null else null
	return int(state.loaded) if state != null else 0


func reserve() -> int:
	var state: RefCounted = _loadout.selected_state() if _loadout != null else null
	return int(state.reserve) if state != null else 0


func reloading() -> bool:
	var state: RefCounted = _loadout.selected_state() if _loadout != null else null
	return state != null and bool(state.reloading)


func reload_progress() -> float:
	var state: RefCounted = _loadout.selected_state() if _loadout != null else null
	if state == null or not state.has_method("get_reload_progress"):
		return 0.0
	return float(state.get_reload_progress())


func reload_phase() -> String:
	var state: RefCounted = _loadout.selected_state() if _loadout != null else null
	if state == null or not state.has_method("get_reload_phase"):
		return ""
	return str(state.get_reload_phase())


## Ends a life; the next starts from the server's own account.
func forget() -> void:
	_seeded = false
	_instance_id = ""
	_life_started = false
	_respawn_locked = false
	_dual = false
	_pair_held = false
	_pair_doubt_ms = -1
	_put_pair_away()
	_selected = ""
	_shots.clear()
	cancel_switch()


func respawn_locked() -> bool:
	return _respawn_locked
