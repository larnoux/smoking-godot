# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived Winchester spread profile: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/g_weapon.c:1940-1985.
extends RefCounted
## FireWeapon's spread for the Winchester 1866. `profile` picks one of the source's two
## gametype branches (`spread_profile.gd`, set in `config/spread.cfg`).

const SpreadProfile = preload("res://scripts/domain/weapons/spread_profile.gd")
const WEAPON_ID: String = "wp_winchester66"
const TABLE_SPREAD: float = 250.0

static func spread_for(moving_input: bool, crouch_input: bool, profile: int = SpreadProfile.PROFILE_DEATHMATCH) -> float:
	var spread := TABLE_SPREAD
	if moving_input:
		spread *= 1.4
	if crouch_input:
		spread *= 0.65
	return spread * SpreadProfile.spread_factor(profile, WEAPON_ID, false)
