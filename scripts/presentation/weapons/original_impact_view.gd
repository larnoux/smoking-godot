# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed SG1.1 633725a: cg_sg_utils.c:159-193,709-780;
# cg_localents.c:631-645,726-770 (a blood sprite's trace and the mark it leaves);
# cg_weapons.c:4324-4334 (CG_Bullet's flesh case); cg_main.c:1722-1730;
# bg_misc.c TR_GRAVITY_LOW2.
# Reuses the range renderer for wall marks, tracers and sounds.
extends "res://scripts/presentation/weapons/weapon_impact_view.gd"
## The match's impact view: the range view plus SG's five moving blood sprites, the marks
## they leave, and projected wall marks. Its one physics query is a read-only blood trace.

const ProjectedDecal = preload("res://scripts/presentation/weapons/projected_decal.gd")
const DecalIndex = preload("res://scripts/presentation/weapons/projected_decal_index.gd")
const CollisionLayers = preload("res://scripts/domain/combat/collision_layers.gd")

const MARK_RADIUS := 3.0 / 32.0
## Half-depth: small, so a mark on a thin board does not reach round to its far face.
const MARK_DEPTH := 4.0 / 32.0
const BLOOD_MARK_LIFETIME_MS := 8000
## A landed blood sprite's mark: `radius = (rand()%5)+2` units (cg_localents.c:745-747).
const BLOOD_DROP_RADIUS_MIN_UNITS := 2
const BLOOD_DROP_RADIUS_MAX_UNITS := 6
## `CONTENTS_SOLID` (cg_localents.c:631-645): a drop falls through actors, corpses and gatlings.
const BLOOD_DROP_TRACE_MASK: int = CollisionLayers.WORLD_MASK
## CG_LaunchImpactParticle's 2000, without the original's extra `rand()%500`.
const BLOOD_DROP_LIFETIME_MS := 2000
const MAX_BLOOD_MARKS := 24

## The fallback when an impact names no material; the base view picks per surface, as CG_MissileHitWall.
const MARK_TEXTURE := "res://assets/_restricted_upstream/sg_pak0/gfx/wq_marks/mark_other_1.tga"
const BLOOD_MARK_TEXTURE := "res://assets/_restricted_upstream/sg_pak0/gfx/damage/blood_mrk_%d.tga"
const BLOOD_SPRITE_TEXTURE := "res://assets/_restricted_upstream/sg_pak0/gfx/damage/blood_%d.tga"

var _decal_index: RefCounted = null
## entity id -> its world-space volume while broken. A mark inside one is neither kept nor drawn.
var _broken_boxes: Dictionary = {}
var _decal_excluded: Array[Node] = []
var _blood_quad: QuadMesh = null
var _drop_query: PhysicsRayQueryParameters3D = null

## Blood's own count beside the holes', used as it stands, not as a ratio; 0 is no limit. Not
## the original's single pool of MAX_MARK_POLYS (cg_local.h:67, cg_marks.c:95-120).
var blood_budget: int = MAX_BLOOD_MARKS
var _blood_marks: Array[Dictionary] = []

## Marks are built by a later `_process`, `marks_per_frame` a frame; every random draw stays immediate.
var defer_marks := false
var marks_per_frame := 6
var marks_queued := 0
var marks_dropped := 0
var marks_late := 0
var mark_wait_frames_max := 0

## Oldest first. `stamp` is `_process_calls` at queueing; `admitted` the index's count at the shot.
var _pending_marks: Array[Dictionary] = []
var _process_calls := 0
## The decal index's admitted count at the shot (-1: everything); `gather` leaves out what came
## since, such as a victim's dropped guns, which the decal box would cut thousands of triangles from.
var _gather_through := -1
## For `latency_observer` only; decides nothing.
var _retire_reason: StringName = &""
var _building_kind: StringName = &""

## A mark queued onto a full queue pushes out the oldest, which is never drawn.
const PENDING_MARKS_MAX := 32
## A mark built after waiting more than this many `_process` calls counts as late.
const MARK_LATE_AFTER_FRAMES := 2
const MARK_KIND_WALL := &"wall"
const MARK_KIND_BLOOD_DROP := &"blood_drop"


