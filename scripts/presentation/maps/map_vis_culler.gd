## Hides what the original never submitted: `R_AddWorldSurfaces` (tr_world.c) for the world, the
## server's PVS and area test (sv_snapshot.c:372-408) and `CG_Mover`'s clip (cg_ents.c:916-973) for
## brush entities. The only writer of their meshes' `visible`, and it changes nothing else.
extends Node3D

const MapVisibility = preload("res://scripts/adapters/maps/map_visibility.gd")
const FarclipRules = preload("res://scripts/domain/maps/map_farclip_rules.gd")
const AreaRules = preload("res://scripts/domain/maps/map_area_rules.gd")
const SourceAxes = preload("res://scripts/domain/space/source_axes.gd")

const PROCESS_PRIORITY := 1000
## Lets the owner of the scope state, which cannot import presentation, reach this node.
const GROUP := &"map_vis_culler"
## Gives `BoxOnPlaneSide`'s `>=` ties back from a Camera3D's float noise (design, "Plane ties").
const PLANE_TIE_UNITS := 0.002
## An eye or entity whose area was never given. Not -1, which is a real and different answer.
const AREA_NOT_GIVEN := -2
## `InitMover`'s binary movers (g_mover.c:971-972), driven by `Use_BinaryMover` and `Reached_BinaryMover`.
const PORTAL_MOVERS: PackedStringArray = ["func_door", "func_door_rotating", "func_button", "func_plat"]

var space_root: Node3D
var visibility: MapVisibility
var source_units_per_metre: float = 32.0
var enabled: bool = true
## Off: the PVS half alone, as a comparison baseline. Set it before a frame.
var leaf_frustum: bool = true:
	set(value):
		leaf_frustum = value
		_view_valid = false
		_current_cluster = -2
## Off: no area test, as a comparison baseline. Set it before a frame.
var area_rule: bool = true:
	set(value):
		area_rule = value
		_view_valid = false
		_current_cluster = -2
		_current_area = AREA_NOT_GIVEN
		_area_mask = PackedByteArray()
		_marked_cluster = -2
		_entities_for_cluster.clear()
## `cg.zoomed` (cg_draw.c:2691-2722): a clip scales by `cg_farclipZoomValue` (cg_ents.c:936-937).
var zoomed: bool = false:
	set(value):
		if value == zoomed:
			return
		zoomed = value
		_view_valid = false

var _groups: Array[Node3D] = []
var _group_leaves: Array[PackedInt32Array] = []
## Drawn meshes only, never the entity body, whose `visible` is gameplay state (a broken breakable).
var _entity_nodes: Array[Array] = []
var _entity_clusters: Array[PackedInt32Array] = []
var _entity_last_cluster := PackedInt32Array()
var _entity_clip: Array[PackedInt32Array] = []
## 1 while `CG_Mover` would draw nothing for it from the eye last resolved.
var _entity_clipped := PackedByteArray()
var _clip_entities := PackedInt32Array()
var _clip_powerups := PackedInt32Array()
var _clip_legs := PackedInt32Array()
var _clip_torso := PackedInt32Array()
var _entity_anchor: Array[Node3D] = []
var _entity_anchor_rest: Array[Transform3D] = []
var _entity_anchor_linked: Array[Transform3D] = []
var _entity_origin: PackedVector3Array = PackedVector3Array()
var _entity_box: Array[Array] = []
var _entity_link_box: Dictionary = {}
## `areanum` and `areanum2` per entity (sv_world.c:286-316), or `AREA_NOT_GIVEN`.
var _entity_area := PackedInt32Array()
var _entity_area2 := PackedInt32Array()
## Their pair is the first position's: `SV_AdjustAreaPortalState` reads the mover's link at the
## call (sv_game.c:202-210), and both calls are made standing there.
var _portal_entities := PackedInt32Array()
var _portal_area := PackedInt32Array()
var _portal_area2 := PackedInt32Array()
var _portal_held := PackedInt32Array()
var _entity_moves_portal := PackedByteArray()
## Only a team's master moves a portal (g_mover.c:706, 813).
var _portal_teams: Dictionary = {}
var _areas: AreaRules = null
var _areas_ready: bool = false
var _area_mask := PackedByteArray()
var _entities_for_cluster: Dictionary = {}
## -2 means "nothing resolved yet", which is distinct from -1, outside the world.
var _current_cluster: int = -2
var _current_entity_cluster: int = -2
## By the collision tree (sv_snapshot.c:312-313); decides the entities and the renderer's mask.
var _current_area: int = AREA_NOT_GIVEN
var _camera: Camera3D = null
var _view_valid: bool = false
var _view_transform := Transform3D.IDENTITY
var _view_projection := Projection.IDENTITY
var _view_root := Transform3D.IDENTITY

