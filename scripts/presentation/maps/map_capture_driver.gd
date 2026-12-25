# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/adapters/maps/map_load_extension.gd"
## What a reference capture does to a map that a match does not: it writes the process-wide
## byte-output switch, draws the pickups the original spawns, and poses the movers and doors
## where the original's server had them at a recorded level time.
## The views are a `map_dressing.gd`'s, so a capture sees the views a match sees. Reads only
## the arena's public members, and holds the arena weakly: the arena owns the driver.
## The state the mover and door rules act on is the capture's alone; a match builds none.

const MapArena = preload("res://scripts/adapters/maps/map_arena.gd")
const MapLoadProfile = preload("res://scripts/adapters/maps/map_load_profile.gd")
const DevSwitches = preload("res://scripts/adapters/settings/dev_switches.gd")
const MapEntityBody = preload("res://scripts/adapters/maps/map_entity_body.gd")
const MapSky = preload("res://scripts/presentation/maps/map_sky.gd")
const MapDressing = preload("res://scripts/presentation/maps/map_dressing.gd")
const MapMoverPhase = preload("res://scripts/presentation/maps/map_mover_phase.gd")
const MapPeriodicMovers = preload("res://scripts/domain/maps/map_periodic_movers.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const MapTriggeredDoors = preload("res://scripts/presentation/maps/map_triggered_doors.gd")
const MapItems = preload("res://scripts/presentation/maps/map_items.gd")
const MapItemWorld = preload("res://scripts/presentation/maps/map_item_world.gd")
const MapByteOutput = preload("res://scripts/presentation/maps/map_byte_output.gd")
const MapDeformStages = preload("res://scripts/presentation/maps/map_deform_stages.gd")
const MapItemRules = preload("res://scripts/domain/maps/map_item_rules.gd")

var item_count: int = 0
var mover_phase: RefCounted
## By source entity index, as are the periodic nodes.
var _train_nodes: Dictionary = {}
var _train_rest: Dictionary = {}
var periodic_movers: RefCounted
var _periodic_nodes: Dictionary = {}
var _door_triggers: Array[Dictionary] = []
var _rotating_doors: Array[Dictionary] = []
var _byte_output_restore: bool = true
var _byte_output_written: bool = false
var _arena_ref: WeakRef = null
var _dressing: MapDressing = MapDressing.new()


## `loader` must be a `MapArena`. Returns the driver, so the caller can pose the world
## after the load.
static func attach(loader: Object) -> RefCounted:
	var driver: RefCounted = new()
	loader.set("load_extension", driver)
	return driver


func train_nodes() -> Dictionary:
	return _train_nodes


func periodic_nodes() -> Dictionary:
	return _periodic_nodes


func rotating_doors() -> Array[Dictionary]:
	return _rotating_doors


## Bounds in world source units.
func door_triggers() -> Array[Dictionary]:
	return _door_triggers


func will_read_bsp(arena: RefCounted, _materials: Object) -> void:
	var map := arena as MapArena
	_arena_ref = weakref(map)
	# The byte output is process-global and on by default: only a capture writes it, and
	# `released` puts back what it found.
	if MapLoadProfile.policy(map.profile, "writes_byte_output"):
		_byte_output_restore = MapByteOutput.enabled
		_byte_output_written = true
		MapByteOutput.enabled = not DevSwitches.flag(DevSwitches.GODOT_OUTPUT)


func entities_read(arena: RefCounted, materials: Object, drops_read: bool) -> void:
	var map := arena as MapArena
	_arena_ref = weakref(map)
	_index_trains(map)
	_index_periodic_movers(map)
	_index_doors(map)
	if drops_read and MapLoadProfile.policy(map.profile, "draw_items"):
		var light_world := _read_item_light_grid(map)
		if light_world != null:
			item_count = _place_items(map, materials, light_world)


func build_views(arena: RefCounted, parent: Node3D, wanted: ViewRequest) -> void:
	_dressing.build_views(arena, parent, wanted)


func released(arena: RefCounted) -> void:
	_dressing.released(arena)
	if not _byte_output_written:
		return
	MapByteOutput.enabled = _byte_output_restore
	_byte_output_written = false


## Poses every mover, the sky's clouds and the shader clocks at the original capture's
## `cg.time`. A negative time, or one before a train's first leg, restores the train's
## authored placement. Returns how many movers were placed at the level time.
func set_level_time(level_time_ms: int) -> int:
	var arena: MapArena = null
	if _arena_ref != null:
		arena = _arena_ref.get_ref() as MapArena
	if arena != null and is_instance_valid(arena.environment):
		MapSky.set_time(arena.environment.environment, maxf(0.0, float(level_time_ms)) / 1000.0)
	# RB_CalcDeformVertexes reads `tess.shaderTime`, this frame's `cg.time` in seconds; the
	# same call poses every stage on `CLOCK_CODE`.
	MapDeformStages.set_time(maxf(0.0, float(level_time_ms)) / 1000.0)
	var placed := 0
	for index: int in _train_nodes:
		var node := _train_nodes[index] as Node3D
		if not is_instance_valid(node):
			continue
		var state: Dictionary = {}
		if level_time_ms >= 0 and mover_phase != null:
			state = mover_phase.call("train_state", index, level_time_ms) as Dictionary
		if state.is_empty():
			node.transform = _train_rest[index]
			continue
		var origin: Vector3 = state["origin"]
		var angles: Vector3 = state["angles"]
		node.transform = Transform3D(MapEntityBody.angle_basis(angles), MapEntityBody.to_godot(origin))
		placed += 1
	for index: int in _periodic_nodes:
		var node := _periodic_nodes[index] as Node3D
		if not is_instance_valid(node) or periodic_movers == null:
			continue
		var state := periodic_movers.call("state", index, level_time_ms) as Dictionary
		if state.is_empty():
			continue
		var origin: Vector3 = state["origin"]
		var angles: Vector3 = state["angles"]
		# cg_ents.c, CG_Mover: AnglesToAxis(lerpAngles) about lerpOrigin, which the
		# model's origin brush made its own origin.
		node.transform = Transform3D(MapEntityBody.angle_basis(angles), MapEntityBody.to_godot(origin))
		if level_time_ms >= 0:
			placed += 1
	return placed


## Opens the rotating doors targeted by a trigger_multiple the player stands in at `eye`
## (source units, the measured eye), used from `teleport_time_ms` on. Every other one is
## shut; a negative time shuts them all. Returns how many doors were moved off shut.
func place_triggered_doors(level_time_ms: int, teleport_time_ms: int, eye: Vector3) -> int:
	var moved := 0
	var uses_by_target: Dictionary = {}
	if level_time_ms >= 0 and teleport_time_ms >= 0:
		for trigger: Dictionary in _door_triggers:
			if not MapTriggeredDoors.player_touches(eye, trigger.bounds):
				continue
			var target := str(trigger.fields.get("target", ""))
			if not uses_by_target.has(target):
				uses_by_target[target] = MapTriggeredDoors.trigger_use_times(trigger.fields, teleport_time_ms, level_time_ms)
	var activator := eye - Vector3(0, 0, MapTriggeredDoors.VIEWHEIGHT)
	for door: Dictionary in _rotating_doors:
		var node := door.node as Node3D
		if not is_instance_valid(node):
			continue
		var target := str(door.fields.get("targetname", ""))
		if target.is_empty() or not uses_by_target.has(target):
			node.transform = door.rest
			continue
		var uses: Array[int] = uses_by_target[target]
		var angles := MapTriggeredDoors.door_angles(door, activator, uses, level_time_ms)
		node.transform = Transform3D(MapEntityBody.angle_basis(angles), (door.rest as Transform3D).origin)
		if not angles.is_zero_approx():
			moved += 1
	return moved


## Null, with a named warning, when it cannot be read. Asked only after the arena found the
## entity records non-empty, so record 0 is the worldspawn.
func _read_item_light_grid(arena: MapArena) -> RefCounted:
	var records := arena.reader.get("entity_records") as Array
	var worldspawn: Dictionary = (records[0] as Dictionary).get("fields", {})
	var world: RefCounted = MapItemWorld.from_bsp(str(arena.map_metadata.get("bsp_path", "")), worldspawn)
	var error := str(world.get("error"))
	if not error.is_empty():
		push_warning("map_arena items %s: %s" % [arena.map_id, error])
		return null
	return world


## The pickups the original spawns in the capture's game type, through the same filter a
## match uses, posed and lit from the light grid. Each is linked for the PVS as the server
## links it, origin plus item box widened by one unit (SV_LinkEntity), since the client
## only draws what a snapshot sent. Returns how many were built.
func _place_items(arena: MapArena, materials: Object, world: RefCounted) -> int:
	# The br_ captures run Bank Robbery, which spawns the robbery bag and no pickup_money.
	var gametype := MapItemRules.capture_gametype(arena.map_id)
	var catalogue := MapItems.catalogue_index()
	var chosen_filter: Variant = materials.get("texture_filter")
	var shader := MapItems.model_shader(str(chosen_filter) if chosen_filter != null else MapArena.ORIGINAL_TEXTURE_FILTER)
	var textures := func(name: String) -> Variant: return materials.call("model_texture_for", name)
	var visibility: Variant = arena.reader.get("visibility")
	var culler: Variant = arena.reader.get("vis_culler")
	var holder := Node3D.new()
	holder.name = "MapItems"
	arena.geometry.add_child(holder)
	var payloads := {}
	var built := 0
	for placement: Dictionary in MapItemRules.placements(arena.map_item_drops, gametype):
		var fields: Dictionary = placement.fields
		var classname := str(placement.item_class)
		var rest := {"origin": placement.origin_source as Vector3}
		var model := MapItems.money_model(MapItems.money_count(fields)) if classname == "pickup_money" else str(MapItems.ITEMS[classname][0])
		# CG_RegisterWeapon measures the item's own world model, whatever is drawn.
		var own_model := str(MapItems.ITEMS[classname][0])
		for path: String in [model, own_model]:
			if not payloads.has(path):
				payloads[path] = MapItems.load_payload(str(catalogue.get(path, "")))
		var placed := MapItems.pose(classname, fields, rest.origin, MapItems.payload_bounds(payloads[own_model]))
		var payload: Dictionary = payloads[str(placed.model)]
		if payload.is_empty():
			continue
		var light: Dictionary = world.call("light_at", placed.origin)
		var node := Node3D.new()
		node.name = "%s_%d" % [classname, int(placement.get("entity_index", built))]
		holder.add_child(node)
		var meshes := MapItems.build_meshes(payload, placed, light, textures, shader)
		for mesh: Node3D in meshes:
			node.add_child(mesh)
		# Outside the capture profile there is no culler.
		if visibility != null and culler != null and not meshes.is_empty():
			var box := MapItems.item_box(classname)
			var item_origin: Vector3 = rest.origin
			var link: Dictionary = visibility.call("link_entity_box", item_origin + box.mins - Vector3.ONE, item_origin + box.maxs + Vector3.ONE)
			# The box again, so the culler gives it the two areas SV_LinkEntity gives it,
			# not the PVS alone.
			culler.call("add_entity", meshes, link["clusters"], int(link["last_cluster"]), null, item_origin, [box.mins, box.maxs] as Array[Vector3])
		built += 1
	return built


func _index_doors(arena: MapArena) -> void:
	_door_triggers.clear()
	_rotating_doors.clear()
	var nodes: Variant = arena.reader.get("entity_nodes")
	if not nodes is Array:
		return
	for raw_node: Variant in nodes as Array:
		var node := raw_node as Node3D
		if node == null:
			continue
		var fields := node.get("source_fields") as Dictionary
		if fields == null:
			continue
		var classname := str(fields.get("classname", "")).to_lower()
		# Source units and, for a model with an origin, relative to it.
		var bounds: AABB = node.get("bounds_source")
		var entity_origin := MapMoverPhase.source_vector(fields.get("origin", "0 0 0"))
		if classname == "trigger_multiple" and not str(fields.get("target", "")).is_empty():
			_door_triggers.append({"fields": fields, "bounds": AABB(bounds.position + entity_origin, bounds.size)})
		elif classname == "func_door_rotating":
			_rotating_doors.append({"node": node, "rest": node.transform, "fields": fields, "origin": entity_origin, "mins": bounds.position, "maxs": bounds.end})


func _index_trains(arena: MapArena) -> void:
	_train_nodes.clear()
	_train_rest.clear()
	var records: Variant = arena.reader.get("entity_records")
	if not records is Array:
		return
	mover_phase = MapMoverPhase.from_entities(records as Array)
	var nodes: Variant = arena.reader.get("entity_nodes")
	if not nodes is Array:
		return
	for raw_node: Variant in nodes as Array:
		var node := raw_node as Node3D
		if node == null:
			continue
		var fields := node.get("source_fields") as Dictionary
		if fields == null or str(fields.get("classname", "")).to_lower() != "func_train":
			continue
		# map_entity_body.gd ids are "<bsp name>:<source entity index>".
		var index := str(node.get("entity_id")).get_slice(":", 1).to_int()
		_train_nodes[index] = node
		_train_rest[index] = node.transform


func _index_periodic_movers(arena: MapArena) -> void:
	_periodic_nodes.clear()
	var records: Variant = arena.reader.get("entity_records")
	var nodes: Variant = arena.reader.get("entity_nodes")
	if not records is Array or not nodes is Array:
		return
	var model_mins: Dictionary = {}
	for raw_node: Variant in nodes as Array:
		var node := raw_node as Node3D
		if node == null:
			continue
		var fields := node.get("source_fields") as Dictionary
		if fields == null or str(fields.get("classname", "")).to_lower() not in MapPeriodicMovers.CLASSNAMES:
			continue
		var index := str(node.get("entity_id")).get_slice(":", 1).to_int()
		var bounds: AABB = node.get("bounds_source")
		model_mins[index] = bounds.position
		_periodic_nodes[index] = node
	# A pendulum's period reads `[world] mover_gravity` (g_gravity as SP_func_pendulum reads it).
	periodic_movers = MapPeriodicMovers.from_entities(records as Array, model_mins, MovementSettingsLoader.mover_gravity())
