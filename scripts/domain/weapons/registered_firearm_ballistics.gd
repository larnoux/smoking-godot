# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived adaptation: Smokin' Guns v1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/game/g_weapon.c:587-639, 1179-1305, 1940-1980, 2038-2066.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## FireWeapon selects spread by mode and rules by registry data. Looking through a Sharps
## scope differs from merely fitting it, which worsens aim (g_weapon.c:2053-2058).
## Build via ArsenalCatalogue.recipes() or missing rows fall back to default traits.

const SpreadProfile = preload("res://scripts/domain/weapons/spread_profile.gd")
const WeaponTraits = preload("res://scripts/domain/weapons/weapon_traits.gd")
const SCALE: float = 1.0 / 32.0
const OFFSET_SCALE: float = 16.0 * SCALE
## No rule here reads these; `bot_weapon_class.gd` and the tests do. They must equal the
## registry's "pellets" rows and its "bullet" plus "pellets" rows.
const SHOTGUN_IDS: PackedStringArray = ["wp_remington_gauge", "wp_sawedoff", "wp_winch97"]
const ROUTINE_IDS: PackedStringArray = [
	"wp_rem58", "wp_schofield", "wp_peacemaker", "wp_winchester66", "wp_lightning",
	"wp_sharps", "wp_remington_gauge", "wp_sawedoff", "wp_winch97",
]


## Whether this helper resolves the weapon's shot: a bullet or a pellet pattern.
static func supports(recipe: Dictionary) -> bool:
	return _ballistics(recipe) in ["bullet", "pellets"]


static func pellet_count(recipe: Dictionary, alternate: bool) -> int:
	var count := int(_gameplay(recipe).get("count", 0))
	if _is_shotgun(recipe):
		return count * (2 if alternate else 1)
	return 1


static func damage_for(recipe: Dictionary, profile: int = SpreadProfile.PROFILE_DEATHMATCH) -> float:
	## Location damage and falloff are applied elsewhere.
	return float(_gameplay(recipe).get("damage", 0.0)) * SpreadProfile.damage_factor_for(profile, _duel_penalty(recipe))


static func spread_for(recipe: Dictionary, moving: bool, crouch: bool, alternate: bool, scoped: bool = false, scope_fitted: bool = false, profile: int = SpreadProfile.PROFILE_DEATHMATCH) -> float:
	var spread := float(_gameplay(recipe).get("spread", 0.0))
	# FireWeapon calculates these values, but weapon_supershotgun_fire ignores its
	# local `spread` and ShotgunPattern rereads the raw weapon-table spread.
	if _is_shotgun(recipe):
		return spread
	if moving:
		spread *= 1.4
	if crouch:
		spread *= 0.65
	# MS_JUMP's x5 cannot be reached by a shot: firing sets weaponstate to
	# WEAPON_FIRING in pmove, and g_active.c only marks MS_JUMP while it is
	# WEAPON_JUMPING, which is read after pmove has run.
	spread *= SpreadProfile.spread_factor_for(profile, _duel_penalty(recipe), false)
	# FireWeapon's WP_SHARPS case: through the glass twice as accurate, with the eye
	# off it half as accurate.
	if bool(WeaponTraits.rules_row(recipe).get("scope", false)):
		if scoped:
			spread *= 0.5
		elif scope_fitted:
			spread *= 2.0
	# FireWeapon's WP_PEACEMAKER/WP_REM58/WP_SCHOFIELD case (g_weapon.c:2060-2066), which
	# are the table's WPS_PISTOL guns: the alternate fans at three times the spread.
	if str(_gameplay(recipe).get("type", "")) == "WPS_PISTOL" and alternate:
		spread *= 3.0
	return spread


static func offset_for(recipe: Dictionary, effective_spread: float, angle_draw: float, first_draw: float, second_draw: float, pellet_index: int = 0, total_pellets: int = 1) -> Vector2:
	## Transverse (right, up) offset in port units. Bullet_Fire: angle_draw is random() in
	## [0,1), first_draw the vertical and second_draw the horizontal crandom(). Shotguns
	## (g_newShotgunPattern 1): angle_draw is the blast's one Q_random angle shift, the other
	## two this pellet's Q_random draws; call once per pellet, index zero-based.
	if _is_shotgun(recipe):
		return _new_shotgun_offset(effective_spread, angle_draw, first_draw, second_draw, pellet_index, total_pellets)
	var angle := angle_draw * TAU
	return Vector2(cos(angle) * second_draw, sin(angle) * first_draw) * effective_spread * OFFSET_SCALE


static func _new_shotgun_offset(spread: float, angle_draw: float, radial_draw: float, cell_draw: float, pellet_index: int, total_pellets: int) -> Vector2:
	if pellet_index < 0 or pellet_index >= total_pellets or total_pellets <= 0:
		return Vector2.ZERO
	var pellets_per_circle := 6
	var extra_center := 0
	if total_pellets == 14 or total_pellets == 28:
		pellets_per_circle = 7
	elif total_pellets == 6:
		pellets_per_circle = 5
		extra_center = 1
	# C integer division in the source chooses whole rings here.
	var max_circle := float(floori(float(total_pellets) / float(pellets_per_circle)))
	if max_circle < 1.0:
		max_circle = 1.0
	var extra_circle := float(extra_center) / float(pellets_per_circle)
	if extra_center > 0:
		max_circle += extra_circle
	var i := pellet_index - extra_center
	var current_circle := 0.0
	var current_pellets := pellets_per_circle
	var current_cell := 0.0
	if extra_center > 0 and i < 0:
		current_pellets = extra_center
		current_cell = i
	else:
		if extra_center > 0:
			current_circle = extra_circle + float(floori(float(i) / float(pellets_per_circle)))
		else:
			current_circle = float(floori(float(i) / float(pellets_per_circle)))
		current_cell = float(i) - current_circle * float(current_pellets)
	var current_shift := angle_draw * TAU + current_circle * PI / float(current_pellets)
	var distance := (current_circle + radial_draw) / max_circle * spread * OFFSET_SCALE * 1.45
	var angle := current_shift + (current_cell + cell_draw) * TAU / float(current_pellets)
	return Vector2(sin(angle), cos(angle)) * distance


static func _is_shotgun(recipe: Dictionary) -> bool:
	return _ballistics(recipe) == "pellets"


## The registry `ballistics` the recipe carries, "" for a recipe without its row.
static func _ballistics(recipe: Dictionary) -> String:
	return str(WeaponTraits.rules_row(recipe).get("ballistics", ""))


## The registry `duel_penalty` the recipe carries; "spread", every weapon's but one, without a row.
static func _duel_penalty(recipe: Dictionary) -> String:
	return str(WeaponTraits.rules_row(recipe).get("duel_penalty", "spread"))


static func _gameplay(recipe: Dictionary) -> Dictionary:
	return recipe.get("gameplay", {})