func _ready() -> void:
	# Godot switches processing on for any script with a `_process`, just before `_ready`.
	set_process(not _pending_marks.is_empty())


## The view's own subtree is always excluded, so marks never stack onto earlier marks.
func decal_roots() -> Array:
	var parent := get_parent()
	return [parent] if parent != null else []


## For a subtree whose animated parts are not where their mesh data says, such as an actor.
func exclude_from_decals(node: Node) -> void:
	if node == null or node in _decal_excluded:
		return
	_decal_excluded.append(node)
	if _decal_index != null:
		_decal_index.call("exclude_node", node)


func warm_decals() -> void:
	_decals().call("warm")


func _decals() -> RefCounted:
	if _decal_index == null:
		var excluded: Array = [self]
		excluded.append_array(_decal_excluded)
		_decal_index = DecalIndex.new(decal_roots(), excluded)
	return _decal_index


func _exit_tree() -> void:
	# Waiting marks belong to the world being left; the index holds its old parent as root.
	_clear_pending_marks()
	if _decal_index != null:
		_decal_index.call("close")
		_decal_index = null


## SG's mark shaders are generated decals (`polygonOffset` + `clampmap`), not billboards.
## False when no visible geometry is under the hit, the caller's signal to fall back.
func _add_projected_mark(position: Vector3, normal: Vector3, radius: float,
		texture_path: String, lifetime_ms: int, node_name: String, depth: float = MARK_DEPTH,
		material: Material = null, scorch: bool = false, up_hint: Vector3 = Vector3.UP,
		blood: bool = false) -> bool:
	if not is_inside_tree():
		return false
	FrameProfiler.begin(&"impact/decal_gather")
	var targets: Array = _decals().call("gather", position, radius, depth, _gather_through)
	FrameProfiler.end(&"impact/decal_gather")
	FrameProfiler.count(&"impact gather targets", targets.size())
	if targets.is_empty():
		return false
	# The original lights only the bullet and blood marks; a burn multiplies the ground.
	var tint: Color = Color.WHITE
	if not scorch:
		FrameProfiler.begin(&"impact/mark_light")
		tint = _mark_light(position, normal)
		FrameProfiler.end(&"impact/mark_light")
	FrameProfiler.begin(&"impact/decal_project")
	var built: Dictionary = ProjectedDecal.project(targets, position, normal, radius, depth,
		up_hint, ProjectedDecal.DEFAULT_OFFSET, tint)
	FrameProfiler.end(&"impact/decal_project")
	if built.mesh == null:
		return false
	# The breaking shot is presented after the break: this projection landed behind the
	# hidden pane and would hang in the opening.
	if _inside_broken_brush(position):
		_note("mark refused inside a broken brush")
		return false
	FrameProfiler.begin(&"impact/decal_node")
	var visual := MeshInstance3D.new()
	# Numbered: Godot renames a colliding node to `@MeshInstance3D@N`, not a suffix.
	visual.name = "%s%d" % [node_name, int(_created["marks"])]
	visual.set_meta("projected_decal", true)
	visual.mesh = built.mesh
	# The projection is built in world space, so the node must not add its own.
	visual.top_level = true
	visual.transform = Transform3D.IDENTITY
	visual.material_override = material if material != null else _mark_material(texture_path)
	add_child(visual)
	FrameProfiler.begin(&"impact/entities")
	var entities: PackedStringArray = _entities_touched(targets, built)
	FrameProfiler.end(&"impact/entities")
	var record: Dictionary = {"node": visual, "age_ms": 0,
		"lifetime_ms": _decal_lifetime(lifetime_ms),
		"entities": entities,
		"kind": "scorch" if scorch else ("blood_mark" if blood else "mark")}
	if scorch:
		_add_bounded(_scorches, record, _decal_limit(MAX_SCORCHES))
	elif blood:
		_add_bounded(_blood_marks, record, _blood_limit())
	else:
		_add_bounded(_marks, record, _decal_limit(MAX_MARKS))
	_created["marks"] = int(_created["marks"]) + 1
	FrameProfiler.count(&"impact marks")
	FrameProfiler.end(&"impact/decal_node")
	return true


