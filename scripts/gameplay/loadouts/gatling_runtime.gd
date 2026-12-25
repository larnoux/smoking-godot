# SPDX-License-Identifier: GPL-2.0-or-later
# Moved out of scripts/gameplay/match/match_session.gd (CORE-STRUCT-001 S08c),
# whose notice travels with it:
# Reuses source-derived local-match/BOT orchestration: pinned SG v1.1
# 633725a6276cf2ab1be878d37fde0c953e79668a g_combat.c, g_active.c,
# g_main.c, g_weapon.c and bg_misc.c; existing domain/adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version2 or later, WITHOUT ANY WARRANTY.
## The Gatlings standing in the world and the players working them. It holds no reference to
## the match: the tables it shares are changed only in place, and it keeps no clock and
## draws no random number.
extends RefCounted

const GatlingMount = preload("res://scripts/domain/weapons/gatling_mount_rules.gd")
const GatlingAim = preload("res://scripts/gameplay/loadouts/gatling_aim.gd")
const Controller = preload("res://scripts/adapters/movement/player_body.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")

## In every shot and body mask (7), in no floor or world-only query (1).
const GATLING_LAYER: int = 4

## Participant id -> where their Gatling would stand if they built it now.
var gatling_placements: Dictionary
var gatlings: Dictionary
## Participant id -> the id of the gun they are working.
var _gunner_gun: Dictionary
## Gun id -> [phase, gunner_id, origin] as the peers were last told it.
var _gatling_signatures: Dictionary
var participants: Dictionary
var actors: Dictionary
var _gatling_serial: int = 0
var _gatling_bodies: Dictionary = {}
var combat_event: Signal
var _column_parent: Node3D
var _attack_stripped: Callable
var _acts_as_human: Callable
var _door_activation_distance: Callable


func _init(
		placements: Dictionary, guns: Dictionary, gunner_guns: Dictionary, signatures: Dictionary,
		participant_table: Dictionary, actor_table: Dictionary,
		column_parent: Node3D, event_signal: Signal,
		attack_stripped: Callable, acts_as_human: Callable, door_activation_distance: Callable) -> void:
	gatling_placements = placements
	gatlings = guns
	_gunner_gun = gunner_guns
	_gatling_signatures = signatures
	participants = participant_table
	actors = actor_table
	_column_parent = column_parent
	combat_event = event_signal
	_attack_stripped = attack_stripped
	_acts_as_human = acts_as_human
	_door_activation_distance = door_activation_distance


## Says nothing, as `restart` empties a client's guns; no gunner is let go and the serial stays.
func reset() -> void:
	gatling_placements.clear()
	for gun_id: String in gatlings.keys():
		_free_gatling_body(gun_id)
	gatlings.clear()
	_gatling_signatures.clear()
	_gunner_gun.clear()


## `ClearItems` (`g_main.c:2130-2132`) frees every turret; no `restart` is sent, so each is
## said `removed`. Not modelled: `Check_Gatling`'s give-back (`g_main.c:2225-2246`).
## Returns how many guns it freed.
func round_reset() -> int:
	var freed: int = 0
	for gun_id: String in gatlings.keys():
		_release_gunner_of(gun_id)
		_remove_gatling(gun_id)
		freed += 1
	publish_gatling_changes()
	return freed


## The rounds are the gunner's business and are left out.
func gatling_list() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for gun: Dictionary in gatlings.values():
		var row: Dictionary = gun.duplicate()
		row.erase("rounds")
		result.append(row)
	return result


## `yaw` and `pitch` are the head's pose at the event only: a client turns a manned head
## from its gunner's aim. `actor_id` is empty when nobody works the gun.
func gatling_event(gun: Dictionary, change: String) -> Dictionary:
	return {
		"kind": "gatling",
		"gatling_id": str(gun.get("id", "")),
		"change": change,
		"actor_id": str(gun.get("gunner_id", "")),
		"origin": gun.get("origin", Vector3.ZERO),
		"base_yaw": float(gun.get("base_yaw", 0.0)),
		"drop": float(gun.get("drop", 0.0)),
		"yaw": float(gun.get("yaw", 0.0)),
		"pitch": float(gun.get("pitch", 0.0)),
		"phase": str(gun.get("phase", "ready")),
		"phase_ms": int(gun.get("phase_ms", 0)),
	}


