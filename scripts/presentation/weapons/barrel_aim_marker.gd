extends Node3D
## Presentation-only barrel calibration and marker for a private weapon viewport.

const FORWARD_AXIS := Vector3.RIGHT
const MARKER_COLOR := Color(0.15, 0.95, 0.35, 1.0)
const TAG_VECTOR_LENGTH := 2.56 # Source model units; the holder scales by 1/32.

var muzzle: Node3D
var forward: Node3D
var calibration_source := "none"
var _line: MeshInstance3D
var _model: Node3D
var _flash_tag: Node3D
var _last_morph_signature := ""


func configure(model: Node3D) -> bool:
	_model = model
	var tags := model.find_children("tag_flash", "Node3D", true, false)
	if not tags.is_empty():
		_flash_tag = tags[0] as Node3D
		muzzle = Node3D.new()
		muzzle.name = "FreeAimBarrelMuzzle"
		_flash_tag.add_child(muzzle)
		forward = Node3D.new()
		forward.name = "FreeAimBarrelForward"
		forward.position = FORWARD_AXIS * TAG_VECTOR_LENGTH
		_flash_tag.add_child(forward)
		# The debug mesh stays outside the imported model tree so geometry scans
		# and culling inspections do not see it.
		var tag_marker_parent := model.get_parent() as Node3D
		if tag_marker_parent != null:
			_build_line(tag_marker_parent, Vector3.ZERO, FORWARD_AXIS * TAG_VECTOR_LENGTH)
			_update_tag_line()
		calibration_source = "tag_flash"
		set_vector_visible(false)
		return true
	var calibration := _calibrate(model)
	if not bool(calibration.get("valid", false)):
		return false
	muzzle = Node3D.new()
	muzzle.name = "FreeAimBarrelMuzzle"
	muzzle.position = calibration.muzzle
	model.add_child(muzzle)
	forward = Node3D.new()
	forward.name = "FreeAimBarrelForward"
	forward.position = calibration.forward
	model.add_child(forward)
	var marker_parent := model.get_parent() as Node3D
	if marker_parent != null:
		_build_line(marker_parent, model.transform * muzzle.position, model.transform * forward.position)
	calibration_source = "mesh_tip"
	set_vector_visible(false)
	return true


## The authored source muzzle tag, when this model has one. V2 model posing
## rotates the holder so this tag's axis becomes the free-aim vector.
func barrel_tag() -> Node3D:
	return _flash_tag if is_instance_valid(_flash_tag) else null


func screen_points(camera: Camera3D) -> Dictionary:
	refresh()
	if not is_instance_valid(camera) or not is_instance_valid(muzzle) or not is_instance_valid(forward):
		return {"valid": false, "muzzle": Vector2.ZERO, "forward": Vector2.ZERO, "muzzle_depth": 0.0, "forward_depth": 0.0}
	var muzzle_screen := camera.unproject_position(muzzle.global_position)
	var forward_screen := camera.unproject_position(forward.global_position)
	var muzzle_depth := -camera.to_local(muzzle.global_position).z
	var forward_depth := -camera.to_local(forward.global_position).z
	var valid := muzzle_screen.is_finite() and forward_screen.is_finite() and is_finite(muzzle_depth) and is_finite(forward_depth) and muzzle_depth > 0.0 and forward_depth > muzzle_depth
	return {"valid": valid, "muzzle": muzzle_screen, "forward": forward_screen, "muzzle_depth": muzzle_depth, "forward_depth": forward_depth}


func set_vector_visible(value: bool) -> void:
	if is_instance_valid(_line):
		_line.visible = value
		if value and is_instance_valid(_flash_tag):
			_update_tag_line()


## GLB view meshes use morph targets for MD3 frames; without a muzzle tag this
## recalibrates from the weighted vertices so the ray tracks the rendered pose.
func refresh() -> void:
	if is_instance_valid(_flash_tag):
		if is_instance_valid(_line) and _line.visible:
			_update_tag_line()
		return
	if not is_instance_valid(_model) or not is_instance_valid(muzzle) or not is_instance_valid(forward):
		return
	var signature := _morph_signature()
	if signature == _last_morph_signature:
		return
	_last_morph_signature = signature
	var calibration := _calibrate(_model)
	if not bool(calibration.get("valid", false)):
		return
	muzzle.position = calibration.muzzle
	forward.position = calibration.forward
	if is_instance_valid(_line):
		var parent := _line.get_parent() as Node3D
		if parent != null:
			var start := _model.transform * muzzle.position
			var finish := _model.transform * forward.position
			_line.position = (start + finish) * 0.5
			_line.basis = Basis(Quaternion(Vector3.UP, (finish - start).normalized()))
			if _line.mesh is CylinderMesh:
				(_line.mesh as CylinderMesh).height = start.distance_to(finish)


