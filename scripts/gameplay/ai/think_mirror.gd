extends RefCounted
## Bot queries use static copies with live shape RIDs and instance IDs in an unstepped space.
## Only the main thread may sync it, and only after joining the previous batch.

const MapEntityBody = preload("res://scripts/adapters/maps/map_entity_body.gd")
## Its copy lives in the session's subtree, which the walk skips, so it is taken by name.
const ShotWorld = preload("res://scripts/adapters/weapons/shot_world.gd")

## World 1, actors and missiles 2, gatling columns 4, corpses 8; no think-path mask reaches past 15.
const THINK_LAYERS: int = 0xF

## Set by the driver while a batch runs: every write path refuses and counts in `refused_writes`.
var in_flight: bool = false
var refused_writes: int = 0
var bodies_created: int = 0
## `build` primes once as well, so a mirror that keeps the order holds `primes == syncs + 1`.
var syncs: int = 0
var primes: int = 0
var primes_off_main: int = 0
var shape_edits_between_syncs: int = 0
var window_shape_edits: int = 0
var skipped_dynamic: int = 0
var skipped_dynamic_on_think_layers: int = 0
var pool_high_water: int = 0
var last_sync_us: int = 0
var sync_us_total: int = 0
var build_us: int = 0
## `ThinkSpace.rid_map` while a batch runs.
var rid_map: Dictionary = {}
var _shot_world: Dictionary = {}
## A test's switches for its negative controls; never set in the game. `recycle` off frees a gone
## transient's body and makes a new one each time.
var skip_movers: bool = false
var skip_actor_pose: bool = false
var skip_transients: bool = false
var skip_prime: bool = false
var recycle: bool = true

var _space: RID = RID()
var _state: PhysicsDirectSpaceState3D = null
var _world: World3D = null
var _transient_source: Callable = Callable()
var _prime_query: PhysicsRayQueryParameters3D = null
var _sequence: int = 0
var _last_sync_sequence: int = -1
var _last_prime_sequence: int = -1
## [live node, mirror body, layer written, live rid, shapes] for every static.
var _statics: Array = []
var _actors: Array = []
var _movers: Array = []
## Live instance id -> entry.
var _transients: Dictionary = {}
## Bodies in the space with no shapes and layer 0, ready for the next transient.
var _pool: Array[RID] = []
## [shape RID, data at the last sync] for every actor and transient shape.
var _window_shapes: Array = []
var _bodies: Array[RID] = []


## `sources`: `root` (walked for statics and movers), `skip` (subtrees the walk leaves out), `actors`
## (the slots in roster order) and `transients` (a Callable answering the transient bodies now).
## Answers "" or why it could not be built.
func build(world: World3D, sources: Dictionary) -> String:
	if _refused():
		return "in_flight"
	if _space.is_valid():
		return "already_built"
	if world == null:
		return "no_world"
	var began: int = Time.get_ticks_usec()
	_world = world
	_space = PhysicsServer3D.space_create()
	PhysicsServer3D.space_set_active(_space, false)
	_state = PhysicsServer3D.space_get_direct_state(_space)
	if _state == null:
		PhysicsServer3D.free_rid(_space)
		_space = RID()
		return "no_direct_state"
	_prime_query = PhysicsRayQueryParameters3D.create(Vector3(0.0, 4096.0, 0.0), Vector3(0.0, -4096.0, 0.0), THINK_LAYERS)
	_transient_source = sources.get("transients", Callable()) as Callable
	var skip: Dictionary = {}
	for node: Variant in sources.get("skip", []) as Array:
		if node is Node:
			skip[(node as Node).get_instance_id()] = true
	var actors: Array = sources.get("actors", []) as Array
	for actor: Variant in actors:
		if actor is Node:
			skip[(actor as Node).get_instance_id()] = true
	if _transient_source.is_valid():
		for live: Variant in _transient_source.call() as Array:
			if live is Node:
				skip[(live as Node).get_instance_id()] = true
	var root: Node = sources.get("root") as Node
	if root != null:
		_walk(root, skip, null)
	_take_shot_world()
	for actor: Variant in actors:
		var live: CharacterBody3D = actor as CharacterBody3D
		if live == null:
			continue
		var entry: Dictionary = _entry(live, _new_body())
		_write_shapes(entry, _shapes_of(live))
		_write_layer(entry, live.collision_layer)
		_write_transform(entry, _server_transform(live))
		_attach(entry)
		_actors.append(entry)
	build_us = Time.get_ticks_usec() - began
	_last_sync_sequence = _next_sequence()
	prime()
	return ""


func is_built() -> bool:
	return _space.is_valid()