## For a joiner: each gun as a `spawned` record marked `catch_up`.
func gatling_events() -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	for gun: Dictionary in gatlings.values():
		var event: Dictionary = gatling_event(gun, "spawned")
		event["catch_up"] = true
		events.append(event)
	return events


## Call after the gunners' turns and the standing-gun think, so a tick's changes are said whole.
func publish_gatling_changes() -> void:
	if gatlings.is_empty() and _gatling_signatures.is_empty():
		return
	for gun_id: String in _gatling_signatures.keys():
		if not gatlings.has(gun_id):
			_gatling_signatures.erase(gun_id)
			combat_event.emit(gatling_event({"id": gun_id}, "removed"))
	for gun_id: String in gatlings:
		var gun: Dictionary = gatlings[gun_id]
		var signature: Array = [str(gun.phase), str(gun.gunner_id), gun.origin]
		var change: String = "spawned"
		if _gatling_signatures.has(gun_id):
			if _gatling_signatures[gun_id] == signature:
				continue
			change = "updated"
		_gatling_signatures[gun_id] = signature
		combat_event.emit(gatling_event(gun, change))


func gatling_of(id: String) -> String:
	return str(_gunner_gun.get(id, ""))


## Null while it builds.
func gatling_body(gun_id: String) -> StaticBody3D:
	return _gatling_bodies.get(gun_id) as StaticBody3D


## Before the player moves: Use takes over a gun in reach, walking, jumping or crouching lets go,
## otherwise the gunner is held at the gun. Returns whether the player stays put this tick.
func advance_gatling_mount(id: String, state: RefCounted, actor: CharacterBody3D, command: RefCounted, use_edge: bool, elapsed: int) -> bool:
	if state.loadout == null:
		return false
	if not _gunner_gun.has(id):
		var took: bool = use_edge and _take_over_gatling(id, state, actor, command)
		_sync_view_limit(actor, took)
		return took
	var gun: Dictionary = gatlings.get(_gunner_gun[id], {})
	if gun.is_empty() or not state.loadout.is_mounted():
		_gunner_gun.erase(id)
		_sync_view_limit(actor, false)
		return false
	var working: RefCounted = state.loadout.selected_state()
	var can_pack: bool = state.loadout.can_pack_mount()
	working.set_can_undeploy(can_pack, "secondary_weapon_conflict")
	if str(gun.phase) != "ready":
		gun["phase_ms"] = int(gun.get("phase_ms", 0)) + maxi(0, elapsed)
	# A press that packs keeps its gunner on: the pack is tested first (g_sg_utils.c:424-446).
	var packs: bool = can_pack and working.has_method("alternate_edge") and bool(working.call("alternate_edge", bool(command.alternate_held)))
	if str(gun.phase) == "ready" and not bool(working.undeploying) and not packs and GatlingMount.leaves(command.move, command.jump_held, bool(command.crouch_held)):
		_let_go_of_gatling(id)
		_sync_view_limit(actor, false)
		return true
	_anchor_gunner(id, actor, gun, command, false)
	_sync_view_limit(actor, true)
	return true


## Deploying, deployed or packing: the source holds the gunner at the mount.
func gatling_holds_actor(state: RefCounted) -> bool:
	if state.loadout == null or state.loadout.selected_weapon != "gatling":
		return false
	var gatling: RefCounted = state.loadout.selected_state()
	return gatling != null and (bool(gatling.deployed) or bool(gatling.deploying) or bool(gatling.undeploying))


## GATLING_UP/DOWN on a gun. The eye pivot is not touched: letting go must not drop the
## camera off the eye the shot leaves from.
func _sync_view_limit(actor: CharacterBody3D, mounted: bool) -> void:
	if not actor.has_method("set_pitch_limit"):
		return
	var limit: float = GatlingMount.PITCH_LIMIT if mounted else Controller.DEFAULT_PITCH_LIMIT
	if not is_equal_approx(float(actor.call("get_pitch_limit")), limit):
		actor.call("set_pitch_limit", limit)


