# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived binary mover and breakable rules: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, g_mover.c:647-882,
# 1053-1077, 1223-1322, 1348-1429, 1431-1557; g_combat.c:1606-1610.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU General Public License version 2 or (at your option) later.
## Deterministic source-unit rules for doors, buttons, breakables, hurt triggers, delays
## and periodic movers.
extends RefCounted

const State = preload("res://scripts/domain/maps/map_entity_state.gd")
const Items = preload("res://scripts/domain/items/item_catalogue.gd")
const Periodic = preload("res://scripts/domain/maps/map_periodic_movers.gd")
const MovementSettings = preload("res://scripts/domain/movement/movement_settings.gd")

## func_rotating, func_bobbing and func_pendulum: a pure function of the level time until
## something stops them.
const STATUS_PERIODIC := "periodic"
## The `g_gravity` a pendulum is timed by. Set before anything is registered; a joiner is
## sent the server's `mover_duration_ms`, as the original's client is.
var mover_gravity: float = MovementSettings.MOVER_GRAVITY

const START_OPEN: int = 1
const CRUSHER: int = 4
const RoundReset = preload("res://scripts/domain/maps/map_round_reset.gd")
const DOOR_RETURN: int = 8
const TRIGGER_DOOR: int = 16
const ROTATING_X_AXIS: int = 32
const ROTATING_Y_AXIS: int = 64
const ROTATING_ONE_WAY: int = 128

## trigger_hurt's spawnflags (g_trigger.c:395-466). No shipped trigger_hurt is targeted,
## so `hurt_use`'s link/unlink toggle is not built.
const HURT_START_OFF: int = 1
const HURT_SILENT: int = 4
const HURT_NO_PROTECTION: int = 8
const HURT_SLOW: int = 16
## `hurt_touch`'s own re-arm: one FRAMETIME, or a whole second under SLOW.
const HURT_FRAMETIME_MS: int = 100
const HURT_SLOW_MS: int = 1000
## `if (!self->damage) self->damage = 5;`
const HURT_DEFAULT_DAMAGE: int = 5

const TYPE_METAL: int = 4
const TYPE_WOOD: int = 8
const TYPE_CLOTH: int = 16
const TYPE_DIRT: int = 32
const TYPE_GLASS: int = 64
const TYPE_STONE: int = 128


## Ids a mutator has been entered for since `take_moved`, so the adapter draws only
## those. Marked on entry, whether or not anything changed: it may over-draw, never miss.
var moved: Dictionary = {}


func take_moved() -> Array:
	var ids: Array = moved.keys()
	moved.clear()
	return ids


func create_state(entity_id: String, fields: Dictionary, bounds_source: AABB, material_hint: String = "unknown") -> RefCounted:
	var state := State.new()
	state.id = entity_id
	# Undrawn counts as moved: its body still stands wherever the scene left it.
	moved[entity_id] = true
	state.source_fields = fields.duplicate(true)
	state.raw_fields = state.source_fields
	state.bounds_source = bounds_source
	state.material_hint = material_hint.to_lower()
	state.kind = str(fields.get("classname", fields.get("kind", "unknown"))).to_lower()
	var flags := _int_field(fields, "spawnflags", 0)
	match state.kind:
		"func_door":
			_configure_sliding_door(state, flags)
		"func_door_rotating":
			_configure_rotating_door(state, flags)
		"func_breakable":
			_configure_breakable(state, flags)
		"func_button":
			_configure_button(state)
		"trigger_hurt":
			_configure_hurt(state, flags)
		"target_delay":
			_configure_delay(state)
		"func_rotating", "func_bobbing", "func_pendulum":
			_configure_periodic(state)
		_:
			state.status = "idle"
	state.initial_offset_source = state.offset_source
	state.initial_angles_source = state.angles_source
	state.initial_health = state.health
	state.initial_status = state.status
	return state


