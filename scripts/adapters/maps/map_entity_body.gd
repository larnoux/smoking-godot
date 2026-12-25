extends Node3D
## Geometry adapter: authoritative state remains in MapEntityWorld. Draws movers
## between ticks, or at the host's draw clock, and keeps colliders on the tick pose.

const SourceAxes = preload("res://scripts/domain/space/source_axes.gd")

var entity_id := ""
var source_fields: Dictionary = {}
var bounds_source := AABB()
var initial_transform := Transform3D.IDENTITY
var material_hint := "unknown"
var trigger_shapes: Array[Shape3D] = []
## What apply_state last applied, so a still entity costs nothing.
var _applied: bool = false
var _applied_offset := Vector3.ZERO
var _applied_angles := Vector3.ZERO
var _applied_broken: bool = false
## A tick applies its state more than once, so the previous pose moves on only when
## the physics frame does.
var _previous_offset := Vector3.ZERO
var _previous_angles := Vector3.ZERO
var _pose_frame: int = -1
## With previous and applied, every pose the draw clock's two ticks can need.
var _older_offset := Vector3.ZERO
var _older_angles := Vector3.ZERO
var _previous_frame: int = -1
var _applied_moving: bool = false
var _previous_moving: bool = false
## On the draw clock a moment before or inside a snap's tick is drawn at that tick.
var _moved_frame: int = -1
var _snap_frame: int = -1
## Set while the node's transform is a drawn pose, not the one `apply_state` wrote.
var _tweening: bool = false
var draws_between_ticks: bool = true
## `trap_AdjustAreaPortalState` opens not yet closed: +1 on leaving the first position
## (g_mover.c:814), -1 on reaching it (g_mover.c:707). A reset reaches it with no call
## (g_mover.c:974), so a door reset while open holds its portal open for the map.
var portal_holds: int = 0
var _left_first_position: bool = false

## Copies of `draw_clock.gd`'s: an adapter may not import presentation.
const DRAW_CLOCK_META: StringName = &"perf_pace_draw_clock"
const DRAW_CLOCK_DEPTH_TICKS: int = 2
## A move ending at rest continues a travel when no longer than this many times the
## previous tick's step, in source units and degrees, give or take the slack.
const STOP_STEP_RATIO: float = 2.0
const STOP_STEP_SLACK: float = 0.001
const PHYSICS_BEFORE_THE_MATCH: int = -1000

static func to_godot(source: Vector3) -> Vector3:
	return SourceAxes.to_port(source, 32.0)

static func to_source(point: Vector3) -> Vector3:
	return SourceAxes.to_source(point, 32.0)

static func angle_basis(angles: Vector3) -> Basis:
	# Conjugate the source right-handed yaw/pitch/roll rotation into (-x,z,y).
	var conversion := Basis(Vector3.LEFT, Vector3.BACK, Vector3.UP)
	var source := Basis(Vector3(0, 0, 1), deg_to_rad(angles.y)) * Basis(Vector3(0, 1, 0), deg_to_rad(angles.x)) * Basis(Vector3(1, 0, 0), deg_to_rad(angles.z))
	return conversion * source * conversion.inverse()

func configure(id: String, fields: Dictionary, bounds: AABB) -> void:
	entity_id = id
	source_fields = fields.duplicate(true)
	bounds_source = bounds
	initial_transform = transform
	process_physics_priority = PHYSICS_BEFORE_THE_MATCH
	set_physics_process(false)
	_tag_colliders(self)

func proposed_transform(offset: Vector3, angles: Vector3) -> Transform3D:
	return Transform3D(initial_transform.basis * angle_basis(angles), initial_transform.origin + to_godot(offset))


## The simulated pose, which between ticks is not the drawn one.
func applied_pose() -> Dictionary:
	return {"offset_source": _applied_offset, "angles_source": _applied_angles}


func simulated_transform() -> Transform3D:
	return proposed_transform(_applied_offset, _applied_angles)

func apply_state(state: RefCounted) -> void:
	var broken: bool = state.broken
	var status: String = state.status
	_note_portal_holds(state, status)
	# A periodic mover (`map_entity_rules.gd` STATUS_PERIODIC) is always on its way somewhere.
	var moving: bool = status == "opening" or status == "closing" or status == "periodic"
	var frame: int = Engine.get_physics_frames()
	if frame != _pose_frame:
		_older_offset = _previous_offset
		_older_angles = _previous_angles
		_previous_offset = _applied_offset
		_previous_angles = _applied_angles
		_previous_frame = _pose_frame
		_previous_moving = _applied_moving
		_pose_frame = frame
	_applied_moving = moving
	_note_step(state.offset_source, state.angles_source, moving, frame)
	var unchanged: bool = _applied and state.offset_source == _applied_offset and state.angles_source == _applied_angles and broken == _applied_broken
	var drawing: bool = (moving or _settling(frame)) and _applied and draws_between_ticks
	set_process(drawing)
	# Off the frame it stops being drawn only when nothing is left to put back.
	set_physics_process(drawing or _tweening)
	if unchanged and not _tweening:
		return
	transform = proposed_transform(state.offset_source, state.angles_source)
	_tweening = false
	# Only `broken` changes these, and a spinner gets here every tick.
	if not _applied or broken != _applied_broken:
		visible = not broken
		_set_collision_enabled(self, not broken)
	_applied = true
	_applied_offset = state.offset_source
	_applied_angles = state.angles_source
	_applied_broken = broken


## `moverState != MOVER_POS1`. Arriving by travel runs the whole travel; a reset leaves
## none, which tells the two apart. A reset START_OPEN door also reads as travelled.
func _note_portal_holds(state: RefCounted, status: String) -> void:
	var left: bool = status != state.initial_status
	if left == _left_first_position:
		return
	_left_first_position = left
	if left:
		portal_holds += 1
	elif state.travel_elapsed_ms == state.travel_duration_ms:
		portal_holds -= 1