func _blood_limit() -> int:
	return maxi(0, blood_budget)


## Marks are the view's own geometry, not children of what they mark. Returns how many.
func remove_marks_on_entity(entity_id: String, bounds: AABB = AABB()) -> int:
	if entity_id.is_empty():
		return 0
	var removed := _drop_entity_marks(_marks, entity_id) + _drop_entity_marks(_blood_marks, entity_id) \
		+ _drop_entity_marks(_scorches, entity_id)
	if bounds.size.length_squared() <= 0.0:
		return removed
	# Later shots through the opening are refused too: the original's per-frame poll (cg_localents.c:597).
	_broken_boxes[entity_id] = bounds
	removed += _drop_marks_in(_marks, bounds) + _drop_marks_in(_blood_marks, bounds) + _drop_marks_in(_scorches, bounds)
	return removed


## Else a window that comes back refuses every mark in its frame for the rest of the match.
func restore_marks_on_entity(entity_id: String) -> void:
	_broken_boxes.erase(entity_id)


## Every mark, queued ones included, at a round boundary: a deliberate deviation, as
## CG_DeleteRoundEntities takes only fire (cg_event.c:1693, cg_localents.c:398) and a mark lasts
## MARK_TOTAL_TIME (cg_marks.c:44). Narrower than [method reset_effects]: effects, counters, boxes stay.
func clear_marks() -> int:
	var cleared: int = _marks.size() + _blood_marks.size() + _scorches.size() + _pending_marks.size()
	_clear_pending_marks()
	_clear_collection(_marks)
	_clear_collection(_blood_marks)
	_clear_collection(_scorches)
	return cleared


func reset_effects() -> void:
	_broken_boxes.clear()
	_clear_pending_marks()
	if latency_observer != null:
		for entry: Dictionary in _transient:
			if entry.has("probe"):
				latency_observer.call(&"mark_unbuilt", int(entry["probe"]), &"drop_cleared")
				entry.erase("probe")
	super.reset_effects()
	_clear_collection(_blood_marks)


## The box is the entity's own, so geometry behind the opening keeps its marks.
func _inside_broken_brush(point: Vector3) -> bool:
	for id: Variant in _broken_boxes:
		if (_broken_boxes[id] as AABB).has_point(point):
			return true
	return false


## For marks inside `bounds` that were never bound to the entity.
func _drop_marks_in(collection: Array[Dictionary], bounds: AABB) -> int:
	var removed := 0
	for index: int in range(collection.size() - 1, -1, -1):
		var node: Variant = collection[index].get("node")
		if not node is MeshInstance3D or not is_instance_valid(node as MeshInstance3D):
			continue
		var mesh: Mesh = (node as MeshInstance3D).mesh
		# A decal's vertices are world space (`top_level`).
		if mesh != null and bounds.has_point(mesh.get_aabb().get_center()):
			_retire_for(&"entity", collection, index)
			removed += 1
	return removed


func _drop_entity_marks(collection: Array[Dictionary], entity_id: String) -> int:
	var removed := 0
	for index: int in range(collection.size() - 1, -1, -1):
		var listed: Variant = collection[index].get("entities")
		if listed is PackedStringArray and (listed as PackedStringArray).has(entity_id):
			_retire_for(&"entity", collection, index)
			removed += 1
	return removed


## Recorded at build, not read from visibility: the PVS culler hides entities the eye cannot see.
static func _entities_touched(targets: Array, built: Dictionary) -> PackedStringArray:
	var found := PackedStringArray()
	var touched: Array = built.get("surfaces", [])
	if touched.is_empty():
		return found
	for target: Variant in targets:
		if not target is Dictionary:
			continue
		var record: Dictionary = target
		if not record.has("name") or str(record["name"]) not in touched:
			continue
		var entity := _entity_of(record.get("visual") as Node)
		if not entity.is_empty() and found.find(entity) < 0:
			found.append(entity)
	return found


