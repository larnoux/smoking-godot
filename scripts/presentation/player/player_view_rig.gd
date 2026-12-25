extends RefCounted
## What the person looking through a body sees of it: the camera, its smoothing, the
## first-person legs, the gun's bob and the aim debug view. The body cannot name this file
## (an adapter may not import presentation), so it holds the rig as a plain object and
## calls it by name. Every node keeps the name and place among the body's children it had
## when the body built it, so node paths and the order inside a tick are unchanged. A body
## with no rig builds none of it, as a server's participant needs none.

const FirstPersonLegsView = preload("res://scripts/presentation/characters/first_person_legs_view.gd")
const ViewSmoothing = preload("res://scripts/presentation/player/first_person_view_smoothing.gd")
const AimDebugView = preload("res://scripts/presentation/aim/aim_debug_view.gd")
const AimModeCycle = preload("res://scripts/domain/aim/aim_mode_cycle.gd")
const FirstPersonBob = preload("res://scripts/presentation/player/first_person_bob.gd")
const LEGS_NODE_NAME := "FirstPersonLegs"
const AIM_DEBUG_NODE_NAME := "BoxedAimDebug"
const CAMERA_NODE_NAME := "FirstPersonCamera"
const COLLIDER_NODE_NAME := "PlayerCollider"

var _body: Node3D
var _camera: Camera3D
## False when the body's scene carried the camera, which `detach` then leaves.
var _built_camera: bool = false
var _legs: Node3D
var _aim_debug: Node3D
var _legs_rest_position: Vector3 = Vector3.ZERO
var _bob: RefCounted = FirstPersonBob.new()


## `body` must have `attach_view` and holds the only reference needed.
static func attach_to(body: Node3D) -> RefCounted:
	var rig: RefCounted = new()
	# Another kind of view is left to `attach_view`, which only replaces it.
	var current: Object = body.call("attached_view")
	if current != null and current.get_script() == rig.get_script():
		current.call("detach")
	rig.call("_bind", body)
	body.call("attach_view", rig)
	return rig


func _bind(body: Node3D) -> void:
	_body = body
	var stale: Node = body.get_node_or_null(AIM_DEBUG_NODE_NAME)
	if stale != null:
		body.remove_child(stale)
		stale.queue_free()
	_camera = body.get_node_or_null(CAMERA_NODE_NAME) as Camera3D
	if _camera != null:
		return
	_camera = Camera3D.new()
	_camera.name = CAMERA_NODE_NAME
	body.add_child(_camera)
	_built_camera = true
	# Where the body's own camera stood: straight after the collider.
	var collider: Node = body.get_node_or_null(COLLIDER_NODE_NAME)
	if collider != null and _camera.get_index() != collider.get_index() + 1:
		body.move_child(_camera, collider.get_index() + 1)


## The body poses it.
func camera() -> Camera3D:
	return _camera if is_instance_valid(_camera) else null


func make_view_smoothing() -> RefCounted:
	return ViewSmoothing.new()


## Removes the nodes from the tree at once, so a rig attached in the same frame finds the
## names free.
func detach() -> void:
	if is_instance_valid(_legs):
		if _legs.get_parent() != null:
			_legs.get_parent().remove_child(_legs)
		_legs.queue_free()
	_legs = null
	if is_instance_valid(_aim_debug):
		if _aim_debug.get_parent() != null:
			_aim_debug.get_parent().remove_child(_aim_debug)
		_aim_debug.queue_free()
	_aim_debug = null
	if _built_camera and is_instance_valid(_camera):
		if _camera.get_parent() != null:
			_camera.get_parent().remove_child(_camera)
		_camera.queue_free()
	_camera = null
	if is_instance_valid(_body) and _body.call("attached_view") == self:
		_body.call("detach_view")
	_body = null


func legs() -> Node3D:
	return _legs if is_instance_valid(_legs) else null


## The F1 order; here because every file the body names joins the map bundle key.
func next_aim_mode(mode: String) -> String:
	return AimModeCycle.next(mode)