func activate(state: RefCounted, actor_origin_source: Vector3, triggered: bool = false) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	moved[state.id] = true
	if not _is_binary_mover(state) or (state.trigger_only and not triggered):
		return events
	# A button fires only at MOVER_POS1 (g_mover.c:1913-1921, g_combat.c:1594-1599):
	# unlike a door it is never reversed part way.
	if state.kind == "func_button" and state.status != "closed":
		return events
	if state.status == "closed":
		_begin_open(state, actor_origin_source, events)
		state.moving_to_initial = false
		if state.at_initial_position:
			_start_pos1_delay(state)
		state.at_initial_position = false
	elif state.status == "open":
		if state.start_open and state.at_initial_position:
			_begin_close(state, events)
			state.moving_to_initial = false
			_start_pos1_delay(state)
			state.at_initial_position = false
		elif state.automatic_return:
			state.wait_remaining_ms = _wait_ms(state)
		else:
			_begin_close(state, events)
			state.moving_to_initial = true
			state.at_initial_position = false
	elif state.status == "opening":
		_begin_close(state, events)
		state.moving_to_initial = not state.moving_to_initial
	elif state.status == "closing":
		_begin_open(state, actor_origin_source, events)
		state.moving_to_initial = not state.moving_to_initial
	return events


## `motion_only` is a client replica: it runs the published trajectory to its end but
## never starts a new one. Only the server's think (`ReturnToPos1`, g_mover.c:684-687)
## does that; a client only evaluates what it was sent (cg_predict.c:801-816).
func advance(state: RefCounted, delta_ms: int, blocked: bool = false, motion_only: bool = false) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	moved[state.id] = true
	if delta_ms <= 0 or not _is_binary_mover(state):
		return events
	if blocked and (state.status == "opening" or state.status == "closing") and not state.crusher:
		if state.status == "opening":
			_begin_close(state, events)
		else:
			_begin_open(state, Vector3.ZERO, events)
		# Collision rejected this tick's preview, so retain its current transform.
		return events
	if blocked and (state.status == "opening" or state.status == "closing"):
		events.append(_event("blocked", state))
		# Crushers retain direction but cannot move through the reported blocker.
		return events
	var motion_delta := delta_ms
	if (state.status == "opening" or state.status == "closing") and state.motion_delay_ms > 0:
		if motion_delta <= state.motion_delay_ms:
			state.motion_delay_ms -= motion_delta
			return events
		motion_delta -= state.motion_delay_ms
		state.motion_delay_ms = 0
	if state.status == "opening" or state.status == "closing":
		state.travel_elapsed_ms = mini(state.travel_duration_ms, state.travel_elapsed_ms + motion_delta)
		_apply_progress(state)
		if state.travel_elapsed_ms >= state.travel_duration_ms:
			if state.status == "opening":
				state.status = "open"
				state.opened_once = true
				events.append(_event("opened", state))
				events.append_array(_target_events(state, "opened"))
				state.at_initial_position = state.moving_to_initial
				if state.automatic_return and not state.at_initial_position and not motion_only:
					state.wait_remaining_ms = _wait_ms(state)
			else:
				state.status = "closed"
				state.at_initial_position = state.moving_to_initial
				events.append(_event("closed", state))
				if state.automatic_return and not state.at_initial_position and not motion_only:
					state.wait_remaining_ms = _wait_ms(state)
			return events
	if motion_only:
		return events
	if state.status == "open" and state.automatic_return and state.wait_remaining_ms >= 0:
		state.wait_remaining_ms -= delta_ms
		if state.wait_remaining_ms <= 0:
			_begin_return_to_initial(state, events)
	if state.status == "closed" and state.automatic_return and state.wait_remaining_ms >= 0:
		state.wait_remaining_ms -= delta_ms
		if state.wait_remaining_ms <= 0:
			_begin_return_to_initial(state, events)
	return events


func preview_motion(state: RefCounted, delta_ms: int) -> Dictionary:
	## Returns the next source transform without changing state, timers, or events.
	if delta_ms <= 0 or (state.status != "opening" and state.status != "closing"):
		return {"offset_source": state.offset_source, "angles_source": state.angles_source}
	var motion_delta := maxi(0, delta_ms - state.motion_delay_ms)
	var elapsed := mini(state.travel_duration_ms, state.travel_elapsed_ms + motion_delta)
	return _transform_at_elapsed(state, elapsed, state.status)


## The weapon item classname a func_breakable's `weapon` key restricts it to, or "".
## The key is kept only when it names a weapon item (g_mover.c:1512-1523,
## g_combat.c:1606-1610), so the shipped `weapon "dynamite"` brushes break to any weapon.
static func required_weapon_class(raw_fields: Dictionary) -> String:
	var key := str(raw_fields.get("weapon", "")).to_lower()
	if key.is_empty() or not Items.has_class(key) or Items.kind(key) != "weapon":
		return ""
	return key