## RANGE behind the pivot, pitch clamped, a blocked swing turned back as `goback` does
## (bg_pmove.c:3515-3625). The tripod keeps its built yaw (cg_players.c:3002).
func _anchor_gunner(id: String, actor: CharacterBody3D, gun: Dictionary, command: RefCounted, snap: bool) -> void:
	var wanted: float = command.aim_yaw
	var previous: float = float(gun.get("view_yaw", gun.get("yaw", wanted)))
	var pitch: float = GatlingMount.clamp_pitch(command.aim_pitch)
	var height: float = actor.global_position.y
	var yaw: float = wanted
	var target: Vector3 = GatlingMount.gunner_position(gun.origin, yaw, height)
	if not snap:
		var fraction: float = _orbit_fraction(actor, target)
		if fraction < 1.0:
			yaw = GatlingMount.goback_yaw(wanted, previous, fraction)
			target = GatlingMount.gunner_position(gun.origin, yaw, height)
			# Port safety, not in the source: a turned-back spot still blocked keeps the last yaw.
			if _orbit_fraction(actor, target) < 1.0:
				yaw = previous
				target = GatlingMount.gunner_position(gun.origin, yaw, height)
	command.aim_yaw = yaw
	command.aim_pitch = pitch
	actor.apply_aim(yaw, pitch)
	actor.global_position = target
	actor.velocity = Vector3.ZERO
	# EXPERIMENTAL — for owner review: the head points where the shot goes, and in Free and
	# Dynamic aim the shot leaves this gun's bottom barrel (gatling_aim.gd).
	var aim: Vector2 = GatlingAim.aim_for(command)
	GatlingAim.hold_at(command, gun.origin)
	gun["view_yaw"] = yaw
	gun.yaw = aim.x
	gun.pitch = aim.y
	gatling_placements[id] = {"origin": gun.origin, "yaw": yaw}


## The fraction of the swing that fits, zero without ground under the spot (bg_pmove.c:3561-3595).
## Port choice: the body's own shape stands in for the source's two trace boxes.
func _orbit_fraction(actor: CharacterBody3D, target: Vector3) -> float:
	var motion: Vector3 = target - actor.global_position
	if motion.length() > 0.0001:
		var collision: KinematicCollision3D = actor.move_and_collide(motion, true)
		if collision != null:
			return clampf(collision.get_travel().length() / motion.length(), 0.0, 1.0)
	var at := Transform3D(actor.global_transform.basis, target)
	if not actor.test_move(at, Vector3.DOWN * GatlingMount.ORBIT_GROUND_PROBE):
		return 0.0
	return 1.0


## g_active.c:344-385: one press uses the first thing on the view ray, so a nearer door wins.
func _take_over_gatling(id: String, state: RefCounted, actor: CharacterBody3D, command: RefCounted) -> bool:
	var pitch: float = command.aim_pitch
	var look := Vector3(-sin(command.aim_yaw) * cos(pitch), sin(pitch), -cos(command.aim_yaw) * cos(pitch))
	var eye: Vector3 = actor.eye_position()
	var gun_id: String = ""
	var nearest: float = INF
	for candidate: String in gatlings:
		var standing: Dictionary = gatlings[candidate]
		if str(standing.phase) != "ready" or not str(standing.gunner_id).is_empty():
			continue
		var along: float = GatlingMount.reach_distance(actor.global_position, eye, look, standing.origin)
		if along < nearest:
			nearest = along
			gun_id = candidate
	if gun_id.is_empty():
		return false
	if float(_door_activation_distance.call(actor)) < nearest:
		return false
	var gun: Dictionary = gatlings[gun_id]
	if not state.loadout.take_over_mount(int(gun.rounds), command.primary_held, command.alternate_held):
		return false
	gun.gunner_id = id
	_gunner_gun[id] = gun_id
	_set_gunner_passes(gun_id, actor, true)
	_anchor_gunner(id, actor, gun, command, true)
	combat_event.emit({"kind": "selection", "actor_id": id, "selection_kind": "gatling_mount", "gatling_id": gun_id})
	return true