## The match HUD shows a short notice naming the mode.
func aim_mode_changed(mode: String) -> void:
	AimModeCycle.announce(mode)


## A pass-through: the simulated pose is already the dynamic one. The body still calls these
## four and asks for this one before it allows the mode.
func dynamic_aim_pose(pose: Dictionary, _lead: Vector2) -> Dictionary:
	return pose


## The stock inertia is the command provider's (`dynamic_aim_input.gd`).
func dynamic_aim_advance(_turn: Vector2, _delta: float, _ads: float) -> void:
	pass


func dynamic_aim_reset() -> void:
	pass


func dynamic_aim_state() -> RefCounted:
	return null


func aim_debug_view() -> Node3D:
	return _aim_debug if is_instance_valid(_aim_debug) else null


## `visuals_only`: only whether the overlay may be drawn changed (death view, spectating, a
## menu, F7). The view is built the first time boxed aim is on.
func aim_debug_changed(visuals_only: bool) -> void:
	if not is_instance_valid(_body):
		return
	var facts: Dictionary = _body.call("aim_debug_facts")
	if visuals_only:
		if is_instance_valid(_aim_debug):
			_aim_debug.call("set_visuals_visible", facts.shown)
		return
	if bool(facts.boxed) and _aim_debug == null:
		_aim_debug = AimDebugView.new() as Node3D
		_aim_debug.name = AIM_DEBUG_NODE_NAME
		_body.add_child(_aim_debug)
		_aim_debug.call("configure", _body)
		_aim_debug.call("set_visuals_visible", facts.shown)
	if is_instance_valid(_aim_debug):
		_aim_debug.call("set_aim_visible", facts.boxed, facts.line)
		_aim_debug.call("set_indicators", facts.box, facts.marker)


## `shown`: somebody looks through this body's current camera now; only then are legs drawn.
## The body does not repeat a `false`: hidden stays hidden until a tick says `true`.
func tick_advanced(
	delta: float, shown: bool, body_basis: Basis, velocity: Vector3, crouched: bool,
	walk_held: bool, pitch: float, fakes_eye_pivot: bool
) -> void:
	if not shown:
		if is_instance_valid(_legs):
			_legs.visible = false
		return
	# The gun's bob first, so a rig whose legs model is missing still bobs.
	_bob.call("tick", _body, delta, velocity, crouched, walk_held)
	if _legs == null:
		_legs = FirstPersonLegsView.new() as Node3D
		_legs.name = LEGS_NODE_NAME
		_body.add_child(_legs)
		_legs_rest_position = _legs.position
		_legs.call("configure", "wq_male1", "blue")
	_legs.visible = bool(_legs.get("ready_original"))
	if not _legs.visible:
		return
	# The legs only stand in for the neck pivot while the camera refuses to take
	# it; both at once and they fall out of the bottom of the screen.
	_legs.call("set_fake_eye_pivot", fakes_eye_pivot)
	var local_velocity := body_basis.inverse() * velocity
	_legs.call("apply_pose", local_velocity, crouched, walk_held, pitch)
	_legs.call("advance_visual", roundi(delta * 1000.0))


func hide_legs() -> void:
	if is_instance_valid(_legs):
		_legs.visible = false


## The source of `registered_weapon_view.gd` `weapon_bob_source`.
func weapon_bob() -> Dictionary:
	return _bob.call("weapon_frame", Engine.get_physics_interpolation_fraction())


## A respawn: the bob's cycle restarts too.
func reset_legs() -> void:
	_bob.call("reset")
	if is_instance_valid(_legs):
		_legs.call("reset_view")


## Follows the camera's offset for this rendered frame; `Vector3.ZERO` puts them back where
## anything simulated must find them.
func offset_legs(offset: Vector3) -> void:
	if not is_instance_valid(_legs):
		return
	var placed: Vector3 = _legs_rest_position + offset
	if _legs.position != placed:
		_legs.position = placed