## One index space: leaf `l` is node `_first_leaf + l`.
## 0 not prepared, 1 ready, -1 the tables have no boxes (a fixture): the PVS half only.
var _walk_state: int = 0
var _first_leaf: int = 0
var _child_front := PackedInt32Array()
var _child_back := PackedInt32Array()
var _parent := PackedInt32Array()
## Every box's corners by octant: bit 0, 1, 2 set takes the maximum on x, y, z.
var _corners: Array[PackedVector3Array] = []
## `visframe` (tr_world.c): which nodes and leaves `_vis_count` marked, for `_marked_cluster`.
var _visframe := PackedInt32Array()
var _vis_count: int = 0
var _marked_cluster: int = -2
## A leaf with no faces adds nothing in `R_RecursiveWorldNode`, so it is neither marked nor walked.
var _face_leaves := PackedInt32Array()
var _leaf_groups: Array[PackedInt32Array] = []
## A holder's `visible` is touched only when its count of lit leaves crosses zero.
var _group_refs := PackedInt32Array()
var _lit := PackedInt32Array()
var _lit_count: int = 0
var _lit_stamp := PackedInt32Array()
var _stamp: int = 0
var _found := PackedInt32Array()
var _stack_node := PackedInt32Array()
var _stack_bits := PackedInt32Array()
var _resync: bool = true


func configure(source: MapVisibility, root: Node3D, unit_scale: float) -> void:
	visibility = source
	space_root = root
	source_units_per_metre = unit_scale
	_areas_ready = false


func add_group(holder: Node3D, leaves: PackedInt32Array) -> void:
	_groups.append(holder)
	_group_leaves.append(leaves)
	_walk_state = 0


func group_count() -> int:
	return _groups.size()


## `R_AddBrushModelSurfaces` only frustum-tests the model; `SV_AddEntitiesVisibleFromPoint` never
## sends one outside the PVS: no clusters, never visible.
## `clip` is `MapFarclipRules.parse` of its keys; `origin` is the `s.origin` `CG_Mover` measures
## from. `areas` and `moves_portal` come from a bundle; no box and no `areas`: PVS only.
func add_entity(meshes: Array[Node3D], clusters: PackedInt32Array, last_cluster: int,
		anchor: Node3D = null, origin: Vector3 = Vector3.ZERO, model_box: Array[Vector3] = [],
		clip: PackedInt32Array = PackedInt32Array(),
		areas: Vector2i = Vector2i(AREA_NOT_GIVEN, AREA_NOT_GIVEN), moves_portal: int = -1) -> void:
	var index := _entity_nodes.size()
	_entities_for_cluster.clear()
	_entity_nodes.append(meshes)
	_entity_clusters.append(clusters)
	_entity_last_cluster.append(last_cluster)
	_entity_clip.append(clip)
	_entity_clipped.append(0)
	if clip.size() == 3:
		_clip_entities.append(index)
		_clip_powerups.append(clip[0])
		_clip_legs.append(clip[1])
		_clip_torso.append(clip[2])
	var rest := _anchor_transform(anchor) if anchor != null else Transform3D.IDENTITY
	_entity_anchor.append(anchor)
	_entity_anchor_rest.append(rest)
	_entity_anchor_linked.append(rest)
	_entity_origin.append(origin)
	_entity_box.append(model_box)
	if areas.x == AREA_NOT_GIVEN and model_box.size() == 2 and _ensure_areas() != null:
		var link := visibility.link_entity_box(origin + model_box[0] - Vector3.ONE, origin + model_box[1] + Vector3.ONE)
		areas = Vector2i(int(link.get("area", AREA_NOT_GIVEN)), int(link.get("area2", AREA_NOT_GIVEN)))
	_entity_area.append(areas.x)
	_entity_area2.append(areas.y)
	var mover := moves_portal == 1 or (moves_portal < 0 and _moves_portal(anchor))
	_entity_moves_portal.append(1 if mover else 0)
	# sv_game.c:206: a mover with no second area does nothing, ever.
	if mover and areas.x >= 0 and areas.y >= 0:
		_portal_entities.append(index)
		_portal_area.append(areas.x)
		_portal_area2.append(areas.y)
		_portal_held.append(0)