## Fetched on the main thread at `build`: the server wrapper refuses it off the main thread.
func state() -> PhysicsDirectSpaceState3D:
	return _state if _space.is_valid() else null


func space() -> RID:
	return _space


## On the main thread, right before a batch starts.
func sync() -> void:
	if _refused() or not _space.is_valid():
		return
	var began: int = Time.get_ticks_usec()
	for entry: Array in _statics:
		# Assigning a freed static to a typed variable is a script error that would end the sync here
		# (the bullets' copy of the world body is freed with its map).
		var layer: int = 0
		if is_instance_valid(entry[0]) and (entry[0] as Node).is_inside_tree():
			layer = (entry[0] as CollisionObject3D).collision_layer
		if layer != int(entry[2]):
			PhysicsServer3D.body_set_collision_layer(entry[1], layer)
			entry[2] = layer
	_take_shot_world()
	_window_shapes.clear()
	for entry: Dictionary in _actors:
		var live: CharacterBody3D = entry.live as CharacterBody3D
		if not is_instance_valid(live):
			_write_layer(entry, 0)
			continue
		_write_shapes(entry, _shapes_of(live))
		_write_layer(entry, live.collision_layer)
		if not skip_actor_pose:
			_write_transform(entry, _server_transform(live))
		_note_shapes(entry, true)
	if not skip_movers:
		for entry: Dictionary in _movers:
			var live: CollisionObject3D = entry.live as CollisionObject3D
			if not is_instance_valid(live) or not live.is_inside_tree():
				_write_layer(entry, 0)
				continue
			_write_layer(entry, live.collision_layer)
			_write_transform(entry, _mover_transform(entry))
	_sync_transients()
	syncs += 1
	_last_sync_sequence = _next_sequence()
	if not skip_prime:
		prime()
	last_sync_us = Time.get_ticks_usec() - began
	sync_us_total += last_sync_us


## Jolt optimises its broadphase lazily on the first query after a write; that query must not be a
## worker's. Refused off the main thread.
func prime() -> void:
	if _refused() or _state == null:
		return
	if OS.get_thread_caller_id() != OS.get_main_thread_id():
		primes_off_main += 1
		return
	_state.intersect_ray(_prime_query)
	primes += 1
	_last_prime_sequence = _next_sequence()


func primed() -> bool:
	return _last_prime_sequence > _last_sync_sequence


## At the join, on the main thread, before `in_flight` is cleared: the actor and transient shapes
## whose data changed while the batch was in flight.
func verify_window() -> int:
	var changed: int = 0
	for pair: Array in _window_shapes:
		var shape: RID = pair[0]
		if shape.is_valid() and PhysicsServer3D.shape_get_data(shape) != pair[1]:
			changed += 1
	window_shape_edits += changed
	return changed


func release() -> void:
	if _refused():
		return
	for body: RID in _bodies:
		PhysicsServer3D.free_rid(body)
	_bodies.clear()
	if _space.is_valid():
		PhysicsServer3D.free_rid(_space)
	_space = RID()
	_state = null
	_statics.clear()
	_actors.clear()
	_movers.clear()
	_transients.clear()
	_pool.clear()
	_window_shapes.clear()
	rid_map.clear()
	_shot_world = {}


func stats() -> Dictionary:
	return {
		"syncs": syncs, "primes": primes, "primes_off_main": primes_off_main, "refused_writes": refused_writes,
		"bodies_created": bodies_created, "bodies": _bodies.size(), "statics": _statics.size(), "actor_slots": _actors.size(),
		"movers": _movers.size(), "transients": _transients.size(), "pool_free": _pool.size(), "pool_high_water": pool_high_water,
		"skipped_dynamic": skipped_dynamic, "skipped_dynamic_on_think_layers": skipped_dynamic_on_think_layers,
		"shape_edits_between_syncs": shape_edits_between_syncs, "window_shape_edits": window_shape_edits,
		"build_us": build_us, "last_sync_us": last_sync_us, "sync_us_total": sync_us_total,
	}


## What `bodies_created` holds before any transient.
func fixed_body_count() -> int:
	return _statics.size() + _actors.size() + _movers.size()


## `{"source": the mirror body of the world body}` while a copy is in force live and this space holds
## both, else empty, so a mirror without the copy never loses the world body's walls. As fresh as the
## last `build` or `sync`.
func shot_world() -> Dictionary:
	return _shot_world


func mirror_of(live: CollisionObject3D) -> RID:
	if live == null:
		return RID()
	return rid_map.get(live.get_rid(), RID()) as RID


func _refused() -> bool:
	if in_flight:
		refused_writes += 1
	return in_flight


func _next_sequence() -> int:
	_sequence += 1
	return _sequence


