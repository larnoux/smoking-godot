# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Choose exactly one tick owner, either the session or the host. A refused build retains
## its partial objects until the caller disposes them. An abandoned build returns
## already disposed.

const PROFILE_LOCAL: StringName = &"local"
const PROFILE_SERVER: StringName = &"server"

## "" for a match that started; otherwise the refusing step's own token.
var error: String = ""
var failed_step: StringName = &""
## Hooks and loading stages included. The last entry of a failed build is where it stopped.
var steps: PackedStringArray = PackedStringArray()
var profile: StringName = &""
var parent: Node3D = null
var is_map: bool = false
## `parent` itself, or the child the world step made.
var world_root: Node3D = null
## What `dispose` frees of the world; a view a hook added later is the host's.
var world_nodes: Array[Node] = []
var arena: RefCounted = null
## Null until the config step succeeded.
var config: RefCounted = null
var session: Node3D = null
## Null on a box fixture and on a map without a reader.
var interactions: Node = null
## A warning, never a failed start. "" when visibility was installed as asked.
var visibility_error: String = ""
var hooks: RefCounted = null
## Microseconds.
var timing: Dictionary = {"world_us": 0, "settle_us": 0, "navigation_us": 0, "participants_us": 0, "visibility_us": 0}

var _disposed: bool = false


func is_ok() -> bool:
	return error.is_empty() and not _disposed and is_instance_valid(session)


func is_disposed() -> bool:
	return _disposed


## `session`, `host` (somebody must call `step`) or `none`.
func tick_owner() -> StringName:
	if _disposed or not is_instance_valid(session):
		return &"none"
	return &"session" if session.is_physics_processing() else &"host"


func pause(value: bool) -> void:
	if is_ok():
		session.pause_match(value)


## Nothing is rebuilt.
func restart() -> void:
	if is_ok():
		session.restart_match()


## False, and nothing advanced, when there is no started match or the session steps itself.
func step(delta: float) -> bool:
	if not is_ok() or session.is_physics_processing():
		return false
	session.advance_simulation(delta)
	return true


## Refuses on the server profile, where the host is the clock.
func set_ticking(enabled: bool) -> bool:
	if profile != PROFILE_LOCAL or _disposed or not is_instance_valid(session):
		return false
	session.set_physics_process(enabled)
	return true


## Frees what the builder created and nothing else: the session, the interactions, then
## the world. Safe after a failed build, after the parent was freed, and repeatedly.
## The arena's `release` runs on the server profile only.
func dispose() -> void:
	# This guard and the references cleared at the end each make a second call a no-op.
	if _disposed:
		return
	_disposed = true
	if is_instance_valid(session):
		session.set_physics_process(false)
	if hooks != null and hooks.has_method(&"disposing"):
		hooks.call(&"disposing", self)
	_free_node(session)
	session = null
	_free_node(interactions)
	interactions = null
	if profile == PROFILE_SERVER and arena != null and arena.has_method(&"release"):
		arena.call(&"release")
	arena = null
	for index: int in world_nodes.size():
		_free_node(world_nodes[index])
	world_nodes.clear()
	world_root = null
	parent = null
	config = null
	hooks = null


## Untyped: a freed instance may not be passed where a `Node` is declared.
func _free_node(candidate: Variant) -> void:
	if not is_instance_valid(candidate):
		return
	var node: Node = candidate as Node
	if node == null or node.is_queued_for_deletion():
		return
	if node.get_parent() != null:
		node.get_parent().remove_child(node)
	node.queue_free()