## g_mover.c:706-708, 813-815; `G_FindTeams` (g_main.c:496-528). Relies on registration in entity order.
func _moves_portal(anchor: Node3D) -> bool:
	if anchor == null or not is_instance_valid(anchor):
		return false
	var fields: Variant = anchor.get(&"source_fields")
	if not fields is Dictionary:
		return false
	if str((fields as Dictionary).get("classname", "")).to_lower() not in PORTAL_MOVERS:
		return false
	var team := str((fields as Dictionary).get("team", ""))
	if team.is_empty():
		return true
	if _portal_teams.has(team):
		return false
	_portal_teams[team] = true
	return true


func _ensure_areas() -> AreaRules:
	if _areas_ready:
		return _areas
	_areas_ready = true
	_areas = null
	if visibility != null and visibility.has_areas():
		_areas = AreaRules.new()
		_areas.configure(visibility.leaf_areas)
	return _areas


## A mover's `portal_holds` is the match's word. A posed mover has no state, so one off its first
## position holds a portal too: it cannot have got there without being used.
func update_area_portals() -> bool:
	if _portal_entities.is_empty() or not area_rule or _ensure_areas() == null:
		return false
	var changed := false
	for slot in range(_portal_entities.size()):
		var index := _portal_entities[slot]
		var anchor := _entity_anchor[index]
		if not is_instance_valid(anchor):
			continue
		var told: Variant = anchor.get(&"portal_holds")
		var holds: int = int(told) if told is int else 0
		if holds < 1 and not _entity_anchor_linked[index].is_equal_approx(_entity_anchor_rest[index]):
			holds = 1
		while _portal_held[slot] != holds:
			var open := _portal_held[slot] < holds
			if not _areas.adjust(_portal_area[slot], _portal_area2[slot], open):
				_portal_held[slot] = holds
				break
			_portal_held[slot] += 1 if open else -1
			changed = true
	if changed:
		_entities_for_cluster.clear()
	return changed


## As `G_MoverTeam` relinks a mover each move, by `SV_LinkEntity` (sv_world.c): origin plus model
## bounds, or once rotated a `RadiusFromBounds` cube around the origin; either widened by one unit.
func relink_moved_entities() -> bool:
	var changed := false
	for index in range(_entity_anchor.size()):
		var anchor := _entity_anchor[index]
		var box: Array = _entity_box[index]
		if anchor == null or not is_instance_valid(anchor) or box.size() != 2:
			continue
		var now := _anchor_transform(anchor)
		if now.is_equal_approx(_entity_anchor_linked[index]):
			continue
		_entity_anchor_linked[index] = now
		var rest := _entity_anchor_rest[index]
		var origin := _entity_origin[index] + godot_to_source(now.origin - rest.origin, source_units_per_metre)
		var mins: Vector3 = box[0]
		var maxs: Vector3 = box[1]
		var abs_mins := origin + mins
		var abs_maxs := origin + maxs
		if not now.basis.is_equal_approx(rest.basis):
			var radius := radius_from_bounds(mins, maxs)
			abs_mins = origin - Vector3.ONE * radius
			abs_maxs = origin + Vector3.ONE * radius
		# A spinner moves every frame and its cube does not: no relink, no answers thrown away.
		var linked_box := AABB(abs_mins, abs_maxs - abs_mins)
		if _entity_link_box.get(index) == linked_box:
			continue
		_entity_link_box[index] = linked_box
		var link := visibility.link_entity_box(abs_mins - Vector3.ONE, abs_maxs + Vector3.ONE)
		_entity_clusters[index] = link["clusters"]
		_entity_last_cluster[index] = int(link["last_cluster"])
		_entity_area[index] = int(link.get("area", AREA_NOT_GIVEN))
		_entity_area2[index] = int(link.get("area2", AREA_NOT_GIVEN))
		changed = true
	if changed:
		_entities_for_cluster.clear()
	return changed


