# SPDX-License-Identifier: GPL-2.0-or-later
## weaponTime blocks firing during the switch (bg_pmove.c:2612, :2665-2668). Only
## PM_FinishWeaponChange installs the new weapon after lowering (bg_pmove.c:2708-2711).
extends RefCounted

## Nothing is running; the drawn gun is whatever the authority says.
const PHASE_NONE: String = ""
## The gun in hand is playing its own WP_ANIM_DROP.
const PHASE_LOWERING: String = "lowering"
## The drop ran out with no gun named. The original never sits here; a client that guessed
## a change before its server answered can, and shows empty hands while it waits.
const PHASE_LOWERED: String = "lowered"
## The new gun is playing its own WP_ANIM_CHANGE.
const PHASE_RAISING: String = "raising"

## Handed back by `advance` and `aim_at` so the caller knows what to draw.
const EVENT_NONE: String = ""
## The drop has run out with nothing to raise: the hands are empty.
const EVENT_LOWERED: String = "lowered"
## `drawn_weapon` has just become the new gun; build its view and start CHANGE.
const EVENT_RAISED: String = "raised"
## The raise has run out: the gun is ready and the change is over.
const EVENT_READY: String = "ready"

var phase: String = PHASE_NONE
## The old gun for the whole drop, the new one from the raise on.
var drawn_weapon: String = ""
## The gun to raise once the drop has run out, "" while it is still unknown.
var target_weapon: String = ""
## Milliseconds left in the running clip, and that clip's whole length.
var remaining_ms: int = 0
var clip_ms: int = 0
## Milliseconds spent in PHASE_LOWERED with nothing named to raise.
var waited_ms: int = 0

var _change_ms: int = 0


func running() -> bool:
	return phase != PHASE_NONE


## `drop_ms` is the weapon's own WP_ANIM_DROP. With none (a spent stick, bg_pmove.c:2000-2004)
## lowering finishes at once, so a gun already named comes straight up.
func begin(from_weapon: String, drop_ms: int) -> String:
	phase = PHASE_LOWERING
	drawn_weapon = from_weapon
	target_weapon = ""
	_change_ms = 0
	waited_ms = 0
	remaining_ms = maxi(0, drop_ms)
	clip_ms = remaining_ms
	if remaining_ms > 0:
		return EVENT_NONE
	return _finish_lowering()


## `change_ms` is the gun's own WP_ANIM_CHANGE. Called on the keypress when the gun is known,
## or later when the authority names it; raising starts at once if the drop has run out.
func aim_at(weapon: String, change_ms: int) -> String:
	if weapon.is_empty() or not running():
		return EVENT_NONE
	target_weapon = weapon
	_change_ms = maxi(0, change_ms)
	if phase == PHASE_LOWERED:
		return _finish_lowering()
	return EVENT_NONE


func advance(elapsed_ms: int) -> String:
	var elapsed: int = maxi(0, elapsed_ms)
	match phase:
		PHASE_LOWERING:
			remaining_ms -= elapsed
			if remaining_ms > 0:
				return EVENT_NONE
			remaining_ms = 0
			return _finish_lowering()
		PHASE_LOWERED:
			waited_ms += elapsed
			return EVENT_NONE
		PHASE_RAISING:
			remaining_ms -= elapsed
			if remaining_ms > 0:
				return EVENT_NONE
			remaining_ms = 0
			phase = PHASE_NONE
			return EVENT_READY
	return EVENT_NONE


## 0 to 1 through the running clip; 0 at rest.
func progress() -> float:
	if not running():
		return 0.0
	if clip_ms <= 0:
		return 1.0
	return clampf(float(clip_ms - remaining_ms) / float(clip_ms), 0.0, 1.0)


func clear() -> void:
	phase = PHASE_NONE
	drawn_weapon = ""
	target_weapon = ""
	remaining_ms = 0
	clip_ms = 0
	waited_ms = 0
	_change_ms = 0


func _finish_lowering() -> String:
	if target_weapon.is_empty():
		phase = PHASE_LOWERED
		remaining_ms = 0
		clip_ms = 0
		return EVENT_LOWERED
	drawn_weapon = target_weapon
	target_weapon = ""
	waited_ms = 0
	remaining_ms = _change_ms
	clip_ms = _change_ms
	if remaining_ms <= 0:
		phase = PHASE_NONE
		return EVENT_RAISED
	phase = PHASE_RAISING
	return EVENT_RAISED


## The original writes `oldbuttons` every move, even while `weaponTime` forbids the action.
## Without it a held button reads as a fresh press when the raise ends, and a pistol, which
## fires on an edge (bg_pmove.c:2785-2799), goes off. Call after stepping with inputs suppressed.
static func hold_input_latches(state: Object, primary: bool, alternate: bool) -> void:
	if state == null:
		return
	_hold_latch(state, "primary", primary)
	_hold_latch(state, "alternate", alternate)


static func _hold_latch(state: Object, kind: String, value: bool) -> void:
	# The states name the latch either way round.
	for name: String in ["previous_" + kind, "_previous_" + kind]:
		if state.get(name) != null:
			state.set(name, value)
			return