func damage(state: RefCounted, amount: float, weapon_class: String) -> Array[Dictionary]:
	moved[state.id] = true
	var events: Array[Dictionary] = []
	if state.kind != "func_breakable" or state.broken or amount <= 0.0:
		return events
	var required_weapon := required_weapon_class(state.raw_fields)
	if not required_weapon.is_empty() and required_weapon != weapon_class.to_lower():
		return events
	# SG's G_Damage converts a positive float take with (int)(take + .5).
	var taken := maxi(1, int(amount + 0.5))
	state.health = maxi(0, state.health - taken)
	events.append(_event("damaged", state, {"damage": taken}))
	if state.health == 0:
		state.broken = true
		state.status = "broken"
		events.append(_event("broken", state, {"material": _breakable_material(state)}))
		events.append_array(_target_events(state, "broken"))
	return events


func reset(state: RefCounted) -> void:
	moved[state.id] = true
	state.offset_source = state.initial_offset_source
	state.angles_source = state.initial_angles_source
	state.health = state.initial_health
	state.broken = false
	state.status = state.initial_status
	state.travel_elapsed_ms = state.travel_duration_ms if state.status == "open" else 0
	state.wait_remaining_ms = -1
	state.opened_once = false
	state.at_initial_position = true
	state.moving_to_initial = false
	state.motion_delay_ms = 0
	if state.kind in Periodic.CLASSNAMES:
		state.mover_time_ms = state.mover_initial_time_ms
		state.mover_held = false
		state.mover_published_time_ms = state.mover_time_ms
		state.mover_published_held = false
		state.mover_published_at_ms = 0
		sync_mover_trajectory(state)


## A round boundary is `ClearItems` (`g_main.c:2089-2163`), not `reset`'s `G_InitGame`:
## a `DOOR_RETURN` door stays put, an intact breakable keeps its damage, and a kind with
## no branch is untouched. Reads raw `spawnflags`, never `automatic_return`, which a
## `TRIGGER_DOOR` also sets. The rule is `map_round_reset.gd`'s. Returns whether it acted.
func round_reset(state: RefCounted) -> bool:
	var entity_type: int = RoundReset.ET_BREAKABLE if state.kind == "func_breakable" else RoundReset.ET_OTHER
	var entity_flags: int = RoundReset.EF_BROKEN if state.broken else 0
	var disposition: int = RoundReset.disposition_for(
		entity_type,
		state.kind,
		_int_field(state.raw_fields, "spawnflags", 0),
		entity_flags,
		false)
	if disposition == RoundReset.RESPAWN_IN_PLACE or disposition == RoundReset.RESTORE_AND_RESPAWN:
		reset(state)
		return true
	# Not reset, but still re-published, or the presentation keeps the last round's pose.
	moved[state.id] = true
	return false


func _configure_sliding_door(state: RefCounted, flags: int) -> void:
	var speed := _float_field(state.raw_fields, "speed", 400.0)
	if is_zero_approx(speed):
		speed = 400.0
	var lip := _float_field(state.raw_fields, "lip", 8.0)
	var direction := _move_direction(state.raw_fields)
	var travel := maxf(0.0, absf(direction.x) * state.bounds_source.size.x + absf(direction.y) * state.bounds_source.size.y + absf(direction.z) * state.bounds_source.size.z - lip)
	state.open_offset_source = direction * travel
	state.travel_duration_ms = maxi(1, int(travel * 1000.0 / speed))
	_configure_door_common(state, flags, _float_field(state.raw_fields, "wait", 2.0))


func _configure_rotating_door(state: RefCounted, flags: int) -> void:
	var speed := _float_field(state.raw_fields, "speed", 130.0)
	if is_zero_approx(speed):
		speed = 130.0
	var distance := _float_field(state.raw_fields, "distance", 90.0)
	if is_zero_approx(distance):
		distance = 90.0
	var axis := 1
	if flags & ROTATING_X_AXIS:
		axis = 2
	elif flags & ROTATING_Y_AXIS:
		axis = 0
	state.rotation_axis = axis
	state.rotation_distance = distance
	state.open_angles_source = _axis_vector(axis, distance)
	state.travel_duration_ms = maxi(1, int(absf(distance) * 1000.0 / speed))
	_configure_door_common(state, flags, _float_field(state.raw_fields, "wait", 4.0))