## LetGoOfGatling (g_sg_utils.c:248): the gun keeps its rounds.
func _let_go_of_gatling(id: String) -> void:
	var gun_id: String = str(_gunner_gun.get(id, ""))
	_gunner_gun.erase(id)
	var loadout: RefCounted = participants[id].loadout
	var rounds: int = loadout.leave_mount() if loadout != null and loadout.is_mounted() else 0
	if gatlings.has(gun_id):
		var gun: Dictionary = gatlings[gun_id]
		gun.gunner_id = ""
		gun.rounds = rounds
		gun.firing = false
		gun["reloading"] = false
		gun["reload_progress"] = 0.0
	_set_gunner_passes(gun_id, actors[id], false)
	_sync_view_limit(actors[id], false)
	gatling_placements.erase(id)
	participants[id].weapon.clear_input_latches()
	combat_event.emit({"kind": "selection", "actor_id": id, "selection_kind": "gatling_leave", "gatling_id": gun_id})


## Port choice: a gun still building is lost rather than dropped as an item; one being
## packed is left standing; one in use is let go.
func gunner_left_by_death(id: String) -> void:
	if not _gunner_gun.has(id):
		return
	var gun_id: String = str(_gunner_gun[id])
	var gun: Dictionary = gatlings.get(gun_id, {})
	if not gun.is_empty() and str(gun.phase) == "building":
		_gunner_gun.erase(id)
		_remove_gatling(gun_id)
		if participants[id].loadout != null:
			participants[id].loadout.leave_mount()
		_sync_view_limit(actors[id], false)
		return
	if not gun.is_empty():
		gun.phase = "ready"
		gun["phase_ms"] = 0
	_let_go_of_gatling(id)


## The trace stops 0.125 off the plane, G_BounceItem lifts 1 unit and SnapVector truncates
## toward zero (g_items.c:1290-1293); the gunner's view of the gun depends on it.
static func _gatling_rest_origin(floor_point: Vector3) -> Vector3:
	var source: Vector3 = SourceSpace.point(floor_point) + Vector3(0.0, 0.0, 1.125)
	return SourceSpace.godot_point(Vector3(float(int(source.x)), float(int(source.y)), float(int(source.z))))


func on_gatling_event(id: String, state: RefCounted, event: Dictionary) -> void:
	if str(event.get("selected_weapon", "")) != "gatling" or state.loadout == null:
		return
	var kind: String = str(event.get("kind", ""))
	if kind == "deploy_started":
		var placement: Dictionary = gatling_placements.get(id, {})
		if placement.is_empty() or not state.loadout.begin_own_mount():
			return
		_gatling_serial += 1
		var gun_id: String = "gatling_%d" % _gatling_serial
		var yaw: float = float(placement.yaw)
		var rest: Vector3 = _gatling_rest_origin(placement.origin)
		# LaunchGatling's turret falls from the builder's origin (TR_GRAVITY); the drop is drawn only.
		var drop: float = maxf(0.0, actors[id].global_position.y + SourceSpace.ORIGIN_ABOVE_FEET_METRES - rest.y)
		# `base_yaw` is the tripod's; `yaw` and `pitch` are the head's.
		gatlings[gun_id] = {"id": gun_id, "origin": rest, "drop": drop, "base_yaw": yaw, "yaw": yaw, "view_yaw": yaw, "pitch": 0.0,
			"phase": "building", "phase_ms": 0, "gunner_id": id, "builder_id": id,
			"rounds": int(state.loadout.selected_state().loaded), "firing": false, "reloading": false, "reload_progress": 0.0}
		_gunner_gun[id] = gun_id
		return
	var gun: Dictionary = gatlings.get(str(_gunner_gun.get(id, "")), {})
	if gun.is_empty():
		return
	match kind:
		"deploy_completed":
			gun.phase = "ready"
			gun["phase_ms"] = 0
			_make_gatling_body(str(gun.id), gun)
			_set_gunner_passes(str(gun.id), actors[id], true)
		"undeploy_started":
			gun.phase = "packing"
			gun["phase_ms"] = 0
			gun.firing = false
		"undeploy_completed":
			_remove_gatling(str(gun.id))
			_gunner_gun.erase(id)
			gatling_placements.erase(id)
			state.loadout.finish_pack()
			participants[id].weapon.clear_input_latches()
			_sync_view_limit(actors[id], false)
			combat_event.emit({"kind": "selection", "actor_id": id, "selection_kind": "gatling_pack", "gatling_id": str(gun.id)})


