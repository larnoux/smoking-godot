extends RefCounted
## Synthetic collision scene for the serialize / consume probes. The same engine build gives the same bytes:
## no clock, no random number and no absolute path reaches the saved scene.

const CELLS := 12
const SCENE_FILE := "scene.scn"
const PACK_FILE := "probe.pck"
const VIRTUAL_SCENE_PATH := "res://content/probe/scene.scn"
const RAY_X := 0.37
const RAY_Z := 0.21


static func height_at(x: float, z: float) -> float:
	return sin(x * 0.7) * cos(z * 0.5) * 0.6 + 0.02 * x


static func _terrain_arrays() -> Array:
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()
	var half := CELLS * 0.5
	var eps := 0.05
	for zi in range(CELLS + 1):
		for xi in range(CELLS + 1):
			var x := float(xi) - half
			var z := float(zi) - half
			vertices.append(Vector3(x, height_at(x, z), z))
			var dhdx := (height_at(x + eps, z) - height_at(x - eps, z)) / (2.0 * eps)
			var dhdz := (height_at(x, z + eps) - height_at(x, z - eps)) / (2.0 * eps)
			normals.append(Vector3(-dhdx, 1.0, -dhdz).normalized())
			uvs.append(Vector2(float(xi) / CELLS, float(zi) / CELLS))
	var stride := CELLS + 1
	for zi in range(CELLS):
		for xi in range(CELLS):
			var a := zi * stride + xi
			var b := a + 1
			var c := a + stride
			var d := c + 1
			# Clockwise seen from above is the front face in Godot.
			indices.append_array(PackedInt32Array([a, b, c, b, d, c]))
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices
	return arrays


static func _faces_from_arrays(arrays: Array) -> PackedVector3Array:
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var faces := PackedVector3Array()
	for i in indices:
		faces.append(vertices[i])
	return faces


static func marks() -> PackedVector3Array:
	return PackedVector3Array([Vector3(1, 2, 3), Vector3(-1.5, 0.25, 4), Vector3(0, 0, 0.5)])


static func probe_meta() -> Dictionary:
	return {
		"schema_version": 1,
		"cells": CELLS,
		"ratio": 0.75,
		"label": "terrain probe",
		"marks": marks(),
	}


static func build_scene() -> Node3D:
	var arrays := _terrain_arrays()
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.resource_name = "ProbeTerrainMesh"
	# The saver invents a random id for a sub-resource that has none.
	mesh.resource_scene_unique_id = "ProbeMesh"
	var shape := ConcavePolygonShape3D.new()
	shape.set_faces(_faces_from_arrays(arrays))
	shape.backface_collision = true
	shape.resource_name = "ProbeTerrainShape"
	shape.resource_scene_unique_id = "ProbeShape"

	var root := Node3D.new()
	root.name = "ProbeRoot"
	var terrain := MeshInstance3D.new()
	terrain.name = "Terrain"
	terrain.mesh = mesh
	root.add_child(terrain)
	var body := StaticBody3D.new()
	body.name = "Collision"
	root.add_child(body)
	var shape_node := CollisionShape3D.new()
	shape_node.name = "Shape"
	shape_node.shape = shape
	body.add_child(shape_node)
	var props := Node3D.new()
	props.name = "Props"
	root.add_child(props)
	var cluster := Node3D.new()
	cluster.name = "Cluster"
	props.add_child(cluster)
	var marker := Marker3D.new()
	marker.name = "Marker"
	marker.position = Vector3(1, 2, 3)
	cluster.add_child(marker)
	root.set_meta("probe", probe_meta())
	_set_owner_recursive(root, root)
	return root


static func _set_owner_recursive(node: Node, owner_node: Node) -> void:
	for child in node.get_children():
		child.owner = owner_node
		_set_owner_recursive(child, owner_node)


static func _count_nodes(node: Node) -> int:
	var total := 1
	for child in node.get_children():
		total += _count_nodes(child)
	return total


static func _find_first(node: Node, type_name: String) -> Node:
	if node.is_class(type_name):
		return node
	for child in node.get_children():
		var found := _find_first(child, type_name)
		if found != null:
			return found
	return null


static func _sha256_hex(data: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(data)
	return ctx.finish().hex_encode()


static func measure(root: Node) -> Dictionary:
	var metrics := {
		"face_count": 0,
		"vertex_count": 0,
		"node_count": _count_nodes(root),
		"collision_face_count": 0,
		"collision_sha256": "",
		"meta_ok": false,
		"mesh_counted_via": "none",
	}
	var mesh_node := _find_first(root, "MeshInstance3D") as MeshInstance3D
	if mesh_node != null and mesh_node.mesh != null:
		var mesh := mesh_node.mesh
		var arrays := mesh.surface_get_arrays(0)
		if arrays.size() > Mesh.ARRAY_INDEX and arrays[Mesh.ARRAY_VERTEX] != null:
			var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
			metrics["vertex_count"] = verts.size()
			metrics["face_count"] = idx.size() / 3
			metrics["mesh_counted_via"] = "surface_get_arrays"
		elif mesh is ArrayMesh:
			var array_mesh := mesh as ArrayMesh
			metrics["vertex_count"] = array_mesh.surface_get_array_len(0)
			metrics["face_count"] = array_mesh.surface_get_array_index_len(0) / 3
			metrics["mesh_counted_via"] = "surface_lengths"
	var shape_node := _find_first(root, "CollisionShape3D") as CollisionShape3D
	if shape_node != null and shape_node.shape is ConcavePolygonShape3D:
		var faces: PackedVector3Array = (shape_node.shape as ConcavePolygonShape3D).get_faces()
		metrics["collision_face_count"] = faces.size() / 3
		metrics["collision_sha256"] = _sha256_hex(faces.to_byte_array())
	if root.has_meta("probe"):
		var meta: Variant = root.get_meta("probe")
		if meta is Dictionary:
			var expected := probe_meta()
			var got: Dictionary = meta
			var got_marks: Variant = got.get("marks")
			metrics["meta_ok"] = (
				got.get("schema_version") == expected["schema_version"]
				and got.get("cells") == expected["cells"]
				and is_equal_approx(float(got.get("ratio", -1.0)), float(expected["ratio"]))
				and got.get("label") == expected["label"]
				and got_marks is PackedVector3Array
				and (got_marks as PackedVector3Array) == marks()
			)
	return metrics


static func ray_probe(root: Node3D) -> Dictionary:
	var space := root.get_world_3d().direct_space_state
	var query := PhysicsRayQueryParameters3D.create(
		Vector3(RAY_X, 20.0, RAY_Z), Vector3(RAY_X, -20.0, RAY_Z))
	var hit := space.intersect_ray(query)
	if hit.is_empty():
		return {"hit": false}
	var point: Vector3 = hit["position"]
	return {
		"hit": true,
		"point": [point.x, point.y, point.z],
		"expected_height_analytic": height_at(RAY_X, RAY_Z),
		"collider": str((hit["collider"] as Node).name),
	}