## `entity` is the map entity whose colliders these are, or null.
func _walk(node: Node, skip: Dictionary, entity: Node3D) -> void:
	if skip.has(node.get_instance_id()):
		return
	var here: Node3D = entity
	if entity == null and node.get_script() == MapEntityBody:
		here = node as Node3D
	if node is CollisionObject3D:
		_take(node as CollisionObject3D, here)
	for child: Node in node.get_children():
		_walk(child, skip, here)


func _take(live: CollisionObject3D, entity: Node3D) -> void:
	if live is Area3D or live.get_world_3d() != _world:
		return
	if live is RigidBody3D or live is PhysicalBone3D:
		skipped_dynamic += 1
		if live.collision_layer & THINK_LAYERS != 0:
			skipped_dynamic_on_think_layers += 1
		return
	if not (live is StaticBody3D or live is CharacterBody3D):
		return
	var body: RID = _new_body()
	if entity != null:
		var entry: Dictionary = _entry(live, body)
		entry["entity"] = entity
		entry["chain"] = _chain(entity, live)
		_write_shapes(entry, _shapes_of(live))
		_write_layer(entry, live.collision_layer)
		_write_transform(entry, _mover_transform(entry))
		_attach(entry)
		_movers.append(entry)
		return
	for item: Array in _shapes_of(live):
		PhysicsServer3D.body_add_shape(body, (item[0] as Shape3D).get_rid(), item[1] as Transform3D)
	PhysicsServer3D.body_set_collision_layer(body, live.collision_layer)
	PhysicsServer3D.body_set_state(body, PhysicsServer3D.BODY_STATE_TRANSFORM, live.global_transform)
	PhysicsServer3D.body_attach_object_instance_id(body, live.get_instance_id())
	PhysicsServer3D.body_set_space(body, _space)
	# The shapes are held by the entry, so a freed node cannot free one a mirror body still uses.
	_statics.append([live, body, live.collision_layer, live.get_rid(), _shapes_of(live)])
	rid_map[live.get_rid()] = body


## A copy made after `build` is taken at the next `sync`; a gone one is switched off by the statics
## loop like any other static.
func _take_shot_world() -> void:
	_shot_world = {}
	var copy: StaticBody3D = ShotWorld.copy_of(_world)
	if copy == null:
		return
	if not rid_map.has(copy.get_rid()):
		_take(copy, null)
	var source: RID = ShotWorld.source_rid(_world)
	if rid_map.has(source) and rid_map.has(copy.get_rid()):
		_shot_world = {"source": rid_map[source] as RID}


## Static, never kinematic: a kinematic body in an unstepped space never takes its new transform.
func _new_body() -> RID:
	var body: RID = PhysicsServer3D.body_create()
	bodies_created += 1
	_bodies.append(body)
	PhysicsServer3D.body_set_mode(body, PhysicsServer3D.BODY_MODE_STATIC)
	PhysicsServer3D.body_set_collision_mask(body, 0)
	return body


func _entry(live: CollisionObject3D, body: RID) -> Dictionary:
	return {"live": live, "live_rid": live.get_rid(), "body": body, "layer": -1, "transform": null, "shapes": [], "data": []}


func _attach(entry: Dictionary) -> void:
	PhysicsServer3D.body_attach_object_instance_id(entry.body, (entry.live as Object).get_instance_id())
	PhysicsServer3D.body_set_space(entry.body, _space)
	rid_map[entry.live_rid] = entry.body


## [Shape3D, local transform] for every enabled shape, in owner order.
static func _shapes_of(live: CollisionObject3D) -> Array:
	var out: Array = []
	for owner_value: Variant in live.get_shape_owners():
		var owner_id: int = int(owner_value)
		if live.is_shape_owner_disabled(owner_id):
			continue
		var local: Transform3D = live.shape_owner_get_transform(owner_id)
		for index: int in live.shape_owner_get_shape_count(owner_id):
			var shape: Shape3D = live.shape_owner_get_shape(owner_id, index)
			if shape != null:
				out.append([shape, local])
	return out


## Only the transforms that moved when the same shapes are in the same order, else all again.
func _write_shapes(entry: Dictionary, shapes: Array) -> void:
	var held: Array = entry.shapes
	var same: bool = held.size() == shapes.size()
	if same:
		for index: int in shapes.size():
			if not is_same((held[index] as Array)[0], (shapes[index] as Array)[0]):
				same = false
				break
	if same:
		for index: int in shapes.size():
			var local: Transform3D = (shapes[index] as Array)[1]
			if local != ((held[index] as Array)[1] as Transform3D):
				PhysicsServer3D.body_set_shape_transform(entry.body, index, local)
		entry.shapes = shapes
		return
	PhysicsServer3D.body_clear_shapes(entry.body)
	for item: Array in shapes:
		PhysicsServer3D.body_add_shape(entry.body, (item[0] as Shape3D).get_rid(), item[1] as Transform3D)
	entry.shapes = shapes