## "" for the world. The bundle reader restores `entity_id` by name, so baked maps read the same.
static func _entity_of(visual: Node) -> String:
	var current: Node = visual
	while current != null:
		if "entity_id" in current:
			var id: Variant = current.get("entity_id")
			if id is String and not (id as String).is_empty():
				return id
		current = current.get_parent()
	return ""


## CG_ImpactMark for the blast: a box of its radius reaching 20 units down, turned at random.
func _add_scorch(event: Dictionary, radius: float, turn: float) -> void:
	var origin: Vector3 = event.position
	var depth := SCORCH_PROJECTION_UNITS * 0.5 / 32.0
	var hint := Vector3(cos(turn), 0.0, sin(turn))
	if _add_projected_mark(origin - Vector3.UP * depth, Vector3.UP, radius, PRIVATE_SCORCH_TEXTURE,
			SCORCH_LIFETIME_MS, "OriginalProjectedScorch", depth, _scorch_material(), true, hint):
		return
	_note("blast burn mark had no surface within 20 units")


func _mark_material(texture_path: String) -> StandardMaterial3D:
	var key := "mark:" + texture_path
	if not _shared_materials.has(key):
		var material := _material(Color.WHITE, texture_path)
		# `clampmap`: stops edge texels tiling across a polygon that reaches the box boundary.
		material.texture_repeat = false
		material.cull_mode = BaseMaterial3D.CULL_BACK
		# `rgbGen vertex`: the light rides on the mesh, so marks still share one material.
		material.vertex_color_use_as_albedo = true
		_shared_materials[key] = material
	return _shared_materials[key]


func _add_mark(position: Vector3, normal: Vector3, texture_path: String = MARK_TEXTURE, flat_fallback: bool = true) -> void:
	if defer_marks:
		_queue_mark(MARK_KIND_WALL, position, normal, texture_path, flat_fallback)
		return
	if latency_observer != null:
		# The probe is asked for first, as the queue asks for it, then the same build.
		var probe: int = int(latency_observer.call(&"mark_queued", MARK_KIND_WALL, _process_calls))
		var record: Dictionary = {"kind": MARK_KIND_WALL, "position": position, "normal": normal,
			"texture": texture_path, "admitted": -1}
		if not flat_fallback:
			record["flat_fallback"] = false
		_build_now(record, probe)
		return
	_build_wall_mark(position, normal, texture_path, flat_fallback)


## `flat_fallback` false: no surface, no mark, as CG_ImpactMark (cg_marks.c:201-210).
func _build_wall_mark(position: Vector3, normal: Vector3, texture_path: String, flat_fallback: bool = true) -> void:
	# Refused before the flat fallback, which would hang in the opening.
	if _inside_broken_brush(position):
		_note("mark refused inside a broken brush")
		return
	if _add_projected_mark(position, normal, MARK_RADIUS, texture_path,
			MARK_LIFETIME_MS, "OriginalProjectedMark"):
		return
	if not flat_fallback:
		_note("mark refused: no surface under a hit that may not fall back")
		return
	_note("projected mark fell back to a flat plane")
	super._add_mark(position, normal, texture_path)


func _build_blood_drop_mark(position: Vector3, normal: Vector3, texture_path: String,
		radius: float, up_hint: Vector3) -> void:
	if not _add_projected_mark(position, normal, radius, texture_path,
			BLOOD_MARK_LIFETIME_MS, "OriginalProjectedBloodMark", MARK_DEPTH, null, false, up_hint, true):
		_note("blood mark had no surface to land on")