## EF_FIRING (bg_pmove.c:3838-3849) is the trigger held on a loaded gun, not the tick a round
## left, so the barrels keep turning between shots.
func sync_gatling_gun(id: String, state: RefCounted, command: RefCounted, aim_ready: bool) -> void:
	var gun: Dictionary = gatlings.get(str(_gunner_gun.get(id, "")), {})
	if gun.is_empty() or state.loadout == null or not state.loadout.is_mounted():
		return
	var working: RefCounted = state.loadout.selected_state()
	gun.rounds = int(working.loaded)
	gun["reloading"] = bool(working.reloading)
	gun["reload_progress"] = float(working.get_reload_progress())
	gun.firing = str(gun.phase) == "ready" and aim_ready and bool(command.primary_held) and not _attack_stripped.call(id) and int(working.loaded) > 0 and not bool(working.reloading) and not bool(working.undeploying)


## A gun whose ground is gone falls (g_sg_utils.c:312-355). Port choice: it leaves the
## world instead of becoming a dropped Gatling item.
func advance_standing_guns() -> void:
	for gun_id: String in _gatling_bodies.keys():
		if not gatlings.has(gun_id):
			_free_gatling_body(gun_id)
	if gatlings.is_empty() or not _column_parent.is_inside_tree():
		return
	var space: PhysicsDirectSpaceState3D = _column_parent.get_world_3d().direct_space_state
	for gun_id: String in gatlings.keys():
		var gun: Dictionary = gatlings[gun_id]
		var origin: Vector3 = gun.origin
		var start: Vector3 = origin + Vector3.UP * (1.0 / 32.0)
		var ray := PhysicsRayQueryParameters3D.create(start, origin + Vector3.DOWN * GatlingMount.GROUND_PROBE, 1)
		if not space.intersect_ray(ray).is_empty():
			continue
		_gatling_falls(gun_id)


func _gatling_falls(gun_id: String) -> void:
	var gun: Dictionary = gatlings.get(gun_id, {})
	_release_gunner_of(gun_id)
	_remove_gatling(gun_id)
	combat_event.emit({"kind": "gatling_fell", "gatling_id": gun_id, "position": gun.get("origin", Vector3.ZERO)})


## LetGoOfGatling for the gun's worker; by hand for a gun not yet built or being packed.
func _release_gunner_of(gun_id: String) -> void:
	var gun: Dictionary = gatlings.get(gun_id, {})
	var gunner: String = str(gun.get("gunner_id", ""))
	if not gunner.is_empty() and _gunner_gun.get(gunner, "") == gun_id:
		if str(gun.phase) == "ready":
			_let_go_of_gatling(gunner)
		else:
			_gunner_gun.erase(gunner)
			if participants[gunner].loadout != null and participants[gunner].loadout.is_mounted():
				participants[gunner].loadout.leave_mount()
			participants[gunner].weapon.clear_input_latches()
			gatling_placements.erase(gunner)
			_sync_view_limit(actors[gunner], false)
			combat_event.emit({"kind": "selection", "actor_id": gunner, "selection_kind": "gatling_leave", "gatling_id": gun_id})


func _remove_gatling(gun_id: String) -> void:
	gatlings.erase(gun_id)
	_free_gatling_body(gun_id)