## q_math.c RadiusFromBounds: the length of the corner made of each axis's larger extent.
static func radius_from_bounds(mins: Vector3, maxs: Vector3) -> float:
	return Vector3(maxf(absf(mins.x), absf(maxs.x)), maxf(absf(mins.y), absf(maxs.y)),
		maxf(absf(mins.z), absf(maxs.z))).length()


func _anchor_transform(anchor: Node3D) -> Transform3D:
	if is_instance_valid(space_root) and anchor.is_inside_tree() and space_root.is_inside_tree():
		return space_root.global_transform.affine_inverse() * anchor.global_transform
	return anchor.transform


func entity_count() -> int:
	return _entity_nodes.size()


## Entities with a `farclip`, `closeclip` or `lod` that `CG_Mover` tests.
func clip_count() -> int:
	return _clip_entities.size()


## For a bundle: node paths relative to `root`. The entity links are the ones in force now.
func registration(root: Node) -> Dictionary:
	var groups: Array = []
	for index in range(_groups.size()):
		var holder := _groups[index]
		if not is_instance_valid(holder) or not root.is_ancestor_of(holder):
			continue
		groups.append({"path": String(root.get_path_to(holder)), "leaves": _group_leaves[index]})
	var entities: Array = []
	for index in range(_entity_nodes.size()):
		var meshes := PackedStringArray()
		for raw: Variant in _entity_nodes[index]:
			if is_instance_valid(raw) and root.is_ancestor_of(raw as Node):
				meshes.append(String(root.get_path_to(raw as Node)))
		var anchor: Variant = _entity_anchor[index]
		entities.append({
			"meshes": meshes,
			"clusters": _entity_clusters[index],
			"last_cluster": _entity_last_cluster[index],
			"anchor": String(root.get_path_to(anchor as Node)) if is_instance_valid(anchor) and root.is_ancestor_of(anchor as Node) else "",
			"origin": _entity_origin[index],
			"box": _entity_box[index],
			"clip": _entity_clip[index],
			"areas": Vector2i(_entity_area[index], _entity_area2[index]),
			"moves_portal": _entity_moves_portal[index],
		})
	return {"groups": groups, "entities": entities}


## Returns an empty string, or the first path that is not there or row that lost its leaves.
func restore_registration(rows: Dictionary, root: Node) -> String:
	for raw: Variant in rows.get("groups", []):
		var row := raw as Dictionary
		var holder := root.get_node_or_null(NodePath(str(row.get("path", "")))) as Node3D
		if holder == null:
			return "vis_group_missing_%s" % str(row.get("path", ""))
		if not row.get("leaves") is PackedInt32Array:
			return "vis_group_leaves_missing_%s" % str(row.get("path", ""))
		add_group(holder, row["leaves"] as PackedInt32Array)
	for raw: Variant in rows.get("entities", []):
		var row := raw as Dictionary
		var meshes: Array[Node3D] = []
		for path: String in row.get("meshes", PackedStringArray()) as PackedStringArray:
			var mesh := root.get_node_or_null(NodePath(path)) as Node3D
			if mesh == null:
				return "vis_entity_mesh_missing_%s" % path
			meshes.append(mesh)
		var anchor: Node3D = null
		var anchor_path := str(row.get("anchor", ""))
		if not anchor_path.is_empty():
			anchor = root.get_node_or_null(NodePath(anchor_path)) as Node3D
			if anchor == null:
				return "vis_entity_anchor_missing_%s" % anchor_path
		var box: Array[Vector3] = []
		box.assign(row.get("box", []) as Array)
		# An older row carries no clip; a clip not of three fields is damaged, never read as none.
		var clip := PackedInt32Array()
		if row.has("clip"):
			if not row["clip"] is PackedInt32Array or (row["clip"] as PackedInt32Array).size() not in [0, 3]:
				return "vis_entity_clip_invalid_%d" % _entity_nodes.size()
			clip = row["clip"] as PackedInt32Array
		# As the clip: a row whose areas are not two is damaged, and must not read as none.
		if row.has("areas") and not row["areas"] is Vector2i:
			return "vis_entity_areas_invalid_%d" % _entity_nodes.size()
		add_entity(meshes, row.get("clusters", PackedInt32Array()) as PackedInt32Array,
			int(row.get("last_cluster", 0)), anchor, row.get("origin", Vector3.ZERO) as Vector3, box, clip,
			row.get("areas", Vector2i(AREA_NOT_GIVEN, AREA_NOT_GIVEN)) as Vector2i, int(row.get("moves_portal", -1)))
	return ""


