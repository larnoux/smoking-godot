# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed presentation: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/game/g_client.c:660-884 (CopyToBodyQue, BodySink).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version 2 or (at your option) later; WITHOUT ANY WARRANTY.
extends Node3D
## Draws the bodies the domain BodyQueue keeps after their players respawn, as frozen copies
## of the character view. Drawing only: every client builds its own from the deaths it
## is told about, and they agree because the queue is pure.

const BodyQueue = preload("res://scripts/domain/death/body_queue.gd")
const DeathRecord = preload("res://scripts/domain/death/death_record.gd")
const MapModelLightingTags = preload("res://scripts/presentation/maps/map_model_lighting_tags.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const WorldCapsuleShadows = preload("res://scripts/presentation/shadows/world_capsule_shadows.gd")

const UNITS_PER_METRE: float = SourceSpace.UNITS_PER_METRE
const CAPTURE_MESHES := 0
const CAPTURE_DUPLICATE := 1

## Skinned views are always duplicated: their meshes need their skeleton.
var capture_mode: int = CAPTURE_MESHES
var queue: BodyQueue
## Grid-lighting height, as the views have (MINS_Z above the feet).
var light_height: float = SourceSpace.ORIGIN_ABOVE_FEET_METRES
## The respawn hitch.
var last_capture_us: int = 0
var last_capture_meshes: int = 0
var admitted: int = 0
var evicted: int = 0
var expired: int = 0

## slot -> the body's root node, or null.
var _roots: Array[Node3D] = []
## slot -> where the body lies before it sinks.
var _bases: Array[Transform3D] = []
## Quake units.
var _drawn_sink: PackedFloat32Array = PackedFloat32Array()


func _init(duel_no_sink: bool = false) -> void:
	queue = BodyQueue.new(duel_no_sink)
	_roots.resize(BodyQueue.BODY_QUEUE_SIZE)
	_bases.resize(BodyQueue.BODY_QUEUE_SIZE)
	_drawn_sink.resize(BodyQueue.BODY_QUEUE_SIZE)


## Call at the respawn, while `view` still shows the corpse. `at` is world space, any
## fall-off slide included; a null `record` is the default death. The ninth body takes
## the oldest one's slot. Returns the slot.
func admit(view: Node3D, at: Transform3D, record: RefCounted, now_ms: int, round_id: int = 0) -> int:
	var started_us := Time.get_ticks_usec()
	var death: RefCounted = record if record != null else DeathRecord.new()
	var result: Dictionary = queue.admit(death, now_ms, round_id)
	var slot: int = int(result["slot"])
	if result["evicted"] != null:
		evicted += 1
	_free_slot(slot)
	var root := Node3D.new()
	root.name = "Corpse%d" % slot
	add_child(root)
	last_capture_meshes = _capture(view, root)
	_place(root, at)
	root.add_to_group(MapModelLightingTags.GROUP)
	root.set_meta(MapModelLightingTags.META_LIGHT_HEIGHT, light_height)
	# The original keeps a dead player's blob (`CG_Player` runs for every ET_PLAYER, dead
	# included). A copy has no `body_shapes`, so capsule shadows skip it and only the blob draws.
	root.add_to_group(WorldCapsuleShadows.CASTER_GROUP)
	_roots[slot] = root
	_bases[slot] = at
	_drawn_sink[slot] = 0.0
	admitted += 1
	last_capture_us = Time.get_ticks_usec() - started_us
	return slot


## Call once per frame.
func advance(now_ms: int) -> void:
	for slot: int in BodyQueue.BODY_QUEUE_SIZE:
		var root: Node3D = _roots[slot]
		if root == null:
			continue
		if not queue.is_present(slot, now_ms):
			expired += 1
			_free_slot(slot)
			continue
		var sink: float = queue.sink_offset(slot, now_ms)
		if sink != _drawn_sink[slot]:
			_drawn_sink[slot] = sink
			var placed: Transform3D = _bases[slot]
			placed.origin -= Vector3.UP * (sink / UNITS_PER_METRE)
			_place(root, placed)
	queue.expire(now_ms)


## Bodies from earlier rounds go (BodySink's round check).
func begin_round(round_id: int) -> void:
	queue.begin_round(round_id)
	_drop_forgotten()


func clear() -> void:
	queue.clear()
	for slot: int in BodyQueue.BODY_QUEUE_SIZE:
		_free_slot(slot)


func present_count() -> int:
	var count := 0
	for root: Node3D in _roots:
		if root != null:
			count += 1
	return count


func body_at(slot: int) -> Node3D:
	if slot < 0 or slot >= _roots.size():
		return null
	return _roots[slot]


## Quake units below where the body lay.
func drawn_sink(slot: int) -> float:
	return _drawn_sink[slot]


func get_diagnostics() -> Dictionary:
	return {"present": present_count(), "admitted": admitted, "evicted": evicted, "expired": expired,
		"last_capture_us": last_capture_us, "last_capture_meshes": last_capture_meshes,
		"capture_mode": "meshes" if capture_mode == CAPTURE_MESHES else "duplicate"}


func _drop_forgotten() -> void:
	for slot: int in BodyQueue.BODY_QUEUE_SIZE:
		if _roots[slot] != null and queue.record_at(slot) == null:
			_free_slot(slot)


func _place(root: Node3D, at: Transform3D) -> void:
	if root.is_inside_tree():
		root.global_transform = at
	else:
		root.transform = at


func _free_slot(slot: int) -> void:
	var root: Node3D = _roots[slot]
	_roots[slot] = null
	_drawn_sink[slot] = 0.0
	if is_instance_valid(root):
		remove_child(root)
		root.queue_free()


## Returns the mesh instances copied.
func _capture(view: Node3D, root: Node3D) -> int:
	if not is_instance_valid(view):
		return 0
	var meshes: Array[MeshInstance3D] = []
	var skinned := false
	for node: Node in view.find_children("*", "MeshInstance3D", true, false):
		var mesh_instance := node as MeshInstance3D
		if mesh_instance.mesh == null or not _drawn_under(mesh_instance, view):
			continue
		if mesh_instance.skin != null or not mesh_instance.skeleton.is_empty() and mesh_instance.get_node_or_null(mesh_instance.skeleton) is Skeleton3D:
			skinned = true
		meshes.append(mesh_instance)
	if capture_mode == CAPTURE_DUPLICATE or skinned:
		return _capture_duplicate(view, root)
	var to_view := view.global_transform.affine_inverse()
	for source: MeshInstance3D in meshes:
		var copy := MeshInstance3D.new()
		copy.mesh = source.mesh
		copy.transform = to_view * source.global_transform
		copy.cast_shadow = source.cast_shadow
		copy.layers = source.layers
		copy.material_override = _base_material(source.material_override)
		for surface: int in source.mesh.get_surface_count():
			var material: Material = source.get_surface_override_material(surface)
			if material != null:
				copy.set_surface_override_material(surface, _base_material(material))
		root.add_child(copy)
		for shape: int in source.get_blend_shape_count():
			var weight := source.get_blend_shape_value(shape)
			if weight != 0.0:
				copy.set_blend_shape_value(shape, weight)
	return meshes.size()


func _capture_duplicate(view: Node3D, root: Node3D) -> int:
	var copy := view.duplicate(0) as Node3D
	copy.transform = Transform3D.IDENTITY
	copy.visible = true
	for player: Node in copy.find_children("*", "AnimationMixer", true, false):
		player.get_parent().remove_child(player)
		player.free()
	var count := 0
	for node: Node in copy.find_children("*", "MeshInstance3D", true, false):
		var mesh_instance := node as MeshInstance3D
		mesh_instance.material_override = _base_material(mesh_instance.material_override)
		if mesh_instance.mesh != null:
			for surface: int in mesh_instance.mesh.get_surface_count():
				var material: Material = mesh_instance.get_surface_override_material(surface)
				if material != null:
					mesh_instance.set_surface_override_material(surface, _base_material(material))
		count += 1
	root.add_child(copy)
	return count


## A grid-lit material back to the view's own, so the corpse is lit on its own.
static func _base_material(material: Material) -> Material:
	if material != null and material.has_meta(MapModelLightingTags.META_SOURCE):
		return material.get_meta(MapModelLightingTags.META_SOURCE) as Material
	return material


## Every node between them visible; the view itself may be hidden (the owner's body in
## first person).
static func _drawn_under(node: Node3D, view: Node3D) -> bool:
	var at: Node = node
	while at != null and at != view:
		if at is Node3D and not (at as Node3D).visible:
			return false
		at = at.get_parent()
	return at == view
