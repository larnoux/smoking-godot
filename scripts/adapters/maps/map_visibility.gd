## The visibility half of a Tech 3 BSP, in source units; callers convert at the boundary.
## The pinned importer skips these lumps and has the wrong node record size (16 bytes, not
## 36), so this reads them from the file itself, read-only.
extends RefCounted

const LUMP_COUNT := 17
const LUMP_PLANES := 2
const LUMP_NODES := 3
const LUMP_LEAFS := 4
const LUMP_LEAFFACES := 5
const LUMP_MODELS := 7
const LUMP_VISDATA := 16
const HEADER_SIZE := 8 + LUMP_COUNT * 8
const PLANE_FLOATS := 4
const NODE_INTS := 9
const LEAF_INTS := 12
const MODEL_BYTES := 40
## The original server's MAX_TOTAL_ENT_LEAFS (sv_world.c) and MAX_ENT_CLUSTERS (server.h).
const MAX_ENTITY_LEAFS := 128
const MAX_ENTITY_CLUSTERS := 16

const AreaRules = preload("res://scripts/domain/maps/map_area_rules.gd")

## Four floats per plane: normal xyz then distance along it.
var planes := PackedFloat32Array()
## Plane index, front child, back child per node; a negative child is `-(leaf + 1)`.
var nodes := PackedInt32Array()
## Mins xyz, maxs xyz per node, as tr_bsp.c `R_LoadNodesAndLeafs` reads them: what
## `R_RecursiveWorldNode` tests against the frustum (tr_world.c:395-495).
var node_bounds := PackedInt32Array()
## Three ints per leaf: cluster, first leaf-face, leaf-face count.
var leafs := PackedInt32Array()
## Six ints per leaf, as `node_bounds`.
var leaf_bounds := PackedInt32Array()
## Per leaf, or -1 (`dleaf_t.area`, cm_load.c:292). Empty in a hand-built table: no area test.
var leaf_areas := PackedInt32Array()
var leaf_faces := PackedInt32Array()
var cluster_count := 0
var bytes_per_cluster := 0
var vis_bits := PackedByteArray()
## Worldspawn's face range, which is the only geometry the renderer's PVS walk governs.
var world_first_face := 0
var world_face_count := 0
## Mins xyz, maxs xyz per BSP model. The server, not the renderer, culls `*N` models by these.
var model_bounds := PackedFloat32Array()


