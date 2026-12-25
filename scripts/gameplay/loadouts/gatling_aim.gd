# EXPERIMENTAL — for owner review
# The only place the mounted-Gatling shot aim is decided; arsenal_combat.gd only asks it.
# Original aim is the source's: Bullet_Fire from CalcMuzzlePointOrigin, the gunner's eye,
# along their view clamped to GATLING_UP/DOWN (g_weapon.c:1940-2050; bg_pmove.c:3515-3537).
# Port addition: with F7 on, the boxed-aim lead is added to the view and the pitch limit
# applies to the sum. Free and Dynamic aim fire from the bottom barrel's muzzle (from the
# gun's recorded origin and the shot's aim, never a drawn model) along the head's axis,
# with the carried guns' guard against a muzzle past cover.
extends RefCounted

const GatlingMount = preload("res://scripts/domain/weapons/gatling_mount_rules.gd")
const Command = preload("res://scripts/domain/participants/participant_command.gd")

## The held gun's recorded origin; a command is one tick's, so it never goes stale.
const GUN_ORIGIN_META := &"gatling_gun_origin"


static func applies(ballistics: String, shot_query: Object) -> bool:
	return ballistics == "mounted" and shot_query != null and shot_query.has_method("cast_vanilla_from_actor")


static func fires_from_barrel(command: RefCounted) -> bool:
	var mode_value: Variant = command.get("aim_mode") if command != null else null
	return mode_value != null and (int(mode_value) == Command.AIM_V2 or int(mode_value) == Command.AIM_DYNAMIC)


static func aim_for(command: RefCounted) -> Vector2:
	var lead := Vector2.ZERO
	var lead_value: Variant = command.get("gun_lead")
	var mode_value: Variant = command.get("aim_mode")
	if mode_value != null and int(mode_value) == Command.AIM_V2 and lead_value is Vector2:
		lead = lead_value
	elif mode_value != null and int(mode_value) == Command.AIM_DYNAMIC and lead_value is Vector2:
		# Dynamic aim is free aim at the Gatling, inside free aim's box: the mounted gun
		# has no stock to lag and no lab pose.
		lead = Vector2(clampf((lead_value as Vector2).x, -Command.MAX_GUN_LEAD_YAW, Command.MAX_GUN_LEAD_YAW),
			clampf((lead_value as Vector2).y, -Command.MAX_GUN_LEAD_PITCH, Command.MAX_GUN_LEAD_PITCH))
	return GatlingMount.shot_aim(Vector2(command.aim_yaw, command.aim_pitch), lead)


static func hold_at(command: RefCounted, gun_origin: Vector3) -> void:
	command.set_meta(GUN_ORIGIN_META, gun_origin)


## Vector3.INF when the shot leaves the eye: Original aim, or no gun held this tick.
static func barrel_origin(command: RefCounted, aim: Vector2) -> Vector3:
	if not fires_from_barrel(command) or not command.has_meta(GUN_ORIGIN_META):
		return Vector3.INF
	var gun_origin: Vector3 = command.get_meta(GUN_ORIGIN_META)
	return GatlingMount.muzzle_origin(gun_origin, aim)


## A muzzle the eye cannot reach past cover fires nothing (as `weapon_bore_query.gd`). A
## query without `cast_from_muzzle`, or a command no gun held, leaves the eye.
static func cast(shot_query: Object, actor: CharacterBody3D, aim: Vector2, offset: Vector2, command: RefCounted = null) -> Dictionary:
	var muzzle: Vector3 = barrel_origin(command, aim) if command != null else Vector3.INF
	if muzzle.is_finite() and shot_query.has_method("cast_from_muzzle"):
		return shot_query.call("cast_from_muzzle", actor, muzzle, aim, offset, Vector2(command.aim_yaw, command.aim_pitch))
	return shot_query.call("cast_vanilla_from_actor", actor, aim, offset)
