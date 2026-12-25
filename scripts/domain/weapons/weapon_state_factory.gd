extends RefCounted
## The one map from a registry `state_kind` to its state class. Every kind here must be in
## `WeaponRegistry.STATE_KINDS`, and every class extends `weapon_state_contract.gd`.

const RemingtonState = preload("res://scripts/domain/weapons/remington_state.gd")
const WinchesterState = preload("res://scripts/domain/weapons/winchester_state.gd")
const PeacemakerState = preload("res://scripts/domain/weapons/peacemaker_state.gd")
const RegisteredFirearmState = preload("res://scripts/domain/weapons/registered_firearm_state.gd")
const ThrowableWeaponState = preload("res://scripts/domain/weapons/throwable_weapon_state.gd")
const GatlingState = preload("res://scripts/domain/weapons/gatling_state.gd")


## An unknown kind answers null. The Remington and Winchester ignore `recipe`.
static func build(kind: String, recipe: Dictionary) -> RefCounted:
	match kind:
		"remington":
			return RemingtonState.new()
		"winchester":
			return WinchesterState.new()
		"peacemaker":
			return PeacemakerState.new(recipe)
		"registered_firearm":
			return RegisteredFirearmState.new(recipe)
		"throwable":
			return ThrowableWeaponState.new(recipe)
		"gatling":
			return GatlingState.new(recipe)
	push_error("WeaponStateFactory: unknown state kind '%s'" % kind)
	assert(false, "Unknown weapon state kind: %s" % kind)
	return null