func _write_layer(entry: Dictionary, layer: int) -> void:
	if int(entry.layer) == layer:
		return
	PhysicsServer3D.body_set_collision_layer(entry.body, layer)
	entry.layer = layer


func _write_transform(entry: Dictionary, placed: Transform3D) -> void:
	if entry.transform is Transform3D and (entry.transform as Transform3D) == placed:
		return
	PhysicsServer3D.body_set_state(entry.body, PhysicsServer3D.BODY_STATE_TRANSFORM, placed)
	entry.transform = placed


func _note_shapes(entry: Dictionary, count_edits: bool) -> void:
	var data: Array = []
	for item: Array in entry.shapes:
		var rid: RID = (item[0] as Shape3D).get_rid()
		var value: Variant = PhysicsServer3D.shape_get_data(rid)
		data.append(value)
		_window_shapes.append([rid, value])
	var before: Array = entry.data
	if count_edits and before.size() == data.size():
		for index: int in data.size():
			if before[index] != data[index]:
				shape_edits_between_syncs += 1
	entry.data = data


## What the live space answers with: Jolt moves a kinematic body to its node only at the step.
static func _server_transform(live: CollisionObject3D) -> Transform3D:
	return PhysicsServer3D.body_get_state(live.get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM) as Transform3D


## A plain Node in between takes no part, as in Godot's own composition.
static func _chain(entity: Node3D, live: Node3D) -> Array[Node3D]:
	var chain: Array[Node3D] = []
	var node: Node = live
	while node != null and node != entity:
		if node is Node3D:
			chain.push_front(node as Node3D)
		node = node.get_parent()
	return chain


## At the entity's simulated pose, never the node's: `_process` draws a moving door part way to its
## next pose every frame.
static func _mover_transform(entry: Dictionary) -> Transform3D:
	var entity: Node3D = entry.entity as Node3D
	var parent: Node3D = entity.get_parent_node_3d()
	var placed: Transform3D = (entity as Object).call("simulated_transform") as Transform3D
	if parent != null:
		placed = parent.global_transform * placed
	for node: Node3D in entry.chain as Array[Node3D]:
		placed = placed * node.transform
	return placed


func _sync_transients() -> void:
	var present: Array[CollisionObject3D] = []
	var seen: Dictionary = {}
	if not skip_transients and _transient_source.is_valid():
		for value: Variant in _transient_source.call() as Array:
			var live: CollisionObject3D = value as CollisionObject3D
			if live == null or not is_instance_valid(live) or not live.is_inside_tree() or live.get_world_3d() != _world:
				continue
			present.append(live)
			seen[live.get_instance_id()] = true
	# The gone ones go back first, so the pool is never larger than the most transients at once.
	for key: int in _transients.keys():
		if seen.has(key):
			continue
		var gone: Dictionary = _transients[key]
		_transients.erase(key)
		rid_map.erase(gone.live_rid)
		_give_back(gone.body)
	for live: CollisionObject3D in present:
		var key: int = live.get_instance_id()
		var entry: Dictionary = _transients.get(key, {}) as Dictionary
		if entry.is_empty():
			entry = _entry(live, _pooled_body())
			_transients[key] = entry
			_write_shapes(entry, _shapes_of(live))
			_write_layer(entry, live.collision_layer)
			_write_transform(entry, live.global_transform)
			PhysicsServer3D.body_attach_object_instance_id(entry.body, key)
			rid_map[entry.live_rid] = entry.body
		else:
			_write_shapes(entry, _shapes_of(live))
			_write_layer(entry, live.collision_layer)
			_write_transform(entry, live.global_transform)
		_note_shapes(entry, false)
	pool_high_water = maxi(pool_high_water, _transients.size())


func _pooled_body() -> RID:
	if not _pool.is_empty():
		return _pool.pop_back()
	var body: RID = _new_body()
	PhysicsServer3D.body_set_collision_layer(body, 0)
	PhysicsServer3D.body_set_space(body, _space)
	return body


## Still in the space: leaving a space destroys the Jolt body too.
func _give_back(body: RID) -> void:
	if not recycle:
		PhysicsServer3D.free_rid(body)
		_bodies.erase(body)
		return
	PhysicsServer3D.body_clear_shapes(body)
	PhysicsServer3D.body_set_collision_layer(body, 0)
	PhysicsServer3D.body_attach_object_instance_id(body, 0)
	_pool.append(body)
