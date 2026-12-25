extends RefCounted
## Where decals may land, kept between impacts so a mark costs only the triangles under
## it: the mesh instances under the roots (one walk, then `node_added`), a per-mesh sparse
## grid of triangles in the mesh's own space (so a moving door keeps a valid grid), and a
## world grid of the map's static meshes by bounds. Presentation only.
##
## Actors, cameras, rigid bodies and skinned meshes are skipped: `surface_get_arrays`
## returns their rest pose, not where they are.

## Cells along the longest axis of a mesh's bounds.
const GRID_CELLS := 96
## Metres; a mark box is ~0.3 m across.
const MIN_CELL := 0.25
## Below this a mesh is cheaper to clip whole than to index.
const GRID_MIN_TRIANGLES := 64
## A triangle spanning more cells moves up a level, and past the last onto a list every
## query checks.
const MAX_TRIANGLE_CELLS := 64
## Multiples of the finest cell.
const LEVELS: Array[int] = [1, 8]
## A grid entry is `(surface slot << SLOT_SHIFT) | offset into that surface's indices`.
const SLOT_SHIFT := 32
const OFFSET_MASK := (1 << SLOT_SHIFT) - 1

## A mesh found by the first walk is static when it hangs from a node of this name (the
## map's BSP scene, named by `map_arena.gd`) with no script on it or between. Brush
## entities carry a script and move, so they stay dynamic. A static mesh that leaves the
## tree or whose anchor moves turns dynamic again.
const STATIC_ANCHOR := &"MapGeometry"
## Metres, finest level.
const STATIC_CELL := 2.0
const STATIC_LEVELS: Array[int] = [1, 8]
## Bounds spanning more cells move up a level, and past the last onto a list every
## gather tests.
const STATIC_MAX_CELLS := 64

var _roots: Array[Node] = []
var _root_ids: Dictionary = {}
var _excluded: Dictionary = {}
## instance id -> MeshInstance3D, in admission order. Freed entries are dropped at the next
## gather.
var _visuals: Dictionary = {}
## instance id -> admission order (1, 2, 3 ...), held as long as `_visuals` holds it.
var _serials: Dictionary = {}
var _admitted := 0
## mesh instance id -> `_mesh_entry`'s record. The mesh is held so its id cannot be
## reused by a different mesh while the entry exists.
var _meshes: Dictionary = {}
## Every held visual is in exactly one of `_dynamic` and `_static`.
var _dynamic: Dictionary = {}
## instance id -> {"anchor": the anchor's instance id, "bounds": world AABB when admitted}.
var _static: Dictionary = {}
## Per `STATIC_LEVELS` entry, cell (Vector3i) -> Array of static instance ids.
var _cells: Array[Dictionary] = []
## Static visuals too large for any level.
var _large: Dictionary = {}
## anchor instance id -> {"node": Node3D, "transform": its global transform when admitted}.
var _anchors: Dictionary = {}
var _scanned := false
var _tree: SceneTree = null


func _init(roots: Array, exclude: Array = []) -> void:
	for root: Variant in roots:
		if root is Node and is_instance_valid(root):
			_roots.append(root)
			_root_ids[(root as Node).get_instance_id()] = true
	for node: Variant in exclude:
		exclude_node(node)


## The index is unusable afterwards.
func close() -> void:
	if _tree != null and is_instance_valid(_tree):
		if _tree.node_added.is_connected(_on_node_added):
			_tree.node_added.disconnect(_on_node_added)
		if _tree.node_removed.is_connected(_on_node_removed):
			_tree.node_removed.disconnect(_on_node_removed)
	_tree = null
	_visuals.clear()
	_serials.clear()
	_meshes.clear()
	_dynamic.clear()
	_static.clear()
	_cells.clear()
	_large.clear()
	_anchors.clear()
	_scanned = false


func exclude_node(node: Variant) -> void:
	if not node is Node or not is_instance_valid(node):
		return
	_excluded[(node as Node).get_instance_id()] = true
	for id: int in _visuals.keys():
		var visual: Variant = _visuals[id]
		if is_instance_valid(visual) and _is_under(visual as Node, node as Node):
			_forget(id)