func _update_tag_line() -> void:
	if not is_instance_valid(_line) or not is_instance_valid(muzzle) or not is_instance_valid(forward):
		return
	var parent := _line.get_parent() as Node3D
	if parent == null:
		return
	var inverse := parent.global_transform.affine_inverse()
	var start: Vector3 = inverse * muzzle.global_position
	var finish: Vector3 = inverse * forward.global_position
	var direction := finish - start
	if direction.length_squared() <= 0.000001:
		return
	_line.position = (start + finish) * 0.5
	_line.basis = Basis(Quaternion(Vector3.UP, direction.normalized()))
	if _line.mesh is CylinderMesh:
		(_line.mesh as CylinderMesh).height = start.distance_to(finish)


func _morph_signature() -> String:
	var result := ""
	for node: Node in _model.find_children("*", "MeshInstance3D", true, false):
		var mesh_node := node as MeshInstance3D
		if mesh_node.mesh == null:
			continue
		result += str(mesh_node.get_instance_id()) + ":"
		for blend_index: int in mesh_node.mesh.get_blend_shape_count():
			result += "%0.6f," % mesh_node.get_blend_shape_value(blend_index)
	return result


func _calibrate(model: Node3D) -> Dictionary:
	var points: Array[Vector3] = []
	for node: Node in model.find_children("*", "MeshInstance3D", true, false):
		var mesh_node := node as MeshInstance3D
		if mesh_node.mesh == null:
			continue
		var local_to_model := model.global_transform.affine_inverse() * mesh_node.global_transform
		for surface: int in mesh_node.mesh.get_surface_count():
			var arrays := mesh_node.mesh.surface_get_arrays(surface)
			if arrays.size() <= Mesh.ARRAY_VERTEX or not (arrays[Mesh.ARRAY_VERTEX] is PackedVector3Array):
				continue
			var vertices := arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array
			var active_blends: Array[Dictionary] = []
			if mesh_node.mesh is ArrayMesh:
				var blends: Array = (mesh_node.mesh as ArrayMesh).surface_get_blend_shape_arrays(surface)
				for blend_index: int in blends.size():
					var weight := mesh_node.get_blend_shape_value(blend_index)
					if is_zero_approx(weight) or not (blends[blend_index] is Array):
						continue
					var blend_arrays := blends[blend_index] as Array
					if blend_arrays.size() <= Mesh.ARRAY_VERTEX or not (blend_arrays[Mesh.ARRAY_VERTEX] is PackedVector3Array):
						continue
					active_blends.append({"weight": weight, "vertices": blend_arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array})
			for vertex_index: int in vertices.size():
				var vertex := _morphed_vertex(vertices, active_blends, vertex_index)
				var point := local_to_model * vertex
				if point.is_finite():
					points.append(point)
	if points.is_empty():
		return {"valid": false}
	var minimum := points[0]
	var maximum := points[0]
	for point: Vector3 in points:
		minimum = minimum.min(point)
		maximum = maximum.max(point)
	var span := maximum.x - minimum.x
	if not is_finite(span) or span <= 0.0001:
		return {"valid": false}
	# Source +X stays GLB +X; the view holder turns it to the camera's forward.
	# The tip is the mean of the outermost 2% of vertices along +X.
	var threshold := maximum.x - maxf(span * 0.02, 0.001)
	var tip := Vector3.ZERO
	var count := 0
	for point: Vector3 in points:
		if point.x >= threshold:
			tip += point
			count += 1
	if count == 0:
		return {"valid": false}
	tip /= float(count)
	var length := clampf(span * 0.08, 0.04, 0.35)
	return {"valid": true, "muzzle": tip, "forward": tip + FORWARD_AXIS * length}


func _morphed_vertex(vertices: PackedVector3Array, active_blends: Array[Dictionary], vertex_index: int) -> Vector3:
	var vertex := vertices[vertex_index]
	for blend: Dictionary in active_blends:
		var blend_vertices := blend["vertices"] as PackedVector3Array
		if vertex_index < blend_vertices.size():
			vertex += (blend_vertices[vertex_index] - vertices[vertex_index]) * float(blend["weight"])
	return vertex


func _build_line(parent: Node3D, start: Vector3, finish: Vector3) -> void:
	_line = MeshInstance3D.new()
	_line.name = "FreeAimBarrelVector"
	var line := CylinderMesh.new()
	line.top_radius = 0.05 if is_instance_valid(_flash_tag) else 0.012
	line.bottom_radius = line.top_radius
	line.height = start.distance_to(finish)
	_line.mesh = line
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = MARKER_COLOR
	material.emission_enabled = true
	material.emission = MARKER_COLOR
	_line.material_override = material
	_line.position = (start + finish) * 0.5
	_line.basis = Basis(Quaternion(Vector3.UP, (finish - start).normalized()))
	parent.add_child(_line)
