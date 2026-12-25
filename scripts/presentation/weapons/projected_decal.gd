extends RefCounted
## Build a decal mesh that conforms to the geometry it is placed on.
##
## `gl_compatibility` has no `Decal` node, so a decal is built as a Quake-lineage engine
## builds one: the triangles under a box around the hit, clipped to the box, with planar
## UVs. Presentation only. `projected_decal_index.gd` finds what a decal can land on.
##
## A target is a `MeshInstance3D`, every triangle clipped, or a `{visual, name, vertices,
## indices}` record, which may also carry `triangles`: the offsets into `indices` worth
## clipping, so a map-sized mesh is not clipped whole.

## Triangles whose facing is at or behind this relative to the decal normal are dropped,
## so a decal placed on an arm does not also appear on the far side of it.
const FACING_EPSILON := 0.0

## Vertices this close to a plane are on it, which keeps slivers out of the mesh.
const ON_PLANE := 0.00001

## Lift along each source triangle's facing, against depth fighting.
const DEFAULT_OFFSET := 0.0015


## `normal` points out of the surface. `radius` is the half-width of the square box and
## `depth` its half-extent along the normal, which stops a decal wrapping round a thin wall.
static func project(targets: Array, center: Vector3, normal: Vector3, radius: float,
		depth: float, up_hint: Vector3 = Vector3.UP, offset: float = DEFAULT_OFFSET,
		tint: Color = Color.WHITE) -> Dictionary:
	var empty := {"mesh": null, "triangles": 0, "surfaces": []}
	if not center.is_finite() or not normal.is_finite() or normal.is_zero_approx():
		return empty
	if radius <= 0.0 or depth <= 0.0:
		return empty
	var forward := normal.normalized()
	var right := up_hint.cross(forward)
	if right.is_zero_approx():
		# The hint was parallel to the normal; any perpendicular axis will do.
		right = Vector3.RIGHT.cross(forward)
		if right.is_zero_approx():
			right = Vector3.FORWARD.cross(forward)
	right = right.normalized()
	var up := forward.cross(right).normalized()

	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var touched: Array[String] = []
	var tri_surfaces := PackedStringArray()
	var tri_offsets := PackedInt32Array()
	var bary := PackedVector3Array()
	var triangles := 0

	for target: Variant in targets:
		for surface: Dictionary in _surfaces_of(target):
			var visual: MeshInstance3D = surface.visual
			var to_world: Transform3D = visual.global_transform
			var local_vertices: PackedVector3Array = surface.vertices
			var indices: PackedInt32Array = surface.indices
			var surface_name: String = surface.name
			var used := false
			var listed: bool = surface.has("triangles")
			var candidates: PackedInt32Array = surface.get("triangles", PackedInt32Array())
			var count: int = candidates.size() if listed else floori(indices.size() / 3.0)
			for step: int in count:
				var triangle_offset: int = candidates[step] if listed else step * 3
				var a: Vector3 = to_world * local_vertices[indices[triangle_offset]]
				var b: Vector3 = to_world * local_vertices[indices[triangle_offset + 1]]
				var c: Vector3 = to_world * local_vertices[indices[triangle_offset + 2]]
				# Godot's front face winds clockwise, so outward is (c - a) x (b - a). Taken
				# from the winding: some imported geometry stores its normals inverted.
				var face := (c - a).cross(b - a)
				if face.is_zero_approx():
					continue
				face = face.normalized()
				if face.dot(forward) <= FACING_EPSILON:
					continue
				var polygon: Array[Vector3] = [a, b, c]
				polygon = _clip(polygon, center, right, radius)
				polygon = _clip(polygon, center, -right, radius)
				polygon = _clip(polygon, center, up, radius)
				polygon = _clip(polygon, center, -up, radius)
				polygon = _clip(polygon, center, forward, depth)
				polygon = _clip(polygon, center, -forward, depth)
				if polygon.size() < 3:
					continue
				used = true
				var lifted := face * offset
				for fan: int in range(1, polygon.size() - 1):
					for point: Vector3 in [polygon[0], polygon[fan], polygon[fan + 1]]:
						var local := point - center
						vertices.append(point + lifted)
						normals.append(face)
						uvs.append(Vector2(0.5 + local.dot(right) / (2.0 * radius),
							0.5 - local.dot(up) / (2.0 * radius)))
						bary.append(_barycentric(point, a, b, c))
					tri_surfaces.append(surface_name)
					tri_offsets.append(triangle_offset)
					triangles += 1
			if used and surface_name not in touched:
				touched.append(surface_name)

	if triangles == 0:
		return empty
	var mesh := _mesh_from(vertices, normals, uvs, _filled(tint, vertices.size()))
	return {"mesh": mesh, "triangles": triangles, "surfaces": touched, "uvs": uvs,
		"tri_surfaces": tri_surfaces, "tri_offsets": tri_offsets, "bary": bary,
		"offset": offset, "tint": tint}