## The one-off work, now rather than at the first impact. Safe to call more than once.
func warm() -> void:
	_scan()
	for visual: Variant in _visuals.values():
		if is_instance_valid(visual) and (visual as MeshInstance3D).mesh != null:
			_mesh_entry(visual as MeshInstance3D)


## Surface records for `ProjectedDecal.project`, with `triangles` the offsets near the decal,
## in admission order. `admitted_through`, a value `admitted_count()` returned, leaves out
## visuals admitted later, so a queued mark cannot land on what appeared since (the guns a
## kill drops); -1 considers every visual.
func gather(center: Vector3, radius: float, depth: float, admitted_through: int = -1) -> Array:
	var found: Array = []
	if radius <= 0.0 or depth <= 0.0 or not center.is_finite():
		return found
	_scan()
	# The projection box is oriented; this cube encloses it whatever the normal.
	var reach := sqrt(2.0 * radius * radius + depth * depth)
	var box := AABB(center - Vector3.ONE * reach, Vector3.ONE * reach * 2.0)
	_check_anchors()
	var tested: Array = _dynamic.keys()
	_static_near(box, tested)
	var hits: Array[int] = []
	for id: int in tested:
		var held: Variant = _visuals[id]
		if not is_instance_valid(held):
			_forget(id)
			continue
		if admitted_through >= 0 and int(_serials.get(id, 0)) > admitted_through:
			continue
		var visual := held as MeshInstance3D
		if visual.mesh == null or not visual.is_visible_in_tree():
			continue
		if box.intersects(visual.global_transform * visual.get_aabb()):
			hits.append(id)
	if hits.size() > 1:
		hits.sort_custom(_admitted_before)
	for id: int in hits:
		var visual := _visuals[id] as MeshInstance3D
		var local_box: AABB = visual.global_transform.affine_inverse() * box
		var entry := _mesh_entry(visual)
		var picked := _candidates(entry, local_box)
		for slot: int in picked:
			var surface: Dictionary = entry.surfaces[slot]
			found.append({"visual": visual, "name": "%s#%d" % [id, surface.index],
				"vertices": surface.vertices, "indices": surface.indices,
				"triangles": picked[slot]})
	return found


func visual_count() -> int:
	return _visuals.size()


## Never goes down; walks first, so it counts everything already under the roots.
func admitted_count() -> int:
	_scan()
	return _admitted


func _scan() -> void:
	if _scanned:
		return
	_scanned = true
	var pending: Array[Node] = []
	for root: Node in _roots:
		if not is_instance_valid(root):
			continue
		if _tree == null and root.is_inside_tree():
			_tree = root.get_tree()
		pending.append(root)
	while not pending.is_empty():
		var node: Node = pending.pop_back()
		if _excluded.has(node.get_instance_id()) or (_skips(node) and not _root_ids.has(node.get_instance_id())):
			continue
		_consider(node, true)
		pending.append_array(node.get_children())
	if _tree != null:
		if not _tree.node_added.is_connected(_on_node_added):
			_tree.node_added.connect(_on_node_added)
		if not _tree.node_removed.is_connected(_on_node_removed):
			_tree.node_removed.connect(_on_node_removed)


func _on_node_added(node: Node) -> void:
	if node is MeshInstance3D and _admits(node):
		_consider(node, false)


## A static visual leaving the tree is freed or about to be moved, so it turns dynamic.
func _on_node_removed(node: Node) -> void:
	var id := node.get_instance_id()
	if _static.has(id):
		_unhold(id)
		_dynamic[id] = true


## Only the first walk (`walking`) can find a visual static.
func _consider(node: Node, walking: bool) -> void:
	var visual := node as MeshInstance3D
	if visual == null or visual.skin != null:
		return
	var id := visual.get_instance_id()
	if not _serials.has(id):
		_admitted += 1
		_serials[id] = _admitted
		var anchor := _static_anchor(visual) if walking else null
		if anchor == null:
			_dynamic[id] = true
		else:
			_hold(id, anchor, visual.global_transform * visual.get_aabb())
	_visuals[id] = visual


