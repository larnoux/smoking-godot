# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived adaptation: Smokin' Guns v1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# g_weapon.c FireWeapon and Bullet_Fire. Copyright (C) 1999-2005 Id Software, Inc.;
# Copyright (C) 2000-2003 Iron Claw Interactive; Copyright (C) 2005-2012 Smokin' Guns.
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY. See the preserved licence and
# unresolved provenance in docs/PROVENANCE.md.
extends RefCounted
## FireWeapon's spread for the Remington 1858, outside the intro window. Random draws
## are arguments, for replay. `profile` picks one of the source's two gametype branches
## (`spread_profile.gd`, set in `config/spread.cfg`).

const SpreadProfile = preload("res://scripts/domain/weapons/spread_profile.gd")
const SCALE: float = 1.0 / 32.0
const FORWARD_DISTANCE: float = 131072.0 * SCALE
const WEAPON_ID: String = "wp_rem58"
const TABLE_SPREAD: float = 300.0

static func spread_for(moving_input: bool, crouch_input: bool, alternate: bool, profile: int = SpreadProfile.PROFILE_DEATHMATCH) -> float:
	var spread: float = TABLE_SPREAD
	if moving_input:
		spread *= 1.4
	if crouch_input:
		spread *= 0.65
	# Source firing clears WEAPON_JUMPING before movestate is published: never pass
	# the body's airborne status here.
	spread *= SpreadProfile.spread_factor(profile, WEAPON_ID, false)
	if alternate:
		spread *= 3.0
	return spread

static func offset_for(spread: float, angle_draw: float, vertical_draw: float, horizontal_draw: float) -> Vector2:
	var angle: float = angle_draw * TAU
	return Vector2(cos(angle) * horizontal_draw, sin(angle) * vertical_draw) * spread * 16.0 * SCALE

static func aim_basis(aim: Vector2) -> Basis:
	return Basis(Vector3.UP, aim.x) * Basis(Vector3.RIGHT, aim.y)