## Rebuilds a decal's positions and normals on what it was placed on, keeping its UVs and
## source triangles, so a mark on an animated surface does not slide. Null when that is
## gone or has changed shape.
static func reskin(targets: Array, built: Dictionary) -> ArrayMesh:
	var tri_surfaces: PackedStringArray = built.get("tri_surfaces", PackedStringArray())
	var tri_offsets: PackedInt32Array = built.get("tri_offsets", PackedInt32Array())
	var bary: PackedVector3Array = built.get("bary", PackedVector3Array())
	var uvs: PackedVector2Array = built.get("uvs", PackedVector2Array())
	if tri_surfaces.is_empty() or tri_offsets.size() != tri_surfaces.size():
		return null
	if bary.size() != tri_surfaces.size() * 3 or uvs.size() != bary.size():
		return null
	var by_name := {}
	for target: Variant in targets:
		for surface: Dictionary in _surfaces_of(target):
			if not by_name.has(surface.name):
				by_name[surface.name] = surface
	var offset := float(built.get("offset", DEFAULT_OFFSET))
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	for index: int in range(tri_surfaces.size()):
		var surface: Variant = by_name.get(tri_surfaces[index])
		if surface == null:
			return null
		var visual: MeshInstance3D = surface.visual
		var local_vertices: PackedVector3Array = surface.vertices
		var indices: PackedInt32Array = surface.indices
		var triangle_offset := tri_offsets[index]
		if triangle_offset + 2 >= indices.size():
			return null
		var to_world: Transform3D = visual.global_transform
		var a: Vector3 = to_world * local_vertices[indices[triangle_offset]]
		var b: Vector3 = to_world * local_vertices[indices[triangle_offset + 1]]
		var c: Vector3 = to_world * local_vertices[indices[triangle_offset + 2]]
		var face := (c - a).cross(b - a)
		face = face.normalized() if not face.is_zero_approx() else Vector3.UP
		var lifted := face * offset
		for corner: int in range(3):
			var weights: Vector3 = bary[index * 3 + corner]
			vertices.append(a * weights.x + b * weights.y + c * weights.z + lifted)
			normals.append(face)
	# The tint is handed back too, or a reskinned mark turns white.
	return _mesh_from(vertices, normals, uvs,
		_filled(built.get("tint", Color.WHITE) as Color, vertices.size()))


## One `{visual, name, vertices, indices}` record per mesh surface; a record is passed through.
static func _surfaces_of(target: Variant) -> Array:
	var result: Array = []
	if target is Dictionary:
		if not target.has("visual") or not is_instance_valid(target.visual):
			return result
		var held: MeshInstance3D = target.visual
		if not held.is_visible_in_tree():
			return result
		var record := {"visual": held, "name": str(target.get("name", "")),
			"vertices": target.vertices, "indices": target.indices}
		if target.has("triangles"):
			record["triangles"] = target.triangles
		result.append(record)
		return result
	var visual := target as MeshInstance3D
	if visual == null or not is_instance_valid(visual) or visual.mesh == null:
		return result
	if not visual.is_visible_in_tree():
		return result
	for index: int in range(visual.mesh.get_surface_count()):
		var arrays: Array = visual.mesh.surface_get_arrays(index)
		if arrays.is_empty():
			continue
		var vertices: Variant = arrays[Mesh.ARRAY_VERTEX]
		var indices: Variant = arrays[Mesh.ARRAY_INDEX]
		if not vertices is PackedVector3Array or not indices is PackedInt32Array:
			continue
		if (indices as PackedInt32Array).is_empty():
			continue
		result.append({"visual": visual, "name": "%s#%d" % [visual.get_instance_id(), index],
			"vertices": vertices, "indices": indices})
	return result


static func _mesh_from(vertices: PackedVector3Array, normals: PackedVector3Array,
		uvs: PackedVector2Array, colors: PackedColorArray = PackedColorArray()) -> ArrayMesh:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	# `rgbGen vertex` in the original's mark shaders: the light at the impact is the vertex
	# colour, not the material's, which every mark with the same texture shares.
	if colors.size() == vertices.size() and not colors.is_empty():
		arrays[Mesh.ARRAY_COLOR] = colors
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


## `CG_ImpactMark` takes one colour for the whole mark. Empty for white.
static func _filled(tint: Color, count: int) -> PackedColorArray:
	var colors := PackedColorArray()
	if tint == Color.WHITE or count <= 0:
		return colors
	colors.resize(count)
	colors.fill(tint)
	return colors


## Sutherland-Hodgman clip of one convex polygon against `(point - center) dot axis <= limit`.
static func _clip(polygon: Array[Vector3], center: Vector3, axis: Vector3, limit: float) -> Array[Vector3]:
	var result: Array[Vector3] = []
	var count := polygon.size()
	if count == 0:
		return result
	for index: int in range(count):
		var current: Vector3 = polygon[index]
		var following: Vector3 = polygon[(index + 1) % count]
		var current_distance := (current - center).dot(axis) - limit
		var following_distance := (following - center).dot(axis) - limit
		if current_distance <= ON_PLANE:
			result.append(current)
		if (current_distance > ON_PLANE and following_distance < -ON_PLANE) \
				or (current_distance < -ON_PLANE and following_distance > ON_PLANE):
			var span := current_distance - following_distance
			if absf(span) > ON_PLANE:
				result.append(current.lerp(following, current_distance / span))
	return result


static func _barycentric(point: Vector3, a: Vector3, b: Vector3, c: Vector3) -> Vector3:
	var first := b - a
	var second := c - a
	var relative := point - a
	var d00 := first.dot(first)
	var d01 := first.dot(second)
	var d11 := second.dot(second)
	var d20 := relative.dot(first)
	var d21 := relative.dot(second)
	var denominator := d00 * d11 - d01 * d01
	if absf(denominator) < 1e-12:
		return Vector3(1.0, 0.0, 0.0)
	var v := (d11 * d20 - d01 * d21) / denominator
	var w := (d00 * d21 - d01 * d20) / denominator
	return Vector3(1.0 - v - w, v, w)