## Null when not static. A mesh with no mesh resource yet is waiting for one: not static.
func _static_anchor(visual: MeshInstance3D) -> Node3D:
	if _tree == null or not visual.is_inside_tree() or visual.mesh == null:
		return null
	var node: Node = visual
	while node != null:
		if node.get_script() != null:
			return null
		if node.name == STATIC_ANCHOR:
			return node as Node3D
		if _root_ids.has(node.get_instance_id()):
			return null
		node = node.get_parent()
	return null


func _hold(id: int, anchor: Node3D, bounds: AABB) -> void:
	if not bounds.position.is_finite() or not bounds.size.is_finite():
		_dynamic[id] = true
		return
	var anchor_id := anchor.get_instance_id()
	if not _anchors.has(anchor_id):
		_anchors[anchor_id] = {"node": anchor, "transform": anchor.global_transform}
	_static[id] = {"anchor": anchor_id, "bounds": bounds}
	if _cells.is_empty():
		for level: int in STATIC_LEVELS.size():
			_cells.append({})
	var place := _place(bounds)
	if place.is_empty():
		_large[id] = true
		return
	var cells: Dictionary = _cells[int(place[0])]
	var low: Vector3i = place[1]
	var high: Vector3i = place[2]
	for x: int in range(low.x, high.x + 1):
		for y: int in range(low.y, high.y + 1):
			for z: int in range(low.z, high.z + 1):
				var key := Vector3i(x, y, z)
				var list: Variant = cells.get(key)
				if list == null:
					cells[key] = [id]
				else:
					(list as Array).append(id)


## The caller decides where it goes next.
func _unhold(id: int) -> void:
	var held: Variant = _static.get(id)
	if held == null:
		return
	_static.erase(id)
	if _large.erase(id):
		return
	var place := _place((held as Dictionary).bounds)
	var cells: Dictionary = _cells[int(place[0])]
	var low: Vector3i = place[1]
	var high: Vector3i = place[2]
	for x: int in range(low.x, high.x + 1):
		for y: int in range(low.y, high.y + 1):
			for z: int in range(low.z, high.z + 1):
				var key := Vector3i(x, y, z)
				var list: Array = cells[key]
				list.erase(id)
				if list.is_empty():
					cells.erase(key)


## `[level, low cell, high cell]` for world `bounds`: the finest level where they span at
## most `STATIC_MAX_CELLS` cells, or empty when none does.
static func _place(bounds: AABB) -> Array:
	for level: int in STATIC_LEVELS.size():
		var size := STATIC_CELL * float(STATIC_LEVELS[level])
		var low := (bounds.position / size).floor()
		var high := (bounds.end / size).floor()
		var span := high - low + Vector3.ONE
		if span.x * span.y * span.z <= STATIC_MAX_CELLS:
			return [level, Vector3i(low), Vector3i(high)]
	return []


## Once each.
func _static_near(box: AABB, into: Array) -> void:
	into.append_array(_large.keys())
	var seen := {}
	for level: int in _cells.size():
		var cells: Dictionary = _cells[level]
		var size := STATIC_CELL * float(STATIC_LEVELS[level])
		var low := (box.position / size).floor()
		var high := (box.end / size).floor()
		var span := high - low + Vector3.ONE
		# A box over more cells than the level holds reads the level's lists instead.
		if not span.is_finite() or span.x * span.y * span.z > cells.size():
			for list: Array in cells.values():
				_append_unseen(list, seen, into)
			continue
		# Converted as `_place` converts, so a box and a mesh at one place share cells.
		var first := Vector3i(low)
		var last := Vector3i(high)
		for x: int in range(first.x, last.x + 1):
			for y: int in range(first.y, last.y + 1):
				for z: int in range(first.z, last.z + 1):
					var list: Variant = cells.get(Vector3i(x, y, z))
					if list != null:
						_append_unseen(list as Array, seen, into)