## CG_Bullet's flesh case (cg_weapons.c:4324-4334): CG_Bleed, then five blood sprites
## (cg_sg_utils.c:744-768). The landing's three numbers (cg_localents.c:745-768) are drawn
## here, so the seeded stream never depends on timing.
func _add_flesh_puff(position: Vector3, normal: Vector3) -> void:
	FrameProfiler.begin(&"impact/particles")
	# Only on what the index held at the shot: the victim's dropped guns arrive in between.
	var admitted := -1
	if is_inside_tree():
		admitted = int(_decals().call("admitted_count"))
	for index: int in 5:
		var direction := normal
		for axis: int in 3:
			direction[axis] += float(_visual_random.randi_range(-20, 19)) / 10.0
		direction = direction.normalized()
		var velocity := direction * (100.0 / 32.0) / sqrt(float(maxi(1, index)))
		var visual := MeshInstance3D.new()
		visual.name = "OriginalBloodParticle"
		if _blood_quad == null:
			_blood_quad = QuadMesh.new()
			_blood_quad.size = Vector2.ONE * (2.0 / 32.0)
		visual.mesh = _blood_quad
		visual.position = position + normal * 0.012
		visual.material_override = _sprite_material(BLOOD_SPRITE_TEXTURE % _visual_random.randi_range(1, 6))
		var mark_texture: String = BLOOD_MARK_TEXTURE % _visual_random.randi_range(1, 3)
		var mark_units: int = _visual_random.randi_range(BLOOD_DROP_RADIUS_MIN_UNITS, BLOOD_DROP_RADIUS_MAX_UNITS)
		var mark_turn: float = _visual_random.randf() * TAU
		add_child(visual)
		var drop: Dictionary = {"node": visual, "age_ms": 0, "lifetime_ms": BLOOD_DROP_LIFETIME_MS,
			"kind": "local_blood", "origin": visual.position, "velocity": velocity,
			"fade": false, "mark_texture": mark_texture, "mark_radius": float(mark_units) / 32.0,
			"mark_turn": mark_turn, "admitted": admitted}
		if latency_observer != null:
			drop["probe"] = int(latency_observer.call(&"mark_queued", MARK_KIND_BLOOD_DROP, _process_calls))
		_add_bounded(_transient, drop, MAX_TRANSIENT_EFFECTS)
	FrameProfiler.end(&"impact/particles")


func advance_visual(elapsed_ms: int) -> void:
	if elapsed_ms <= 0:
		return
	_advance_blood_drops(elapsed_ms)
	super.advance_visual(elapsed_ms)
	# After the drops, so a mark one lands this advance ages by it, as it did in `_marks`.
	_advance_collection(_blood_marks, elapsed_ms)


## CG_AddFragment for LEF_BLOOD (cg_localents.c:631-645, 726-770). One trace an advance, so a
## long frame is one long segment and cannot step over a thin floor.
func _advance_blood_drops(elapsed_ms: int) -> void:
	FrameProfiler.begin(&"impact/blood_drops")
	var space: PhysicsDirectSpaceState3D = null
	if is_inside_tree():
		space = get_world_3d().direct_space_state
	for index: int in range(_transient.size() - 1, -1, -1):
		var drop: Dictionary = _transient[index]
		if str(drop.get("kind", "")) != "local_blood" or not is_instance_valid(drop.node):
			continue
		var age: int = int(drop.age_ms) + elapsed_ms
		var lifetime: int = int(drop.lifetime_ms)
		if lifetime > 0 and age >= lifetime:
			if drop.has("probe"):
				if latency_observer != null:
					latency_observer.call(&"mark_unbuilt", int(drop["probe"]), &"drop_expired")
				drop.erase("probe")
			continue
		var node := drop.node as Node3D
		var seconds := float(age) / 1000.0
		var target: Vector3 = drop.origin + drop.velocity * seconds - Vector3.UP * PARTICLE_GRAVITY * seconds * seconds
		var contact := _drop_contact(space, node.position, target)
		if contact.is_empty():
			node.position = target
			continue
		_land_drop(drop, contact.position as Vector3, contact.normal as Vector3)
		# Its probe was handed on, so the retirement below reports nothing more.
		drop.erase("probe")
		_retire(_transient, index)
	FrameProfiler.end(&"impact/blood_drops")