func _ready() -> void:
	process_priority = PROCESS_PRIORITY
	set_process(true)
	add_to_group(GROUP)


func set_zoomed(value: bool) -> void:
	zoomed = value


func _process(_delta: float) -> void:
	if not enabled or visibility == null or not visibility.has_vis():
		return
	var camera := get_viewport().get_camera_3d() if is_inside_tree() else null
	if camera == null:
		return
	var relinked := relink_moved_entities()
	var doors_moved := update_area_portals()
	var moved := not _same_view(camera)
	if not moved and not relinked and not doors_moved:
		return
	var entity_cluster := _current_entity_cluster
	var eye_area := _current_area
	var clip_changed := false
	if moved:
		entity_cluster = entity_cluster_at_camera(camera)
		eye_area = area_at_camera(camera)
		# Before `_apply_entities`, which reads the answer. The eye moves the clip even when
		# the cluster does not, so this is not behind the cluster test.
		clip_changed = update_clips(_camera_source_position(camera))
	var area_moved := doors_moved or eye_area != _current_area
	if relinked or clip_changed or area_moved or entity_cluster != _current_entity_cluster or camera != _camera:
		_apply_entities(entity_cluster, eye_area)
	_camera = camera
	var mask_moved := area_moved and _update_area_mask(eye_area)
	if not moved and not mask_moved:
		return
	var cluster := cluster_at_camera(camera)
	if _walkable() and leaf_frustum:
		_current_cluster = cluster
		_mark_leaves(cluster)
		_answer(_walk_world(camera))
	elif cluster != _current_cluster or mask_moved:
		_apply_marked(cluster)


## Zoom, the death and spectator views and a resized window all arrive through the projection.
func _same_view(camera: Camera3D) -> bool:
	var transform := camera.global_transform
	var projection := camera.get_camera_projection()
	var map_root := space_root.global_transform if is_instance_valid(space_root) else Transform3D.IDENTITY
	if _view_valid and camera == _camera and transform == _view_transform \
			and projection == _view_projection and map_root == _view_root:
		return true
	_view_valid = true
	_view_transform = transform
	_view_projection = projection
	_view_root = map_root
	return false


## By the render tree (`R_PointInLeaf`), which `R_MarkLeaves` culls the world by.
func cluster_at_camera(camera: Camera3D) -> int:
	return visibility.cluster_at(_camera_source_position(camera))


## By the collision tree (`CM_PointLeafnum`), which decides the entities a client is sent.
func entity_cluster_at_camera(camera: Camera3D) -> int:
	return visibility.collision_cluster_at(_camera_source_position(camera))


func area_at_camera(camera: Camera3D) -> int:
	if not area_rule or _ensure_areas() == null:
		return AREA_NOT_GIVEN
	return visibility.collision_area_at(_camera_source_position(camera))


func _camera_source_position(camera: Camera3D) -> Vector3:
	var point := camera.global_position
	if is_instance_valid(space_root):
		point = space_root.global_transform.affine_inverse() * point
	return godot_to_source(point, source_units_per_metre)


## The PVS half, so a capture can settle the scene without a camera; the next frame with a
## camera answers by the whole rule again.
func apply_cluster(cluster: int) -> void:
	apply_view(cluster, cluster)


## `area` not given: nothing is tested against areas.
func apply_view(cluster: int, entity_cluster: int, area: int = AREA_NOT_GIVEN) -> void:
	_update_area_mask(area)
	_apply_marked(cluster)
	_apply_entities(entity_cluster, area)
	_view_valid = false


