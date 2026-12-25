extends RefCounted
## The angle of a rotating door that the capturing player opened by standing in its
## trigger_multiple, at a given level time: a reference view at a saloon door stands in
## the trigger, so the original's door is swinging or open in that frame.
## Follows multi_trigger (g_trigger.c), Use_BinaryMover, Reached_BinaryMover and
## ReturnToPos1 (g_mover.c) and the SP_func_door_rotating defaults.
## Assumed: the player touches the trigger in the first client think after the teleport,
## at the measured origin; `random` is 0; the red/blue-only spawnflags are not modelled;
## movers are never blocked. Source units and degrees throughout.

const MoverPhase = preload("res://scripts/presentation/maps/map_mover_phase.gd")

const DOOR_START_OPEN := 1
const DOOR_RETURN := 8
const DOOR_TRIGGER_DOOR := 16
const DOOR_ROTATING_X_AXIS := 32
const DOOR_ROTATING_Y_AXIS := 64
const DOOR_ROTATING_ONE_WAY := 128
## g_client.c: the standing player box relative to its origin.
const PLAYER_MINS := Vector3(-15, -15, -24)
const PLAYER_MAXS := Vector3(15, 15, 32)
## bg_public.h DEFAULT_VIEWHEIGHT: the measured eye stands this far above the origin.
const VIEWHEIGHT := 26.0

enum State { POS1, POS2, OPENING, CLOSING }


## `door`: {"origin", "mins", "maxs" (model bounds relative to the origin), "fields"}.
## `use_times`: server level times at which the door is used, ascending.
## Returns the door's angles at `level_time_ms`.
static func door_angles(door: Dictionary, activator_origin: Vector3, use_times: Array[int], level_time_ms: int) -> Vector3:
	var fields: Dictionary = door.fields
	var spawnflags := int(str(fields.get("spawnflags", "0")).to_float())
	var speed := str(fields.get("speed", "0")).to_float()
	if speed == 0.0:
		speed = 130.0
	var distance := int(str(fields.get("distance", "90")).to_float())
	if distance == 0:
		distance = 90
	var wait_s := str(fields.get("wait", "0")).to_float()
	if wait_s == 0.0:
		wait_s = 4.0
	var wait_ms := int(wait_s * 1000.0)
	var returns := spawnflags & (DOOR_RETURN | DOOR_TRIGGER_DOOR) != 0
	var duration := maxi(int(absf(float(distance)) * 1000.0 / speed), 1)
	var closed := Vector3.ZERO
	var open := closed
	open.y += distance
	if spawnflags & DOOR_START_OPEN:
		# SP_func_door_rotating swaps the positions of a START_OPEN door.
		closed = open
		open = Vector3.ZERO
	var state := State.POS1
	var trajectory_time := 0
	var think_at := -1
	var snapshot_frame := MoverPhase.frame_at_or_before(level_time_ms)
	if use_times.is_empty() or snapshot_frame < use_times[0]:
		return closed
	var use_index := 0
	var frame := use_times[0]
	while frame <= snapshot_frame:
		# G_RunFrame: the mover's leg ends, then its think runs.
		if state == State.OPENING and frame >= trajectory_time + duration:
			state = State.POS2
			if returns:
				think_at = frame + wait_ms
		elif state == State.CLOSING and frame >= trajectory_time + duration:
			state = State.POS1
		if think_at >= 0 and think_at <= frame:
			think_at = -1
			state = State.CLOSING
			trajectory_time = frame
		# Client thinks run after the frame, at its level time, and reach the snapshot
		# of the next frame; a use on the snapshot frame itself is not yet visible.
		while frame < snapshot_frame and use_index < use_times.size() and use_times[use_index] <= frame:
			use_index += 1
			match state:
				State.POS1:
					open = _open_angles(door, closed, distance, spawnflags, activator_origin)
					state = State.OPENING
					# "start moving 50 msec later, because if this was player
					# triggered, level.time hasn't been advanced yet"
					trajectory_time = frame + 50
				State.POS2:
					if returns:
						think_at = frame + wait_ms
					else:
						state = State.CLOSING
						trajectory_time = frame
				State.CLOSING:
					var partial := mini(frame - trajectory_time, duration)
					state = State.OPENING
					trajectory_time = frame - (duration - partial)
				State.OPENING:
					var partial_up := mini(frame - trajectory_time, duration)
					state = State.CLOSING
					trajectory_time = frame - (duration - partial_up)
		frame = MoverPhase.frame_at_or_after(frame + 1)
	var elapsed := clampi(level_time_ms - trajectory_time, 0, duration)
	var fraction := float(elapsed) / float(duration)
	match state:
		State.POS2:
			return open
		State.OPENING:
			return closed + MoverPhase.angles_subtract(open, closed) * fraction
		State.CLOSING:
			return open + MoverPhase.angles_subtract(closed, open) * fraction
	return closed


## Use_BinaryMover's choice of side, for a door that is not ONE_WAY.
static func _open_angles(door: Dictionary, closed: Vector3, distance: int, spawnflags: int, activator: Vector3) -> Vector3:
	var axis := 1
	if spawnflags & DOOR_ROTATING_X_AXIS:
		axis = 2
	elif spawnflags & DOOR_ROTATING_Y_AXIS:
		axis = 0
	var open := closed
	if spawnflags & DOOR_ROTATING_ONE_WAY:
		open[axis] += distance
		return open
	var mins: Vector3 = door.mins
	var maxs: Vector3 = door.maxs
	var origin: Vector3 = door.origin
	var space := maxs - mins
	var along := 1 if space.y < space.x else 0
	var across := 0 if along == 1 else 1
	var short_positive := maxs[across] < -mins[across]
	var direction := 1.0
	if along == 1:
		if activator[along] > origin[along]:
			direction = 1.0 if short_positive else -1.0
		else:
			direction = -1.0 if short_positive else 1.0
	else:
		if activator[along] > origin[along]:
			direction = -1.0 if short_positive else 1.0
		else:
			direction = 1.0 if short_positive else -1.0
	open[axis] += direction * distance
	return open


## The level times a player standing in `trigger` from `touch_time_ms` uses its
## targets, up to `level_time_ms`: multi_trigger fires, then multi_wait clears its
## nextthink on the first frame at or past `wait` seconds later, and the next client
## think touches it again.
static func trigger_use_times(trigger_fields: Dictionary, touch_time_ms: int, level_time_ms: int) -> Array[int]:
	var times: Array[int] = []
	var wait_s := str(trigger_fields.get("wait", "0.5")).to_float()
	var first := MoverPhase.frame_at_or_before(touch_time_ms)
	if first < 0:
		first = 0
	var use := first
	while use <= level_time_ms:
		times.append(use)
		if wait_s <= 0.0:
			break
		use = MoverPhase.frame_at_or_after(use + int(wait_s * 1000.0))
	return times


## Whether the standing player whose eye is at `eye` overlaps a trigger with the
## given source-space bounds.
static func player_touches(eye: Vector3, trigger_bounds: AABB) -> bool:
	var origin := eye - Vector3(0, 0, VIEWHEIGHT)
	var player := AABB(origin + PLAYER_MINS, PLAYER_MAXS - PLAYER_MINS)
	return player.intersects(trigger_bounds.abs())