## `from` and `to` in the view's space; the result in world space.
func _drop_contact(space: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3) -> Dictionary:
	if space == null or from.is_equal_approx(to):
		return {}
	if _drop_query == null:
		_drop_query = PhysicsRayQueryParameters3D.new()
		_drop_query.collision_mask = BLOOD_DROP_TRACE_MASK
	_drop_query.from = to_global(from)
	_drop_query.to = to_global(to)
	return space.intersect_ray(_drop_query)


func _land_drop(drop: Dictionary, position: Vector3, normal: Vector3) -> void:
	var facing := _safe_normal(normal)
	# CG_ImpactMark's `orientation`, a turn about the surface normal (`random()*360`).
	var up_hint: Vector3 = _basis_with_y(facing).x.rotated(facing, float(drop.get("mark_turn", 0.0)))
	var record: Dictionary = {"kind": MARK_KIND_BLOOD_DROP, "position": position, "normal": facing,
		"texture": str(drop["mark_texture"]), "radius": float(drop["mark_radius"]), "up_hint": up_hint,
		"admitted": int(drop.get("admitted", -1))}
	var probe: int = int(drop.get("probe", -1))
	if defer_marks:
		_queue_record(record, probe)
	else:
		_build_now(record, probe)


## Tells `mark_retired(node, reason, pushed_by)` before the node is freed.
func _retire(collection: Array[Dictionary], index: int) -> void:
	if latency_observer != null:
		if is_same(collection, _transient) and collection[index].has("probe"):
			latency_observer.call(&"mark_unbuilt", int(collection[index]["probe"]), &"drop_evicted")
		elif is_same(collection, _marks) or is_same(collection, _blood_marks):
			latency_observer.call(&"mark_retired", collection[index].get("node") as Node, _retire_reason,
				_building_kind if _retire_reason == &"budget" else &"")
	super._retire(collection, index)


func _add_bounded(collection: Array[Dictionary], record: Dictionary, limit: int) -> void:
	if latency_observer == null:
		super._add_bounded(collection, record, limit)
		return
	var before: StringName = _retire_reason
	_retire_reason = &"budget"
	super._add_bounded(collection, record, limit)
	_retire_reason = before


func _advance_collection(collection: Array[Dictionary], elapsed_ms: int) -> void:
	if latency_observer == null:
		super._advance_collection(collection, elapsed_ms)
		return
	var before: StringName = _retire_reason
	_retire_reason = &"age"
	super._advance_collection(collection, elapsed_ms)
	_retire_reason = before


func _clear_collection(collection: Array[Dictionary]) -> void:
	if latency_observer == null:
		super._clear_collection(collection)
		return
	var before: StringName = _retire_reason
	_retire_reason = &"reset"
	super._clear_collection(collection)
	_retire_reason = before


func _retire_for(reason: StringName, collection: Array[Dictionary], index: int) -> void:
	if latency_observer == null:
		_retire(collection, index)
		return
	var before: StringName = _retire_reason
	_retire_reason = reason
	_retire(collection, index)
	_retire_reason = before


func pending_mark_count() -> int:
	return _pending_marks.size()


func _queue_mark(kind: StringName, position: Vector3, normal: Vector3, texture_path: String, flat_fallback: bool = true) -> void:
	_make_room()
	# All the mark may land on later; read first, since building the index walks the world.
	var admitted := -1
	if is_inside_tree():
		admitted = int(_decals().call("admitted_count"))
	var record: Dictionary = {"kind": kind, "position": position, "normal": normal,
		"texture": texture_path, "stamp": _process_calls, "admitted": admitted}
	if not flat_fallback:
		record["flat_fallback"] = false
	# Only while the capture watches: the game's records carry no such key.
	if latency_observer != null:
		record["probe"] = int(latency_observer.call(&"mark_queued", kind, _process_calls))
	_append_pending(record)


## `admitted` and the probe are the hit's; `stamp` is now, so the wait counts from the landing.
func _queue_record(record: Dictionary, probe: int) -> void:
	_make_room()
	record["stamp"] = _process_calls
	if probe >= 0 and latency_observer != null:
		record["probe"] = probe
	_append_pending(record)