## Returns an empty string on success, else a short reason.
func parse(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return "map_visibility_unreadable"
	var reason := _parse_open_file(file)
	file.close()
	return reason


func _parse_open_file(file: FileAccess) -> String:
	if file.get_length() < HEADER_SIZE:
		return "map_visibility_truncated_header"
	if file.get_buffer(4).get_string_from_ascii() != "IBSP" or file.get_32() != 46:
		return "map_visibility_not_ibsp46"
	var directory: Array[Vector2i] = []
	for index in range(LUMP_COUNT):
		var offset := int(file.get_32())
		var length := int(file.get_32())
		if offset < HEADER_SIZE or length < 0 or offset + length > file.get_length():
			return "map_visibility_lump_out_of_bounds_%d" % index
		directory.append(Vector2i(offset, length))

	planes = _floats(file, directory[LUMP_PLANES])
	if planes.size() % PLANE_FLOATS != 0:
		return "map_visibility_plane_lump_misaligned"
	var raw_nodes := _ints(file, directory[LUMP_NODES])
	if raw_nodes.size() % NODE_INTS != 0:
		return "map_visibility_node_lump_misaligned"
	nodes = PackedInt32Array()
	nodes.resize(raw_nodes.size() / NODE_INTS * 3)
	for index in range(raw_nodes.size() / NODE_INTS):
		nodes[index * 3] = raw_nodes[index * NODE_INTS]
		nodes[index * 3 + 1] = raw_nodes[index * NODE_INTS + 1]
		nodes[index * 3 + 2] = raw_nodes[index * NODE_INTS + 2]
	node_bounds = _box_columns(raw_nodes, NODE_INTS, 3)
	var raw_leafs := _ints(file, directory[LUMP_LEAFS])
	if raw_leafs.size() % LEAF_INTS != 0:
		return "map_visibility_leaf_lump_misaligned"
	leafs = PackedInt32Array()
	leafs.resize(raw_leafs.size() / LEAF_INTS * 3)
	leaf_areas = PackedInt32Array()
	leaf_areas.resize(raw_leafs.size() / LEAF_INTS)
	for index in range(raw_leafs.size() / LEAF_INTS):
		leafs[index * 3] = raw_leafs[index * LEAF_INTS]
		leaf_areas[index] = raw_leafs[index * LEAF_INTS + 1]
		leafs[index * 3 + 1] = raw_leafs[index * LEAF_INTS + 8]
		leafs[index * 3 + 2] = raw_leafs[index * LEAF_INTS + 9]
	leaf_bounds = _box_columns(raw_leafs, LEAF_INTS, 2)
	leaf_faces = _ints(file, directory[LUMP_LEAFFACES])

	var models := directory[LUMP_MODELS]
	if models.y < MODEL_BYTES:
		return "map_visibility_no_worldspawn_model"
	file.seek(models.x + 24)
	world_first_face = _signed(file.get_32())
	world_face_count = _signed(file.get_32())
	model_bounds = PackedFloat32Array()
	for index in range(models.y / MODEL_BYTES):
		file.seek(models.x + index * MODEL_BYTES)
		model_bounds.append_array(file.get_buffer(24).to_float32_array())

	var vis := directory[LUMP_VISDATA]
	if vis.y >= 8:
		file.seek(vis.x)
		cluster_count = _signed(file.get_32())
		bytes_per_cluster = _signed(file.get_32())
		var needed := cluster_count * bytes_per_cluster
		if cluster_count < 0 or bytes_per_cluster < 0 or needed > vis.y - 8:
			return "map_visibility_vis_lump_inconsistent"
		vis_bits = file.get_buffer(needed)

	if nodes.is_empty() or leafs.is_empty():
		return "map_visibility_no_tree"
	if not _tree_is_in_bounds():
		return "map_visibility_tree_out_of_bounds"
	return ""


## Plain values for a bundle to carry, since a bundle load reads no BSP.
func to_facts() -> Dictionary:
	return {
		"planes": planes, "nodes": nodes, "node_bounds": node_bounds, "leafs": leafs,
		"leaf_bounds": leaf_bounds, "leaf_areas": leaf_areas, "leaf_faces": leaf_faces,
		"cluster_count": cluster_count, "bytes_per_cluster": bytes_per_cluster,
		"vis_bits": vis_bits, "world_first_face": world_first_face,
		"world_face_count": world_face_count, "model_bounds": model_bounds,
	}


## The reverse of `to_facts`, with the checks `parse` makes; returns as `parse` does.
func from_facts(facts: Dictionary) -> String:
	var typed := {
		"planes": TYPE_PACKED_FLOAT32_ARRAY, "nodes": TYPE_PACKED_INT32_ARRAY,
		"node_bounds": TYPE_PACKED_INT32_ARRAY, "leafs": TYPE_PACKED_INT32_ARRAY,
		"leaf_bounds": TYPE_PACKED_INT32_ARRAY, "leaf_areas": TYPE_PACKED_INT32_ARRAY,
		"leaf_faces": TYPE_PACKED_INT32_ARRAY,
		"vis_bits": TYPE_PACKED_BYTE_ARRAY, "model_bounds": TYPE_PACKED_FLOAT32_ARRAY,
	}
	for key: String in typed:
		if typeof(facts.get(key)) != int(typed[key]):
			return "map_visibility_fact_%s_invalid" % key
	planes = facts["planes"]
	nodes = facts["nodes"]
	node_bounds = facts["node_bounds"]
	leafs = facts["leafs"]
	leaf_bounds = facts["leaf_bounds"]
	leaf_areas = facts["leaf_areas"]
	leaf_faces = facts["leaf_faces"]
	vis_bits = facts["vis_bits"]
	model_bounds = facts["model_bounds"]
	cluster_count = int(facts.get("cluster_count", 0))
	bytes_per_cluster = int(facts.get("bytes_per_cluster", 0))
	world_first_face = int(facts.get("world_first_face", 0))
	world_face_count = int(facts.get("world_face_count", 0))
	if planes.size() % PLANE_FLOATS != 0 or nodes.size() % 3 != 0 or leafs.size() % 3 != 0:
		return "map_visibility_facts_misaligned"
	if node_bounds.size() != nodes.size() * 2 or leaf_bounds.size() != leafs.size() * 2:
		return "map_visibility_box_facts_inconsistent"
	if leaf_areas.size() * 3 != leafs.size():
		return "map_visibility_area_facts_inconsistent"
	if cluster_count < 0 or bytes_per_cluster < 0 or vis_bits.size() != cluster_count * bytes_per_cluster:
		return "map_visibility_vis_facts_inconsistent"
	if nodes.is_empty() or leafs.is_empty():
		return "map_visibility_no_tree"
	if not _tree_is_in_bounds():
		return "map_visibility_tree_out_of_bounds"
	return ""


## Once here, so a malformed tree fails the load instead of crashing a traversal.
func _tree_is_in_bounds() -> bool:
	var plane_count := planes.size() / PLANE_FLOATS
	var node_count := nodes.size() / 3
	var leaf_count := leafs.size() / 3
	for index in range(node_count):
		if nodes[index * 3] < 0 or nodes[index * 3] >= plane_count:
			return false
		for side in range(1, 3):
			var child := nodes[index * 3 + side]
			if child >= node_count:
				return false
			if child < 0 and -(child + 1) >= leaf_count:
				return false
	for index in range(leaf_count):
		var first := leafs[index * 3 + 1]
		var count := leafs[index * 3 + 2]
		if count < 0 or first < 0 or first + count > leaf_faces.size():
			return false
	return true


## A map compiled without a PVS draws whole, as in the original.
func has_vis() -> bool:
	return cluster_count > 0 and bytes_per_cluster > 0 and not vis_bits.is_empty()


## The *renderer's* leaf (tr_world.c `R_PointInLeaf`): a point on a plane goes to the back
## child. The PVS marking, and so the camera's cluster, use this one.
func leaf_at(point: Vector3) -> int:
	return _leaf_walk(point, false)


## The *collision* leaf (cm_test.c `CM_PointLeafnum_r`): a point on a plane goes to the front
## child. The server resolves a viewer's cluster with this one (`SV_AddEntitiesVisibleFromPoint`).
func collision_leaf_at(point: Vector3) -> int:
	return _leaf_walk(point, true)


func _leaf_walk(point: Vector3, front_on_plane: bool) -> int:
	var index := 0
	# Bounded so a corrupt tree that revisits a node gives a wrong answer, not a hang.
	var steps := nodes.size() / 3 + 1
	while index >= 0 and steps > 0:
		var plane := nodes[index * 3] * PLANE_FLOATS
		var distance := planes[plane] * point.x + planes[plane + 1] * point.y \
			+ planes[plane + 2] * point.z - planes[plane + 3]
		var front := distance >= 0.0 if front_on_plane else distance > 0.0
		index = nodes[index * 3 + (1 if front else 2)]
		steps -= 1
	if index >= 0:
		return -1
	return -(index + 1)


## -1 outside the world or in a solid, which `R_MarkLeaves` (tr_world.c) treats as "see
## everything", so `is_cluster_visible` answers true from a negative cluster.
func cluster_at(point: Vector3) -> int:
	return _cluster_of(leaf_at(point))


## The *server's* cluster for a viewer here; feed this one to `is_entity_visible`.
func collision_cluster_at(point: Vector3) -> int:
	return _cluster_of(collision_leaf_at(point))


func _cluster_of(leaf: int) -> int:
	if leaf < 0 or leaf * 3 >= leafs.size():
		return -1
	return leafs[leaf * 3]


func has_areas() -> bool:
	return not leaf_areas.is_empty() and leaf_areas.size() * 3 == leafs.size()


## The *server's* area for a viewer here (sv_snapshot.c:312-313), or -1. It also decides the
## renderer's mask, which comes from the snapshot, not from `R_PointInLeaf`.
func collision_area_at(point: Vector3) -> int:
	var leaf := collision_leaf_at(point)
	if leaf < 0 or leaf >= leaf_areas.size():
		return -1
	return leaf_areas[leaf]


func is_cluster_visible(from_cluster: int, to_cluster: int) -> bool:
	if not has_vis() or from_cluster < 0 or from_cluster >= cluster_count:
		return true
	if to_cluster < 0 or to_cluster >= cluster_count:
		return true
	var byte := vis_bits[from_cluster * bytes_per_cluster + (to_cluster >> 3)]
	return byte & (1 << (to_cluster & 7)) != 0


func model_box(index: int) -> Array[Vector3]:
	if index < 0 or (index + 1) * 6 > model_bounds.size():
		return []
	var base := index * 6
	return [Vector3(model_bounds[base], model_bounds[base + 1], model_bounds[base + 2]),
		Vector3(model_bounds[base + 3], model_bounds[base + 4], model_bounds[base + 5])]


## In `CM_BoxLeafnums_r` order (cm_test.c): depth first, front before back. `last_leaf` keeps
## tracking the last clustered leaf after `limit` is reached, as there.
func box_leafs(mins: Vector3, maxs: Vector3, limit: int = MAX_ENTITY_LEAFS) -> Dictionary:
	var stored := PackedInt32Array()
	var last_leaf := 0
	var stack := PackedInt32Array([0])
	var steps := nodes.size() / 3 + leafs.size() / 3 + 1
	while not stack.is_empty() and steps > 0:
		steps -= 1
		var index := stack[stack.size() - 1]
		stack.resize(stack.size() - 1)
		if index < 0:
			var leaf := -(index + 1)
			if leafs[leaf * 3] != -1:
				last_leaf = leaf
			if stored.size() < limit:
				stored.append(leaf)
			continue
		var side := _box_on_plane_side(mins, maxs, nodes[index * 3])
		if side == 1:
			stack.append(nodes[index * 3 + 1])
		elif side == 2:
			stack.append(nodes[index * 3 + 2])
		else:
			# Back pushed first so the whole front subtree is stored before it.
			stack.append(nodes[index * 3 + 2])
			stack.append(nodes[index * 3 + 1])
	return {"leafs": stored, "last_leaf": last_leaf}


## q_math.c `BoxOnPlaneSide`: 1 front, 2 behind, 3 across. Its axial fast path calls a box
## touching the plane from behind "behind", unlike the general case.
func _box_on_plane_side(mins: Vector3, maxs: Vector3, plane_index: int) -> int:
	var base := plane_index * PLANE_FLOATS
	var normal := Vector3(planes[base], planes[base + 1], planes[base + 2])
	var dist := planes[base + 3]
	for axis in range(3):
		if normal[axis] == 1.0:
			if dist <= mins[axis]:
				return 1
			if dist >= maxs[axis]:
				return 2
			return 3
	var near := 0.0
	var far := 0.0
	for axis in range(3):
		if normal[axis] < 0.0:
			far += normal[axis] * mins[axis]
			near += normal[axis] * maxs[axis]
		else:
			far += normal[axis] * maxs[axis]
			near += normal[axis] * mins[axis]
	var sides := 0
	if far >= dist:
		sides = 1
	if near < dist:
		sides |= 2
	return sides


## sv_world.c `SV_LinkEntity`. `abs_mins`/`abs_maxs` already include its one-unit widening.
## Returns `{linked, clusters, last_cluster, area, area2}`; an unlinked entity is never sent.
func link_entity_box(abs_mins: Vector3, abs_maxs: Vector3) -> Dictionary:
	var touched := box_leafs(abs_mins, abs_maxs)
	var leaf_list: PackedInt32Array = touched["leafs"]
	var clusters := PackedInt32Array()
	var last_cluster := 0
	if leaf_list.is_empty():
		return {"linked": false, "clusters": clusters, "last_cluster": last_cluster, "area": -1, "area2": -1}
	var areas := AreaRules.link_areas(leaf_list, leaf_areas) if has_areas() else Vector2i(-1, -1)
	var index := 0
	while index < leaf_list.size():
		var cluster := leafs[leaf_list[index] * 3]
		if cluster != -1:
			clusters.append(cluster)
			if clusters.size() == MAX_ENTITY_CLUSTERS:
				break
		index += 1
	if index != leaf_list.size():
		last_cluster = leafs[int(touched["last_leaf"]) * 3]
	return {"linked": true, "clusters": clusters, "last_cluster": last_cluster, "area": areas.x, "area2": areas.y}


## The PVS half of sv_snapshot.c `SV_AddEntitiesVisibleFromPoint`, quirks kept:
## no clusters is never sent, a viewer outside every cluster reads row 0, and the overflow
## scan hides the entity only when the first visible cluster it finds is `last_cluster`.
func is_entity_visible(from_cluster: int, clusters: PackedInt32Array, last_cluster: int) -> bool:
	if not has_vis():
		return true
	if clusters.is_empty():
		return false
	var row := from_cluster if from_cluster >= 0 and from_cluster < cluster_count else 0
	var scan := 0
	for cluster in clusters:
		scan = cluster
		if _pvs_bit(row, cluster):
			return true
	if last_cluster == 0:
		return false
	while scan <= last_cluster:
		if _pvs_bit(row, scan):
			break
		scan += 1
	return scan != last_cluster


func _pvs_bit(row: int, cluster: int) -> bool:
	if cluster < 0 or cluster >= cluster_count:
		return false
	return vis_bits[row * bytes_per_cluster + (cluster >> 3)] & (1 << (cluster & 7)) != 0


## Worldspawn faces grouped by the set of leaves that reference them, which decides a face in
## `R_RecursiveWorldNode` (tr_world.c). `group_of_face` is indexed from the first world face.
func face_groups_by_leaf() -> Dictionary:
	var group_of_face := PackedInt32Array()
	group_of_face.resize(world_face_count)
	group_of_face.fill(-1)
	var sets: Array[PackedInt32Array] = []
	sets.resize(world_face_count)
	var last := world_first_face + world_face_count
	for leaf in range(leafs.size() / 3):
		var first := leafs[leaf * 3 + 1]
		for offset in range(leafs[leaf * 3 + 2]):
			var face := leaf_faces[first + offset]
			if face < world_first_face or face >= last:
				continue
			var slot := face - world_first_face
			var known: PackedInt32Array = sets[slot]
			if known.is_empty() or known[known.size() - 1] != leaf:
				known.append(leaf)
				sets[slot] = known
	var by_key: Dictionary = {}
	var leaves: Array[PackedInt32Array] = []
	for slot in range(world_face_count):
		var members: PackedInt32Array = sets[slot]
		var key := ",".join(Array(members))
		if not by_key.has(key):
			by_key[key] = leaves.size()
			leaves.append(members)
		group_of_face[slot] = int(by_key[key])
	return {"group_of_face": group_of_face, "leaves": leaves}


## Readers staged in the private lanes call this by name; its rows are leaves under the old key.
func face_groups_by_cluster() -> Dictionary:
	var grouped := face_groups_by_leaf()
	return {"group_of_face": grouped["group_of_face"], "clusters": grouped["leaves"]}


static func _box_columns(raw: PackedInt32Array, stride: int, first: int) -> PackedInt32Array:
	var boxes := PackedInt32Array()
	boxes.resize(raw.size() / stride * 6)
	for index in range(raw.size() / stride):
		for column in range(6):
			boxes[index * 6 + column] = raw[index * stride + first + column]
	return boxes


func _ints(file: FileAccess, lump: Vector2i) -> PackedInt32Array:
	if lump.y < 4:
		return PackedInt32Array()
	file.seek(lump.x)
	return file.get_buffer(lump.y - lump.y % 4).to_int32_array()


func _floats(file: FileAccess, lump: Vector2i) -> PackedFloat32Array:
	if lump.y < 4:
		return PackedFloat32Array()
	file.seek(lump.x)
	return file.get_buffer(lump.y - lump.y % 4).to_float32_array()


static func _signed(value: int) -> int:
	return value - 0x100000000 if value >= 0x80000000 else value