## The colliders share the meshes' node, so a drawn pose moves them too; this puts the
## tick's pose back before the match ticks (`PHYSICS_BEFORE_THE_MATCH`).
func _physics_process(_delta: float) -> void:
	if _tweening:
		transform = simulated_transform()
		_tweening = false


## Draws a mover part way through the tick, by the physics fraction or at the draw
## clock's moment, so a door does not judder against the interpolated camera. Writes
## no state.
func _process(_delta: float) -> void:
	if not _applied:
		return
	var clock: Object = _draw_clock()
	if clock != null:
		_draw_on_clock(clock)
		return
	if not _applied_moving:
		# Still settling when the clock went off: drawn on the tick.
		_settle()
		return
	var fraction: float = Engine.get_physics_interpolation_fraction()
	transform = proposed_transform(
		_previous_offset.lerp(_applied_offset, fraction),
		_previous_angles.lerp(_applied_angles, fraction))
	_tweening = true


## `behind` ticks behind the last physics tick, as `match_presenter.place_bodies_behind`
## draws a body, so doors, bodies and camera share one moment per frame.
func _draw_on_clock(clock: Object) -> void:
	var last: int = Engine.get_physics_frames()
	var behind: float = clampf(float(clock.call(&"behind_now", get_tree())), 0.0, float(DRAW_CLOCK_DEPTH_TICKS))
	if not _applied_moving and (_moved_frame <= _snap_frame or float(last) - behind >= float(_moved_frame)):
		_settle()
		return
	var segment: int = clampi(ceili(behind) - 1, 0, DRAW_CLOCK_DEPTH_TICKS - 1)
	var tick: int = last - segment
	var t: float = float(segment + 1) - behind
	if tick <= _snap_frame:
		tick = _snap_frame
		t = 1.0
	transform = proposed_transform(
		_offset_at(tick - 1).lerp(_offset_at(tick), t),
		_angles_at(tick - 1).lerp(_angles_at(tick), t))
	_tweening = true


## The pose this held at the end of physics frame `frame`: the newest of the three kept
## that was set on or before it.
func _offset_at(frame: int) -> Vector3:
	if frame >= _pose_frame:
		return _applied_offset
	return _previous_offset if frame >= _previous_frame else _older_offset


func _angles_at(frame: int) -> Vector3:
	if frame >= _pose_frame:
		return _applied_angles
	return _previous_angles if frame >= _previous_frame else _older_angles


func _settle() -> void:
	transform = simulated_transform()
	_tweening = false
	set_process(false)


## Whether a mover left at rest still has travel to draw on the draw clock. Off the
## clock a mover at rest is drawn on its tick.
func _settling(frame: int) -> bool:
	return _moved_frame > _snap_frame and _moved_frame > frame - DRAW_CLOCK_DEPTH_TICKS and _draw_clock() != null


## Tells a travel's last step from a snap (a reset, or the first apply): a travel is
## linear and its last step is cut short, so a step ending at rest after a moving tick
## and within STOP_STEP_RATIO of that tick's step continues the travel.
func _note_step(offset: Vector3, angles: Vector3, moving: bool, frame: int) -> void:
	if not _applied:
		_moved_frame = frame
		_snap_frame = frame
		return
	if offset == _applied_offset and angles == _applied_angles:
		return
	_moved_frame = frame
	if moving:
		return
	var travelled: bool = _previous_moving and _previous_frame == frame - 1 \
		and offset.distance_to(_previous_offset) <= STOP_STEP_RATIO * _previous_offset.distance_to(_older_offset) + STOP_STEP_SLACK \
		and angles.distance_to(_previous_angles) <= STOP_STEP_RATIO * _previous_angles.distance_to(_older_angles) + STOP_STEP_SLACK
	if not travelled:
		_snap_frame = frame


## Null while no draw clock is active.
func _draw_clock() -> Object:
	var tree: SceneTree = get_tree() if is_inside_tree() else null
	if tree == null or not tree.has_meta(DRAW_CLOCK_META):
		return null
	var held: Variant = tree.get_meta(DRAW_CLOCK_META)
	return (held as WeakRef).get_ref() as Object if held is WeakRef else null

func _tag_colliders(node: Node) -> void:
	if node is CollisionObject3D:
		node.set_meta("map_entity_id", entity_id)
	for child: Node in node.get_children(): _tag_colliders(child)

func _set_collision_enabled(node: Node, enabled: bool) -> void:
	if node is StaticBody3D:
		node.collision_layer = 1 if enabled else 0
	for child: Node in node.get_children(): _set_collision_enabled(child, enabled)

func overlaps_player_at(motion: Dictionary, player: CharacterBody3D) -> bool:
	var next_transform := proposed_transform(motion.offset_source, motion.angles_source)
	var global_next := get_parent_node_3d().global_transform * next_transform
	return _overlaps_shapes(self, global_next, player)

func _overlaps_shapes(node: Node, global_next: Transform3D, player: CharacterBody3D) -> bool:
	if node is CollisionShape3D and node.shape != null:
		var query := PhysicsShapeQueryParameters3D.new()
		query.shape = node.shape
		query.transform = global_next * global_transform.affine_inverse() * node.global_transform
		query.collision_mask = 2
		query.margin = 0.001
		for hit: Dictionary in player.get_world_3d().direct_space_state.intersect_shape(query, 8):
			if hit.collider == player: return true
	for child: Node in node.get_children():
		if _overlaps_shapes(child, global_next, player): return true
	return false