## `CM_WriteAreaBits` as the renderer holds it (tr_scene.c:332-349): leaves are marked anew only
## when the mask really changed. Set before anything is marked.
func _update_area_mask(area: int) -> bool:
	var mask := PackedByteArray()
	if area != AREA_NOT_GIVEN and area_rule and _ensure_areas() != null:
		mask = _areas.area_mask(area)
	if mask == _area_mask:
		return false
	_area_mask = mask
	_marked_cluster = -2
	return true


func _apply_marked(cluster: int) -> void:
	_current_cluster = cluster
	_prepare_walk()
	_answer(_collect_marked(cluster))


## `CG_Mover`'s clip from `eye` in source units; `_apply_entities` ANDs it with what was sent.
func update_clips(eye: Vector3) -> bool:
	var changed := false
	for slot in range(_clip_entities.size()):
		var index := _clip_entities[slot]
		var clipped := 1 if FarclipRules.is_hidden(_clip_powerups[slot], _clip_legs[slot],
				_clip_torso[slot], _entity_origin[index], eye, zoomed) else 0
		if clipped != _entity_clipped[index]:
			_entity_clipped[index] = clipped
			changed = true
	return changed


func is_entity_clipped(index: int) -> bool:
	return _entity_clipped[index] != 0


func _apply_entities(entity_cluster: int, eye_area: int = AREA_NOT_GIVEN) -> void:
	_current_entity_cluster = entity_cluster
	_current_area = eye_area
	# A cluster is not one area on every map, so the area is in the key. The `+ 2`s lift the -2
	# both can hold to a row and column of zero; no map has 4096 areas.
	var key := (entity_cluster + 2) * 4096 + eye_area + 2
	if not _entities_for_cluster.has(key):
		_entities_for_cluster[key] = _resolve_entities(entity_cluster, eye_area)
	var sent: PackedByteArray = _entities_for_cluster[key]
	for index in range(_entity_nodes.size()):
		_set_entity_visible(index, sent[index] != 0 and _entity_clipped[index] == 0)


func _resolve_entities(cluster: int, eye_area: int = AREA_NOT_GIVEN) -> PackedByteArray:
	var sent := PackedByteArray()
	sent.resize(_entity_nodes.size())
	var areas := _ensure_areas() if eye_area != AREA_NOT_GIVEN and area_rule else null
	for index in range(_entity_nodes.size()):
		# The area test comes first in `SV_AddEntitiesVisibleFromPoint` (sv_snapshot.c:372-380).
		if areas != null and _entity_area[index] != AREA_NOT_GIVEN \
				and not areas.sends_entity(eye_area, _entity_area[index], _entity_area2[index]):
			continue
		var visible := visibility.is_entity_visible(cluster, _entity_clusters[index],
			_entity_last_cluster[index])
		sent[index] = 1 if visible else 0
	return sent


func _set_entity_visible(index: int, visible: bool) -> void:
	for raw: Variant in _entity_nodes[index]:
		var mesh := raw as Node3D
		if is_instance_valid(mesh):
			mesh.visible = visible