## gatling_mins/maxs (g_sg_utils.c:285,458). Port choices: solid to all but its own gunner,
## where the source's worked gun stops only shots; an overlapped player is pushed clear
## rather than passed (g_sg_utils.c:450-456).
func _make_gatling_body(gun_id: String, gun: Dictionary) -> void:
	_free_gatling_body(gun_id)
	var body := StaticBody3D.new()
	body.name = "GatlingColumn_" + gun_id
	body.collision_layer = GATLING_LAYER
	body.collision_mask = 0
	body.set_meta("gatling_id", gun_id)
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(2.0 * GatlingMount.COLUMN_HALF_WIDTH, GatlingMount.HEIGHT, 2.0 * GatlingMount.COLUMN_HALF_WIDTH)
	shape.shape = box
	shape.position = Vector3.UP * GatlingMount.HEIGHT * 0.5
	body.add_child(shape)
	_column_parent.add_child(body)
	body.global_position = gun.origin
	_gatling_bodies[gun_id] = body


func _free_gatling_body(gun_id: String) -> void:
	var body: StaticBody3D = _gatling_bodies.get(gun_id) as StaticBody3D
	_gatling_bodies.erase(gun_id)
	if is_instance_valid(body):
		# First, or the gunner keeps an exception with a freed body.
		for actor_id: String in actors:
			var actor: CharacterBody3D = actors[actor_id] as CharacterBody3D
			if is_instance_valid(actor) and actor.get_collision_exceptions().has(body):
				actor.remove_collision_exception_with(body)
		body.get_parent().remove_child(body)
		body.queue_free()


func _set_gunner_passes(gun_id: String, actor: CharacterBody3D, passes: bool) -> void:
	var body: StaticBody3D = _gatling_bodies.get(gun_id) as StaticBody3D
	if not is_instance_valid(body) or not is_instance_valid(actor):
		return
	if passes:
		actor.add_collision_exception_with(body)
	else:
		actor.remove_collision_exception_with(body)


func update_gatling_placement(id: String, actor: CharacterBody3D, state: RefCounted) -> void:
	# An observation in 1:32 units; the weapon state owns the deployment rules.
	if state == null or bool(state.deployed) or bool(state.deploying) or bool(state.undeploying):
		return
	if not _acts_as_human.call(id):
		# Bots never build one (ai_dmq3.c:4018), or a picked-up Gatling deploys on the first pull.
		state.set_can_deploy(false, "bots_do_not_deploy")
		gatling_placements.erase(id)
		return
	if not actor.is_on_floor():
		state.set_can_deploy(false, "ground_required")
		return
	var aim: Vector2 = actor.get_aim()
	var forward := Vector3(-sin(aim.x), 0.0, -cos(aim.x))
	var start := actor.global_position + forward * 30.0 / 32.0 + Vector3.UP * 0.1
	var space := actor.get_world_3d().direct_space_state
	var ray := PhysicsRayQueryParameters3D.create(start, start + Vector3.DOWN * 40.0 / 32.0, 1, [actor.get_rid()])
	var floor_hit := space.intersect_ray(ray)
	if floor_hit.is_empty() or float(floor_hit.normal.y) < 0.96 or absf(float(floor_hit.position.y) - actor.global_position.y) > 13.0 / 32.0:
		state.set_can_deploy(false, "level_nearby_ground_required")
		return
	# A standing gun is solid to the source's build-volume trace.
	for gun: Dictionary in gatlings.values():
		var at: Vector3 = gun.origin
		if Vector2(at.x - floor_hit.position.x, at.z - floor_hit.position.z).length() < 40.0 / 32.0:
			state.set_can_deploy(false, "space_required")
			return
	var box := BoxShape3D.new()
	box.size = Vector3(40.0, 35.0, 40.0) / 32.0
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = box
	query.transform.origin = floor_hit.position + Vector3.UP * (35.0 / 64.0 + 0.002)
	query.collision_mask = 7
	query.exclude = [actor.get_rid()]
	if not space.intersect_shape(query).is_empty():
		state.set_can_deploy(false, "space_required")
		return
	state.set_can_deploy(true, "")
	gatling_placements[id] = {"origin": floor_hit.position, "yaw": aim.x}