func _make_room() -> void:
	if _pending_marks.size() >= PENDING_MARKS_MAX:
		var evicted: Dictionary = _pending_marks.pop_front()
		marks_dropped += 1
		FrameProfiler.count(&"impact marks dropped")
		if latency_observer != null:
			latency_observer.call(&"mark_unbuilt", int(evicted.get("probe", -1)), &"queue_full")


func _append_pending(record: Dictionary) -> void:
	_pending_marks.append(record)
	marks_queued += 1
	FrameProfiler.count(&"impact marks queued")
	set_process(true)


func _drain_marks(limit: int) -> int:
	FrameProfiler.begin(&"impact/mark_drain")
	var built := 0
	while built < limit and not _pending_marks.is_empty():
		var record: Dictionary = _pending_marks.pop_front()
		var waited: int = _process_calls - int(record["stamp"])
		mark_wait_frames_max = maxi(mark_wait_frames_max, waited)
		FrameProfiler.count(&"impact mark wait frames", waited)
		if waited > MARK_LATE_AFTER_FRAMES:
			marks_late += 1
			FrameProfiler.count(&"impact marks late")
		_build_now(record, int(record.get("probe", -1)))
		built += 1
	FrameProfiler.end(&"impact/mark_drain")
	if _pending_marks.is_empty():
		set_process(false)
	return built


func _process(_delta: float) -> void:
	_process_calls += 1
	_drain_marks(maxi(1, marks_per_frame))


## Ignores `marks_per_frame`.
func flush_pending_marks() -> int:
	return _drain_marks(_pending_marks.size())


func _clear_pending_marks() -> void:
	if latency_observer != null:
		for record: Dictionary in _pending_marks:
			latency_observer.call(&"mark_unbuilt", int(record.get("probe", -1)), &"queue_cleared")
	_pending_marks.clear()
	set_process(false)


## Limited to what the index held at `record.admitted` (-1: everything); `probe` -1 is none.
func _build_now(record: Dictionary, probe: int) -> void:
	var position: Vector3 = record["position"]
	var normal: Vector3 = record["normal"]
	var texture_path: String = record["texture"]
	var made_before: int = int(_created["marks"])
	_gather_through = int(record.get("admitted", -1))
	if latency_observer != null:
		_building_kind = record["kind"]
	var blood: bool = record["kind"] == MARK_KIND_BLOOD_DROP
	if blood:
		_build_blood_drop_mark(position, normal, texture_path, float(record["radius"]), record["up_hint"])
	else:
		_build_wall_mark(position, normal, texture_path, bool(record.get("flat_fallback", true)))
	_building_kind = &""
	_gather_through = -1
	if probe >= 0 and latency_observer != null:
		_report_mark(probe, made_before, position, _process_calls, _blood_marks if blood else _marks)


## A build adds at most one entry, at the end; none means a broken brush or no surface.
func _report_mark(probe: int, made_before: int, position: Vector3, process_calls: int,
		collection: Array[Dictionary]) -> void:
	if int(_created["marks"]) > made_before and not collection.is_empty():
		var node: Node = collection.back().get("node") as Node
		var projected: bool = node != null and node.has_meta("projected_decal")
		latency_observer.call(&"mark_built", probe, &"projected" if projected else &"flat", node, process_calls)
		return
	latency_observer.call(&"mark_unbuilt", probe, &"broken_brush" if _inside_broken_brush(position) else &"no_surface")


## `active_marks` and `mark_budget` count bullet holes only; blood has its own keys.
func get_diagnostics() -> Dictionary:
	var report: Dictionary = super.get_diagnostics()
	report["active_blood_marks"] = _blood_marks.size()
	report["blood_budget"] = blood_budget
	report["blood_mark_budget"] = _blood_limit()
	report["pending_marks"] = _pending_marks.size()
	report["marks_queued"] = marks_queued
	report["marks_dropped"] = marks_dropped
	report["marks_late"] = marks_late
	report["mark_wait_frames_max"] = mark_wait_frames_max
	return report
