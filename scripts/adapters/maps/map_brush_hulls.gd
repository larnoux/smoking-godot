extends RefCounted
## Replaces every brush's convex hull with a two-sided trimesh of its own faces: Godot's
## `body_test_motion` stops reporting some `ConvexPolygonShape3D` hulls that every other
## query still sees, and the player falls through the floor. A trimesh has no inside, so
## depenetration is given up. Faces are recovered from the engine's own hull edges by
## rotational order, never by fitting planes.

## Set on a root already processed, so the tree is not walked twice.
const SURFACED_META := &"brush_hulls_surfaced"
## Two corners of the engine's hull closer than this are the same corner: far below
## anything a brush is built to, far above the float noise in one.
const CORNER_EPSILON := 0.000001


## In place. Returns counts for the loader's report.
static func surface_scene(root: Node) -> Dictionary:
	var report := {
		"hulls": 0,
		"converted": 0,
		"kept": 0,
		"triangles": 0,
		"largest_before": 0,
		"already_surfaced": false,
	}
	if root == null:
		return report
	if root.has_meta(SURFACED_META):
		report["already_surfaced"] = true
		return report
	root.set_meta(SURFACED_META, true)
	var pending: Array[Node] = [root]
	while not pending.is_empty():
		var node: Node = pending.pop_back()
		for child in node.get_children():
			pending.append(child)
		var collision := node as CollisionShape3D
		if collision == null:
			continue
		var hull := collision.shape as ConvexPolygonShape3D
		if hull == null:
			continue
		# Liquid areas are asked about containment, which a trimesh cannot answer; the
		# defect is in the body solver, which never asks an area anything.
		if not _is_body_shape(collision):
			continue
		report["hulls"] = int(report["hulls"]) + 1
		report["largest_before"] = maxi(int(report["largest_before"]), hull.points.size())
		var faces := hull_surface(hull.points)
		if faces.size() < 3:
			report["kept"] = int(report["kept"]) + 1
			continue
		var surface := ConcavePolygonShape3D.new()
		surface.backface_collision = true
		surface.set_faces(faces)
		collision.shape = surface
		report["converted"] = int(report["converted"]) + 1
		report["triangles"] = int(report["triangles"]) + faces.size() / 3
	return report


static func _is_body_shape(collision: CollisionShape3D) -> bool:
	var owner_node: Node = collision.get_parent()
	while owner_node != null:
		if owner_node is PhysicsBody3D:
			return true
		if owner_node is Area3D:
			return false
		owner_node = owner_node.get_parent()
	return false


## A closed triangle soup; empty when the engine gives no hull for these points.
static func hull_surface(points: PackedVector3Array) -> PackedVector3Array:
	var soup := PackedVector3Array()
	if points.size() < 4:
		return soup
	var corners := PackedVector3Array()
	var links: Array[PackedInt32Array] = []
	if not _graph(points, corners, links):
		return soup
	var middle := Vector3.ZERO
	for corner: Vector3 in corners:
		middle += corner
	middle /= float(corners.size())
	var order := _rotational_order(corners, links, middle)
	# One entry per directed edge: the corner the face entered by that edge goes to
	# next. Walking those cycles uses each directed edge once, so every undirected
	# edge ends up in exactly two faces and the surface closes.
	var walked := {}
	for from in range(corners.size()):
		for to: int in links[from]:
			var key := from * corners.size() + to
			if walked.has(key):
				continue
			var cycle := PackedInt32Array()
			var here := from
			var next := to
			while true:
				var step := here * corners.size() + next
				if walked.has(step):
					break
				walked[step] = true
				cycle.append(next)
				var after := _after(order[next], here)
				if after < 0:
					cycle.clear()
					break
				here = next
				next = after
			if cycle.size() < 3:
				continue
			# The cycle is a convex polygon in its own plane, so a fan off its first
			# corner covers it and adds no corner the brush did not have.
			for index in range(1, cycle.size() - 1):
				soup.append(corners[cycle[0]])
				soup.append(corners[cycle[index]])
				soup.append(corners[cycle[index + 1]])
	return soup