## Build what the walk reads, once. Late, because a bundle registers after the node enters
## the tree. A tree that visits a node twice is refused here rather than hanging a frame.
func _prepare_walk() -> void:
	if _walk_state != 0:
		return
	var node_count := visibility.nodes.size() / 3
	var leaf_count := visibility.leafs.size() / 3
	_first_leaf = node_count
	_leaf_groups = []
	_leaf_groups.resize(leaf_count)
	_group_refs.resize(_groups.size())
	_group_refs.fill(0)
	_face_leaves = PackedInt32Array()
	for group in range(_groups.size()):
		for leaf: int in _group_leaves[group]:
			var held: PackedInt32Array = _leaf_groups[leaf]
			if held.is_empty():
				_face_leaves.append(leaf)
			held.append(group)
			_leaf_groups[leaf] = held
	_lit_stamp.resize(leaf_count)
	_lit_stamp.fill(-1)
	_lit.resize(_face_leaves.size())
	_found.resize(_face_leaves.size())
	_lit_count = 0
	_stamp = 0
	_visframe.resize(node_count + leaf_count)
	_visframe.fill(-1)
	_vis_count = 0
	_marked_cluster = -2
	_resync = true
	_parent.resize(node_count + leaf_count)
	_parent.fill(-1)
	_child_front.resize(node_count)
	_child_back.resize(node_count)
	var visits := PackedByteArray()
	visits.resize(node_count + leaf_count)
	for node in range(node_count):
		for side in [0, 1]:
			var child := visibility.nodes[node * 3 + 1 + side]
			var index := child if child >= 0 else node_count - (child + 1)
			if visits[index] != 0:
				push_warning("map_vis_culler: the BSP tree reaches node %d twice; the PVS alone decides" % index)
				_walk_state = -1
				return
			visits[index] = 1
			_parent[index] = node
			if side == 0:
				_child_front[node] = index
			else:
				_child_back[node] = index
	var boxes := visibility.node_bounds + visibility.leaf_bounds
	if node_count == 0 or boxes.size() != (node_count + leaf_count) * 6:
		_walk_state = -1
		return
	_corners = []
	for octant in range(8):
		var corners := PackedVector3Array()
		corners.resize(node_count + leaf_count)
		var x := 3 if octant & 1 else 0
		var y := 4 if octant & 2 else 1
		var z := 5 if octant & 4 else 2
		for index in range(node_count + leaf_count):
			var base := index * 6
			corners[index] = Vector3(boxes[base + x], boxes[base + y], boxes[base + z])
		_corners.append(corners)
	_stack_node.resize(node_count + leaf_count + 2)
	_stack_bits.resize(node_count + leaf_count + 2)
	_walk_state = 1


func _walkable() -> bool:
	_prepare_walk()
	return _walk_state == 1


## `R_MarkLeaves` (tr_world.c:569-640), for the leaves that hold faces. Only a new cluster or a
## new mask marks anew, and `tr.viewCluster == -1` marks everything, past the mask too.
func _mark_leaves(cluster: int) -> void:
	if cluster == _marked_cluster:
		return
	_marked_cluster = cluster
	_vis_count += 1
	var count := _vis_count
	var first_leaf := _first_leaf
	var parent := _parent
	var visframe := _visframe
	var leafs := visibility.leafs
	var bits := visibility.vis_bits
	var clusters := visibility.cluster_count
	var everything := cluster < 0 or cluster >= clusters
	var row := cluster * visibility.bytes_per_cluster
	var mask := _area_mask
	var masked := not mask.is_empty()
	var areas := visibility.leaf_areas
	for leaf: int in _face_leaves:
		if not everything:
			var member := leafs[leaf * 3]
			if member < 0 or member >= clusters or bits[row + (member >> 3)] & (1 << (member & 7)) == 0:
				continue
			# A negative area is `AreaRules`' clustered leaf in no area: it passes.
			if masked and areas[leaf] >= 0 and mask[areas[leaf]] != 0:
				continue
		var index := first_leaf + leaf
		while index >= 0 and visframe[index] != count:
			visframe[index] = count
			index = parent[index]


func _collect_marked(cluster: int) -> int:
	var found := 0
	var everything := cluster < 0 or cluster >= visibility.cluster_count
	for leaf: int in _face_leaves:
		var member := visibility.leafs[leaf * 3]
		if everything or (member >= 0 and member < visibility.cluster_count and visibility.is_cluster_visible(cluster, member)):
			if not everything and not _area_mask.is_empty() and visibility.leaf_areas[leaf] >= 0 \
					and _area_mask[visibility.leaf_areas[leaf]] != 0:
				continue
			_found[found] = leaf
			found += 1
	return found