static func _append_unseen(ids: Array, seen: Dictionary, into: Array) -> void:
	for id: int in ids:
		if not seen.has(id):
			seen[id] = true
			into.append(id)


## An anchor that left the tree or moved no longer places its static visuals where the
## grid has them, so they turn dynamic.
func _check_anchors() -> void:
	for anchor_id: int in _anchors.keys():
		var anchor: Dictionary = _anchors[anchor_id]
		var node: Variant = anchor.node
		if is_instance_valid(node) and (node as Node3D).is_inside_tree() \
				and (node as Node3D).global_transform == anchor.transform:
			continue
		_anchors.erase(anchor_id)
		for id: int in _static.keys():
			if int(_static[id].anchor) == anchor_id:
				_unhold(id)
				_dynamic[id] = true


func _forget(id: int) -> void:
	_visuals.erase(id)
	_serials.erase(id)
	_dynamic.erase(id)
	_unhold(id)


func _admitted_before(a: int, b: int) -> bool:
	return int(_serials[a]) < int(_serials[b])


## Under a root, with nothing excluded or skipped on the way.
func _admits(node: Node) -> bool:
	var current := node
	while current != null:
		var id := current.get_instance_id()
		if _excluded.has(id):
			return false
		if _root_ids.has(id):
			return true
		if _skips(current):
			return false
		current = current.get_parent()
	return false


static func _skips(node: Node) -> bool:
	return node is CharacterBody3D or node is RigidBody3D or node is Camera3D


static func _is_under(node: Node, ancestor: Node) -> bool:
	return node == ancestor or ancestor.is_ancestor_of(node)


## One grid over all of a mesh's surfaces: a BSP world's per-material surfaces are each
## too small to index alone. Kept by mesh identity, so a mesh rebuilt in place is unseen.
func _mesh_entry(visual: MeshInstance3D) -> Dictionary:
	var mesh := visual.mesh
	var key := mesh.get_instance_id()
	var cached: Variant = _meshes.get(key)
	if cached is Dictionary and (cached as Dictionary).mesh == mesh \
			and int((cached as Dictionary).count) == mesh.get_surface_count():
		return cached
	var surfaces: Array = []
	for index: int in range(mesh.get_surface_count()):
		# Primitive meshes (boxes, cylinders) are always triangles.
		if mesh is ArrayMesh and (mesh as ArrayMesh).surface_get_primitive_type(index) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		var arrays: Array = mesh.surface_get_arrays(index)
		if arrays.is_empty():
			continue
		var vertices: Variant = arrays[Mesh.ARRAY_VERTEX]
		var indices: Variant = arrays[Mesh.ARRAY_INDEX]
		if not vertices is PackedVector3Array or not indices is PackedInt32Array:
			continue
		if (indices as PackedInt32Array).is_empty():
			continue
		surfaces.append({"index": index, "vertices": vertices, "indices": indices})
	var entry := _grid(surfaces)
	entry.mesh = mesh
	entry.count = mesh.get_surface_count()
	_meshes[key] = entry
	return entry