func _configure_door_common(state: RefCounted, flags: int, wait_seconds: float) -> void:
	state.trigger_only = (flags & TRIGGER_DOOR) != 0
	state.crusher = (flags & CRUSHER) != 0
	# `Blocked_Door`'s `dmg`, default 0 (g_mover.c:1053-1077, :1239-1242, :1394). A
	# `func_button` has no `blocked` function, so it never reaches here.
	state.blocked_damage = _int_field(state.raw_fields, "dmg", 0)
	# SG returns only trigger-only doors and explicit RETURN doors.
	state.automatic_return = state.trigger_only or (flags & DOOR_RETURN) != 0
	state.wait_ms = int(wait_seconds * 1000.0)
	state.start_open = (flags & START_OPEN) != 0
	if (flags & START_OPEN) != 0:
		state.offset_source = state.open_offset_source
		state.angles_source = state.open_angles_source
		state.status = "open"
	else:
		state.status = "closed"


func _configure_breakable(state: RefCounted, flags: int) -> void:
	var explicit_health := _int_field(state.raw_fields, "health", 0)
	if explicit_health != 0:
		state.health = explicit_health
	else:
		# `health = Distance(absmin, absmax)/3` (g_mover.c:1525-1531) on the linked bounds,
		# which `SV_LinkEntity` pads a unit per side (sv_world.c:273-279): two units per axis.
		state.health = int((state.bounds_source.size + Vector3.ONE * 2.0).length() / 3.0)
	state.health = maxi(1, state.health)
	state.material_hint = _material_from_flags(flags, state.material_hint)
	state.status = "intact"


## SP_func_button (g_mover.c:1936-1981): a sliding door with speed 40, lip 4, wait 1 s.
## It always returns: only doors carry the `s.angles2[0] == -1000` mark that suppresses
## it (g_mover.c:684-688). `health` makes it shootable (:1969-1975). An authored
## `wait -1` becomes -1000 ms, as in the source, whatever its QUAKED comment says.
func _configure_button(state: RefCounted) -> void:
	var speed := _float_field(state.raw_fields, "speed", 40.0)
	if is_zero_approx(speed):
		speed = 40.0
	var lip := _float_field(state.raw_fields, "lip", 4.0)
	var direction := _move_direction(state.raw_fields)
	var size: Vector3 = state.bounds_source.size
	var travel := maxf(0.0, absf(direction.x) * size.x + absf(direction.y) * size.y + absf(direction.z) * size.z - lip)
	state.open_offset_source = direction * travel
	state.travel_duration_ms = maxi(1, int(travel * 1000.0 / speed))
	var wait := _float_field(state.raw_fields, "wait", 0.0)
	if is_zero_approx(wait):
		wait = 1.0
	state.wait_ms = int(wait * 1000.0)
	state.automatic_return = true
	state.shootable = _int_field(state.raw_fields, "health", 0) != 0
	state.status = "closed"


## SP_target_delay (g_target.c:105-110). `G_SpawnFloat("delay", ...)` is tried first
## and only its absence falls through to `wait`, whose default is 1; a zero either
## way becomes 1. The variance `random` is applied when it fires, not here.
func _configure_delay(state: RefCounted) -> void:
	var wait := _float_field(state.raw_fields, "delay", 0.0) if state.raw_fields.has("delay") \
		else _float_field(state.raw_fields, "wait", 1.0)
	if is_zero_approx(wait):
		wait = 1.0
	state.wait_ms = int(wait * 1000.0)
	state.status = "idle"


## SP_trigger_hurt (g_trigger.c:443-466). `wait_ms` carries the touch re-arm.
func _configure_hurt(state: RefCounted, flags: int) -> void:
	var damage := _int_field(state.raw_fields, "dmg", 0)
	if damage == 0:
		damage = HURT_DEFAULT_DAMAGE
	state.hurt_damage = damage
	state.hurt_silent = (flags & HURT_SILENT) != 0
	state.hurt_no_protection = (flags & HURT_NO_PROTECTION) != 0
	state.wait_ms = HURT_SLOW_MS if (flags & HURT_SLOW) != 0 else HURT_FRAMETIME_MS
	state.status = "idle" if (flags & HURT_START_OFF) != 0 else "active"


