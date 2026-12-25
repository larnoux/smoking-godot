# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived rules: Smokin' Guns v1.1, code/game/ai_dmq3.c BotCheckReload and
# BotCheckAttack, ai_main.c BotInputToUserCommand, bg_pmove.c PM_WeaponAction.
## How a source bot works a pistol pair (akimbos), shared by the bot policies. The first
## pistol (`weapon`, the left hand) fires on BUTTON_ATTACK, the second (`weapon2`, the right
## hand) on BUTTON_ALT_ATTACK, and a hand reloads only while its own fire button is held with
## BUTTON_RELOAD (bg_pmove.c PM_WeaponAction).
## Deviation: the source reads the gun in hand as `ammo[weapon]`, which for an identical pair
## is the second pistol's count. Every rule here reads each pistol's own rounds, and a pair
## holds reload until both pistols are full.
extends RefCounted


static func empty(observation: RefCounted) -> bool:
	return int(observation.ammo_loaded) == 0 and int(observation.alternate_loaded) == 0


## BotCheckReload sets BFL_RELOAD and BFL_RELOAD2 together: nothing left in either
## pistol and bullets remain. This starts a pair's reload.
static func wants_reload(observation: RefCounted) -> bool:
	return empty(observation) and int(observation.ammo_reserve) > 0


## Whether a reload sequence already under way still has work to do: one pistol is
## empty and there are bullets for it. The source stops at the first full pistol; the
## port carries on, so a fight never leaves one hand empty. The caller remembers that a
## sequence is under way; this is the ammunition half.
static func wants_refill(observation: RefCounted) -> bool:
	if int(observation.ammo_reserve) <= 0:
		return false
	return int(observation.ammo_loaded) == 0 or int(observation.alternate_loaded) == 0


## BotCheckReload's calm clause (`ammo[weapon] != clipAmmo` with bullets left and
## nobody about) runs once per hand, and each call decides that hand on its own
## pistol's rounds. Only the hands that clause names get their fire button, so a
## pair tops up whichever pistol is short. Returns whether anything was pressed.
## The caller owns the calm test. One clip size covers both hands: every pistol that
## can be paired takes six rounds.
static func press_top_up(observation: RefCounted, command: RefCounted) -> bool:
	var capacity: int = int(observation.ammo_capacity)
	if capacity <= 0 or int(observation.ammo_reserve) <= 0:
		return false
	var pressed: bool = false
	if int(observation.ammo_loaded) < capacity:
		command.primary_held = true
		pressed = true
	if int(observation.alternate_loaded) < capacity:
		command.alternate_held = true
		pressed = true
	command.reload_held = command.reload_held or pressed
	return pressed


## BotCheckAttack chooses BFL_ATTACK2 while the first pistol is busy or empty.
static func fires_alternate(observation: RefCounted) -> bool:
	return not bool(observation.primary_ready) or int(observation.ammo_loaded) == 0


## Reload with the fire buttons of the hands that have nothing left (BotInputToUserCommand's
## BUTTON_RELOAD | BUTTON_ATTACK / BUTTON_ALT_ATTACK). Naming a hand that has rounds would
## start its reload and lower the empty one out of reach (DualPistolState reloads one hand
## at a time), so the pair could top the wrong pistol up for ever.
static func press_reload(observation: RefCounted, command: RefCounted) -> void:
	command.reload_held = true
	if int(observation.ammo_loaded) == 0:
		command.primary_held = true
	if int(observation.alternate_loaded) == 0:
		command.alternate_held = true


## One trigger press on the hand BotCheckAttack picks.
static func press_fire(observation: RefCounted, command: RefCounted) -> void:
	if fires_alternate(observation):
		command.alternate_held = true
	else:
		command.primary_held = true