## Four inward side planes as `R_SetupFrustum` (tr_main.c:508) leaves them, no near or far, then
## `R_RecursiveWorldNode` (tr_world.c:352-495) with `BoxOnPlaneSide` (q_math.c).
func _walk_world(camera: Camera3D) -> int:
	var frustum := camera.get_frustum()
	var to_map := Transform3D.IDENTITY
	if is_instance_valid(space_root):
		to_map = space_root.global_transform.affine_inverse()
	var normals: Array[Vector3] = []
	var dists := PackedFloat64Array()
	for index in range(2, 6):
		var plane: Plane = to_map * (frustum[index] as Plane)
		# The plane turned to source axes and flipped to face inwards: `source_axes.gd`'s swap, negated.
		normals.append(Vector3(plane.normal.x, -plane.normal.z, -plane.normal.y))
		dists.append(-plane.d * source_units_per_metre - PLANE_TIE_UNITS)
	var n0 := normals[0]
	var n1 := normals[1]
	var n2 := normals[2]
	var n3 := normals[3]
	var d0 := dists[0]
	var d1 := dists[1]
	var d2 := dists[2]
	var d3 := dists[3]
	var far0 := _corners[_octant(n0)]
	var far1 := _corners[_octant(n1)]
	var far2 := _corners[_octant(n2)]
	var far3 := _corners[_octant(n3)]
	var near0 := _corners[7 - _octant(n0)]
	var near1 := _corners[7 - _octant(n1)]
	var near2 := _corners[7 - _octant(n2)]
	var near3 := _corners[7 - _octant(n3)]
	var visframe := _visframe
	var count := _vis_count
	var first_leaf := _first_leaf
	var front := _child_front
	var back := _child_back
	var stack_node := _stack_node
	var stack_bits := _stack_bits
	var into := _found
	var found := 0
	stack_node[0] = 0
	stack_bits[0] = 15
	var top := 0
	while top >= 0:
		var index := stack_node[top]
		var bits := stack_bits[top]
		top -= 1
		if visframe[index] != count:
			continue
		if bits != 0:
			if bits & 1:
				if n0.dot(far0[index]) < d0:
					continue
				if n0.dot(near0[index]) >= d0:
					bits &= 14
			if bits & 2:
				if n1.dot(far1[index]) < d1:
					continue
				if n1.dot(near1[index]) >= d1:
					bits &= 13
			if bits & 4:
				if n2.dot(far2[index]) < d2:
					continue
				if n2.dot(near2[index]) >= d2:
					bits &= 11
			if bits & 8:
				if n3.dot(far3[index]) < d3:
					continue
				if n3.dot(near3[index]) >= d3:
					bits &= 7
		if index >= first_leaf:
			into[found] = index - first_leaf
			found += 1
			continue
		stack_node[top + 1] = back[index]
		stack_bits[top + 1] = bits
		top += 2
		stack_node[top] = front[index]
		stack_bits[top] = bits
	return found


static func _octant(normal: Vector3) -> int:
	return (1 if normal.x >= 0.0 else 0) | (2 if normal.y >= 0.0 else 0) | (4 if normal.z >= 0.0 else 0)


## New leaves count up before old ones count down, so a holder held by one of each never blinks.
func _answer(found: int) -> void:
	var stamp := _stamp + 1
	_stamp = stamp
	var was := stamp - 1
	var lit_stamp := _lit_stamp
	var into := _found
	for at in range(found):
		var leaf := into[at]
		if lit_stamp[leaf] != was:
			for group: int in _leaf_groups[leaf]:
				if _group_refs[group] == 0 and not _resync:
					_set_group_visible(group, true)
				_group_refs[group] += 1
		lit_stamp[leaf] = stamp
	var old := _lit
	for at in range(_lit_count):
		var leaf := old[at]
		if lit_stamp[leaf] != stamp:
			for group: int in _leaf_groups[leaf]:
				_group_refs[group] -= 1
				if _group_refs[group] == 0 and not _resync:
					_set_group_visible(group, false)
	_lit = into
	_found = old
	_lit_count = found
	if _resync:
		_resync = false
		for group in range(_groups.size()):
			_set_group_visible(group, _group_refs[group] > 0)


func _set_group_visible(group: int, shown: bool) -> void:
	var holder := _groups[group]
	if is_instance_valid(holder):
		holder.visible = shown


func show_everything() -> void:
	_current_cluster = -2
	_current_entity_cluster = -2
	_current_area = AREA_NOT_GIVEN
	_area_mask = PackedByteArray()
	_marked_cluster = -2
	_view_valid = false
	_resync = true
	for holder in _groups:
		if is_instance_valid(holder):
			holder.visible = true
	for index in range(_entity_nodes.size()):
		_set_entity_visible(index, true)


static func godot_to_source(point: Vector3, unit_scale: float) -> Vector3:
	return SourceAxes.to_source(point, unit_scale)