## SP_func_rotating, SP_func_bobbing, SP_func_pendulum (g_mover.c:2528-2740).
## `bounds_source.position` is the model's lump mins. It starts at its level-time-zero
## pose, not the pose the map compiled it in.
func _configure_periodic(state: RefCounted) -> void:
	state.mover = Periodic.mover_for(state.kind, state.raw_fields, state.bounds_source.position, mover_gravity)
	state.mover_origin = Periodic.source_vector(state.raw_fields.get("origin", ""))
	state.mover_damage = Periodic.damage_of(state.kind, state.raw_fields)
	var moving: Dictionary = _moving_trajectory(state)
	state.mover_time_ms = int(moving.time)
	state.mover_duration_ms = int(moving.duration)
	state.mover_initial_time_ms = state.mover_time_ms
	state.mover_published_time_ms = state.mover_time_ms
	state.status = STATUS_PERIODIC
	_apply_pose(state, periodic_pose(state, 0))


## The trajectory of the two that is not TR_STATIONARY.
func _moving_trajectory(state: RefCounted) -> Dictionary:
	var pos: Dictionary = state.mover.pos
	return pos if int(pos.type) != Periodic.Trajectory.STATIONARY else state.mover.apos


## Read-only; the same shape `preview_motion` gives a door.
func periodic_pose(state: RefCounted, level_ms: int) -> Dictionary:
	return {
		"offset_source": Periodic.evaluate(state.mover.pos, level_ms) - (state.mover_origin as Vector3),
		"angles_source": Periodic.evaluate(state.mover.apos, level_ms),
	}


## G_MoverTeam (g_mover.c:454-517). Held (G_MoverPush failed), the tick's length is added
## to trTime, which keeps the pose and shifts every later one. `delta_ms` may be negative
## on a client, whose clock is nudged both ways.
func advance_periodic(state: RefCounted, level_ms: int, delta_ms: int, held: bool) -> void:
	moved[state.id] = true
	state.mover_held = held
	if held and delta_ms != 0:
		state.mover_time_ms += delta_ms
		sync_mover_trajectory(state)
	_apply_pose(state, periodic_pose(state, level_ms))


## Copies `mover_time_ms` and `mover_duration_ms` into the trajectory that is not stationary.
func sync_mover_trajectory(state: RefCounted) -> void:
	var moving: Dictionary = _moving_trajectory(state)
	moving.time = state.mover_time_ms
	moving.duration = state.mover_duration_ms


func _apply_pose(state: RefCounted, pose: Dictionary) -> void:
	state.offset_source = pose.offset_source
	state.angles_source = pose.angles_source


## A rotating door chooses its side only when leaving POS1 (g_mover.c:732-797). Reversed
## part way through a close, by a use or by `Blocked_Door` (:1076), it keeps the side its
## opening chose (:831-855); choosing again would flip the travelled angle through shut.
func _begin_open(state: RefCounted, actor_origin_source: Vector3, events: Array[Dictionary]) -> void:
	var from_pos1: bool = state.status == "closed" and state.at_initial_position
	_start_travel(state, "closing")
	if state.kind == "func_door_rotating" and from_pos1:
		_select_rotating_side(state, actor_origin_source)
	state.status = "opening"
	state.wait_remaining_ms = -1
	events.append(_event("opening", state))


func _begin_close(state: RefCounted, events: Array[Dictionary]) -> void:
	_start_travel(state, "opening")
	state.status = "closing"
	state.wait_remaining_ms = -1
	events.append(_event("closing", state))


## `reversing_from` is the status that makes this a reversal part way through a swing,
## which keeps the travel made, mirrored (g_mover.c:850, :876). From rest the swing takes
## its whole duration (g_mover.c:566-567, 600-614, 653, 799).
func _start_travel(state: RefCounted, reversing_from: String) -> void:
	if state.status == reversing_from:
		state.travel_elapsed_ms = state.travel_duration_ms - state.travel_elapsed_ms
	else:
		state.travel_elapsed_ms = 0


func _begin_return_to_initial(state: RefCounted, events: Array[Dictionary]) -> void:
	state.moving_to_initial = true
	if state.start_open:
		_begin_open(state, Vector3.ZERO, events)
	else:
		_begin_close(state, events)


func _start_pos1_delay(state: RefCounted) -> void:
	# SG Use_BinaryMover starts the pos1->pos2 trajectory at level.time + 50.
	state.motion_delay_ms = 50


func _apply_progress(state: RefCounted) -> void:
	var transform := _transform_at_elapsed(state, state.travel_elapsed_ms, state.status)
	state.offset_source = transform["offset_source"]
	state.angles_source = transform["angles_source"]