static func _grid(surfaces: Array) -> Dictionary:
	var entry := {"surfaces": surfaces, "levels": [], "large": PackedInt64Array(),
		"gridded": false, "origin": Vector3.ZERO, "scale": 1.0}
	var triangle_count := 0
	var bounds := AABB()
	var bounded := false
	for surface: Dictionary in surfaces:
		var indices: PackedInt32Array = surface.indices
		triangle_count += floori(indices.size() / 3.0)
		for vertex: Vector3 in (surface.vertices as PackedVector3Array):
			if bounded:
				bounds = bounds.expand(vertex)
			else:
				bounds = AABB(vertex, Vector3.ZERO)
				bounded = true
	if triangle_count < GRID_MIN_TRIANGLES:
		return entry
	var scale := 1.0 / maxf(bounds.get_longest_axis_size() / float(GRID_CELLS), MIN_CELL)
	var origin := bounds.position
	var building: Array[Dictionary] = []
	for level: int in LEVELS.size():
		building.append({})
	var large := PackedInt64Array()
	for slot: int in surfaces.size():
		var vertices: PackedVector3Array = surfaces[slot].vertices
		var indices: PackedInt32Array = surfaces[slot].indices
		for offset: int in range(0, indices.size() - 2, 3):
			var packed := (slot << SLOT_SHIFT) | offset
			var a := vertices[indices[offset]]
			var b := vertices[indices[offset + 1]]
			var c := vertices[indices[offset + 2]]
			var lowest := (a.min(b).min(c) - origin) * scale
			var highest := (a.max(b).max(c) - origin) * scale
			var placed := false
			for level: int in LEVELS.size():
				var low := Vector3i((lowest / float(LEVELS[level])).floor())
				var high := Vector3i((highest / float(LEVELS[level])).floor())
				var span := high - low + Vector3i.ONE
				if span.x * span.y * span.z > MAX_TRIANGLE_CELLS:
					continue
				var cells: Dictionary = building[level]
				for x: int in range(low.x, high.x + 1):
					for y: int in range(low.y, high.y + 1):
						for z: int in range(low.z, high.z + 1):
							var key := Vector3i(x, y, z)
							var list: Variant = cells.get(key)
							if list == null:
								cells[key] = [packed]
							else:
								(list as Array).append(packed)
				placed = true
				break
			if not placed:
				large.append(packed)
	var levels: Array[Dictionary] = []
	for cells: Dictionary in building:
		var packed_cells := {}
		for key: Vector3i in cells:
			packed_cells[key] = PackedInt64Array(cells[key])
		levels.append(packed_cells)
	entry.levels = levels
	entry.large = large
	entry.origin = origin
	entry.scale = scale
	entry.gridded = true
	return entry


## Surface slot -> `PackedInt32Array` of triangle offsets, deduplicated; the clip still
## decides exactly.
static func _candidates(entry: Dictionary, local_box: AABB) -> Dictionary:
	var picked := {}
	var surfaces: Array = entry.surfaces
	var origin: Vector3 = entry.origin
	var scale: float = entry.scale
	var low := Vector3i(((local_box.position - origin) * scale).floor())
	var high := Vector3i(((local_box.end - origin) * scale).floor())
	var span := high - low + Vector3i.ONE
	# A box covering many cells (a tiny mesh, scaled down) is cheaper to clip whole.
	if not bool(entry.gridded) or span.x * span.y * span.z > MAX_TRIANGLE_CELLS:
		for slot: int in surfaces.size():
			var every := PackedInt32Array()
			every.resize(floori((surfaces[slot].indices as PackedInt32Array).size() / 3.0))
			for step: int in every.size():
				every[step] = step * 3
			picked[slot] = every
		return picked
	var seen := {}
	for packed: int in (entry.large as PackedInt64Array):
		_pick(picked, seen, packed)
	var levels: Array = entry.levels
	for level: int in levels.size():
		var cells: Dictionary = levels[level]
		var level_low := Vector3i((Vector3(low) / float(LEVELS[level])).floor())
		var level_high := Vector3i((Vector3(high) / float(LEVELS[level])).floor())
		for x: int in range(level_low.x, level_high.x + 1):
			for y: int in range(level_low.y, level_high.y + 1):
				for z: int in range(level_low.z, level_high.z + 1):
					var list: Variant = cells.get(Vector3i(x, y, z))
					if list == null:
						continue
					for packed: int in (list as PackedInt64Array):
						_pick(picked, seen, packed)
	for slot: int in picked:
		picked[slot] = PackedInt32Array(picked[slot])
	return picked


static func _pick(picked: Dictionary, seen: Dictionary, packed: int) -> void:
	if seen.has(packed):
		return
	seen[packed] = true
	var slot := packed >> SLOT_SHIFT
	var offsets: Variant = picked.get(slot)
	if offsets == null:
		picked[slot] = [packed & OFFSET_MASK]
	else:
		(offsets as Array).append(packed & OFFSET_MASK)