## False when the engine will not build a hull.
static func _graph(points: PackedVector3Array, corners: PackedVector3Array, links: Array[PackedInt32Array]) -> bool:
	var edges := hull_edges(points)
	if edges.size() < 6:
		return false
	var finder := _PointFinder.new(points)
	var index_of := {}
	var settled := {}
	var neighbours: Array[Dictionary] = []
	for slot in range(0, edges.size() - 1, 2):
		var pair := PackedInt32Array()
		for end in range(2):
			var position := edges[slot + end]
			var rough := position.snapped(Vector3.ONE * CORNER_EPSILON)
			if not settled.has(rough):
				settled[rough] = finder.nearest(position)
			var corner: Vector3 = settled[rough]
			if not index_of.has(corner):
				index_of[corner] = corners.size()
				corners.append(corner)
				neighbours.append({})
			pair.append(int(index_of[corner]))
		# A plane triple in 32-bit floats gives one corner several times over; back on
		# the brush's points they are one corner and the edge between them is nothing.
		if pair[0] == pair[1]:
			continue
		neighbours[pair[0]][pair[1]] = true
		neighbours[pair[1]][pair[0]] = true
	if corners.size() < 4:
		return false
	for corner in range(corners.size()):
		var joined := PackedInt32Array()
		for other: int in neighbours[corner].keys():
			joined.append(other)
		# A corner of a solid meets at least three edges; fewer is a sliver this cannot
		# walk around, which keeps the shape the reader built.
		if joined.size() < 3:
			return false
		links.append(joined)
	return true


## Puts a corner of the engine's hull back on the brush's own point. `get_debug_mesh`
## compresses vertices, so its corners are off by a fraction of the hull's size, the
## width of a seam between brushes: fine for the graph, not for the surface.
class _PointFinder extends RefCounted:
	var _cell := 1.0
	var _buckets := {}


	func _init(points: PackedVector3Array) -> void:
		var box := AABB(points[0], Vector3.ZERO)
		for point: Vector3 in points:
			box = box.expand(point)
		# Comfortably wider than the compression error, which is a fraction of the
		# hull's own extent, and narrower than any two corners of a brush.
		_cell = maxf(0.002, maxf(box.size.x, maxf(box.size.y, box.size.z)) * 0.002)
		for point: Vector3 in points:
			var key := Vector3i((point / _cell).floor())
			if not _buckets.has(key):
				_buckets[key] = []
			(_buckets[key] as Array).append(point)


	## The brush point nearest `position`, or `position` itself when there is none
	## within a cell of it: a surface a few millimetres out is still better than none.
	func nearest(position: Vector3) -> Vector3:
		var home := Vector3i((position / _cell).floor())
		var closest := position
		var best := INF
		for offset in range(27):
			var key := home + Vector3i(offset % 3 - 1, (offset / 3) % 3 - 1, offset / 9 - 1)
			if not _buckets.has(key):
				continue
			for point: Vector3 in _buckets[key] as Array:
				var distance := position.distance_squared_to(point)
				if distance < best:
					best = distance
					closest = point
		return closest


## Each corner's edges in rotational order around the direction from the hull's
## middle: for a convex hull, the order the faces meet at the corner.
static func _rotational_order(corners: PackedVector3Array, links: Array[PackedInt32Array], middle: Vector3) -> Array[PackedInt32Array]:
	var ordered: Array[PackedInt32Array] = []
	for corner in range(corners.size()):
		var axis := (corners[corner] - middle)
		if axis.length() < CORNER_EPSILON:
			axis = Vector3.UP
		axis = axis.normalized()
		var basis_u := axis.cross(Vector3.UP)
		if basis_u.length() < 0.001:
			basis_u = axis.cross(Vector3.RIGHT)
		basis_u = basis_u.normalized()
		var basis_v := axis.cross(basis_u).normalized()
		var angles: Array = []
		for other: int in links[corner]:
			var offset := corners[other] - corners[corner]
			angles.append([atan2(offset.dot(basis_v), offset.dot(basis_u)), other])
		angles.sort_custom(func(first: Array, second: Array) -> bool: return first[0] < second[0])
		var joined := PackedInt32Array()
		for entry: Array in angles:
			joined.append(int(entry[1]))
		ordered.append(joined)
	return ordered


static func _after(joined: PackedInt32Array, previous: int) -> int:
	for slot in range(joined.size()):
		if joined[slot] == previous:
			return joined[(slot + 1) % joined.size()]
	return -1


## Endpoint pairs read back from the shape Godot built; empty when there is no hull.
static func hull_edges(points: PackedVector3Array) -> PackedVector3Array:
	if points.size() < 4:
		return PackedVector3Array()
	var shape := ConvexPolygonShape3D.new()
	shape.points = points
	var mesh := shape.get_debug_mesh()
	if mesh == null or mesh.get_surface_count() == 0:
		return PackedVector3Array()
	var arrays: Array = mesh.surface_get_arrays(0)
	if arrays.size() <= Mesh.ARRAY_VERTEX:
		return PackedVector3Array()
	var vertices: Variant = arrays[Mesh.ARRAY_VERTEX]
	if not vertices is PackedVector3Array:
		return PackedVector3Array()
	return vertices as PackedVector3Array