func _transform_at_elapsed(state: RefCounted, elapsed_ms: int, direction: String) -> Dictionary:
	var progress := float(elapsed_ms) / float(state.travel_duration_ms)
	if direction == "closing":
		progress = 1.0 - progress
	return {"offset_source": state.open_offset_source * progress, "angles_source": state.open_angles_source * progress}


func _select_rotating_side(state: RefCounted, actor_origin_source: Vector3) -> void:
	var flags := _int_field(state.raw_fields, "spawnflags", 0)
	var distance: float = state.rotation_distance
	var axis: int = state.rotation_axis
	if (flags & ROTATING_ONE_WAY) != 0:
		state.open_angles_source = _axis_vector(axis, distance)
		return
	var size: Vector3 = state.bounds_source.size
	var length_axis: int = 1 if size.y < size.x else 0
	var aperture_axis: int = 0 if length_axis == 1 else 1
	var entity_origin: Vector3 = _vector_field(state.raw_fields.get("origin", Vector3.ZERO))
	var local_actor: Vector3 = actor_origin_source - entity_origin
	var side: bool = local_actor[length_axis] > state.bounds_source.get_center()[length_axis]
	var pivot_negative: bool = state.bounds_source.end[aperture_axis] < -state.bounds_source.position[aperture_axis]
	var sign := 1.0
	if length_axis == 1:
		sign = 1.0 if side == pivot_negative else -1.0
	else:
		sign = -1.0 if side == pivot_negative else 1.0
	state.open_angles_source = _axis_vector(axis, distance * sign)


func _move_direction(fields: Dictionary) -> Vector3:
	if fields.has("movedir"):
		var vector := _vector_field(fields["movedir"])
		if vector.length_squared() > 0.0:
			return vector.normalized()
	var angle := _float_field(fields, "angle", 0.0)
	# G_SetMovedir (q_shared.c): -1 is straight up and -2 straight down, in source
	# space where +z is up, not Godot's +y.
	if is_equal_approx(angle, -1.0):
		return Vector3(0.0, 0.0, 1.0)
	if is_equal_approx(angle, -2.0):
		return Vector3(0.0, 0.0, -1.0)
	var radians := deg_to_rad(angle)
	return Vector3(cos(radians), sin(radians), 0.0)


func _wait_ms(state: RefCounted) -> int:
	return state.wait_ms


func _breakable_material(state: RefCounted) -> String:
	return state.material_hint


func _material_from_flags(flags: int, hint: String) -> String:
	if flags & TYPE_METAL:
		return "metal"
	if flags & TYPE_WOOD:
		return "wood"
	if flags & TYPE_CLOTH:
		return "cloth"
	if flags & TYPE_DIRT:
		return "dirt"
	if flags & TYPE_GLASS:
		return "glass"
	if flags & TYPE_STONE:
		return "stone"
	return hint if not hint.is_empty() else "unknown"


func _event(kind: String, state: RefCounted, extra: Dictionary = {}) -> Dictionary:
	var event := {"kind": kind, "type": kind, "entity_id": state.id, "status": state.status}
	event.merge(extra)
	return event


func _target_events(state: RefCounted, cause: String) -> Array[Dictionary]:
	var target := str(state.raw_fields.get("target", ""))
	if target.is_empty():
		return []
	return [{"kind": "targets", "type": "targets", "entity_id": state.id, "target": target, "cause": cause}]


func _is_door(state: RefCounted) -> bool:
	return state.kind == "func_door" or state.kind == "func_door_rotating"


## What `Use_BinaryMover` / `Reached_BinaryMover` drive: the two doors and the button.
func _is_binary_mover(state: RefCounted) -> bool:
	return _is_door(state) or state.kind == "func_button"


func _axis_vector(axis: int, amount: float) -> Vector3:
	var result := Vector3.ZERO
	result[axis] = amount
	return result


func _int_field(fields: Dictionary, key: String, fallback: int) -> int:
	return int(fields.get(key, fallback))


func _float_field(fields: Dictionary, key: String, fallback: float) -> float:
	return float(fields.get(key, fallback))


func _vector_field(value: Variant) -> Vector3:
	if value is Vector3:
		return value
	var parts := str(value).split(" ", false)
	if parts.size() != 3:
		return Vector3.ZERO
	return Vector3(float(parts[0]), float(parts[1]), float(parts[2]))
