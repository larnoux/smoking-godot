extends Node3D
## The Western yard's view, from primitives only, with no upstream maps or restricted assets.
## Its collision is `western_yard.gd`, built by the match worlds so a server holds the yard
## with no view; a host that draws a match gives the built yard this script and calls
## `build_view`.

const WesternYard = preload("res://scripts/adapters/arenas/western_yard.gd")

const SPAWN_POSITION := Vector3(0.0, 0.05, 10.0)
const TARGET_POSITION := Vector3(0.0, 1.0, -10.0)
## Every other body but the ground is wood.
const WALL_BODIES: Array[String] = [
	"NorthBoundary", "SouthBoundary", "WestBoundary", "EastBoundary",
	"WestCornerNorth", "WestCornerEast", "EastCornerNorth", "EastCornerWest",
]

## The range target and floor labels: a match hides them; Bot Practice and the movement arena
## keep them as landmarks.
@export var range_markers: bool = true

var _ground_material: StandardMaterial3D
var _wall_material: StandardMaterial3D
var _wood_material: StandardMaterial3D
var _accent_material: StandardMaterial3D
var _view_built: bool = false

func _ready() -> void:
	# Made on its own (the practice range, the labs) the yard has no collision yet.
	if get_node_or_null("Ground") == null:
		WesternYard.build_collision(self)
	build_view()

## Safe to call twice. The lights are moved ahead of the bodies in the child order.
func build_view() -> void:
	if _view_built:
		return
	_view_built = true
	_build_materials()
	_build_lighting()
	_build_body_meshes()
	_build_target_visual()
	_build_labels()
	set_range_markers(range_markers)

func set_range_markers(shown: bool) -> void:
	range_markers = shown
	for marker: String in ["TargetVisual", "SpawnLabel", "DoorwayLabel", "FarLabel"]:
		var node := get_node_or_null(marker) as Node3D
		if node != null:
			node.visible = shown

func get_spawn_position() -> Vector3:
	return SPAWN_POSITION

func _build_materials() -> void:
	_ground_material = _material(Color("#927d60"), 0.95)
	_wall_material = _material(Color("#5a5148"), 0.9)
	_wood_material = _material(Color("#704a32"), 0.88)
	_accent_material = _material(Color("#b38a4d"), 0.72)

func _material(color: Color, roughness: float) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = roughness
	return material

func _build_lighting() -> void:
	var world := WorldEnvironment.new()
	world.name = "WesternWorld"
	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color("#29251f")
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color("#8b806b")
	environment.ambient_light_energy = 0.8
	world.environment = environment
	add_child(world)
	move_child(world, 0)

	var key := DirectionalLight3D.new()
	key.name = "WesternKeyLight"
	key.rotation_degrees = Vector3(-52.0, -28.0, 0.0)
	key.light_color = Color("#f0d0a0")
	key.light_energy = 1.1
	key.shadow_enabled = true
	add_child(key)
	move_child(key, 1)

## Sized from each collision shape, so mesh and collision cannot disagree.
func _build_body_meshes() -> void:
	for child: Node in get_children():
		var body := child as StaticBody3D
		if body == null:
			continue
		var shape_node := body.get_node_or_null("CollisionShape3D") as CollisionShape3D
		if shape_node == null:
			continue
		var material: Material = _wood_material
		if body.name == &"Ground":
			material = _ground_material
		elif WALL_BODIES.has(String(body.name)):
			material = _wall_material
		var box := shape_node.shape as BoxShape3D
		if box != null:
			body.add_child(_mesh_box("Visual", box.size, Vector3.ZERO, material))
			continue
		var hull := shape_node.shape as ConvexPolygonShape3D
		if hull != null and hull.points.size() == 6:
			var p := hull.points
			body.add_child(_mesh_wedge("Visual", p[0], p[1], p[2], p[3], p[4], p[5], material))

func _build_target_visual() -> void:
	var target := Node3D.new()
	target.name = "TargetVisual"
	target.position = TARGET_POSITION
	add_child(target)
	target.add_child(_mesh_box("TargetPost", Vector3(0.18, 2.0, 0.18), Vector3(0.0, -1.0, 0.0), _wood_material))
	target.add_child(_mesh_box("TargetBoard", Vector3(1.6, 1.6, 0.16), Vector3.ZERO, _wall_material))
	var ring := _mesh_cylinder("TargetRing", 0.47, 0.1, Vector3(0.0, 0.0, 0.11), _accent_material)
	ring.rotation_degrees = Vector3(90.0, 0.0, 0.0)
	target.add_child(ring)
	var label := Label3D.new()
	label.name = "TargetLabel"
	label.text = "TORSO TARGET / RESERVED"
	label.position = Vector3(0.0, 1.15, 0.0)
	label.modulate = Color("#f0bd69")
	label.font_size = 32
	label.outline_size = 8
	label.outline_modulate = Color("#191714")
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	target.add_child(label)

func _build_labels() -> void:
	_add_label("SpawnLabel", "SPAWN / NEAR SIGHTLINE", Vector3(0.0, 1.9, 10.0))
	_add_label("DoorwayLabel", "TWO DOORWAYS / LOOP ROUTE", Vector3(0.0, 3.25, 1.0))
	_add_label("FarLabel", "FAR SIGHTLINE", Vector3(0.0, 1.8, -8.0))

func _add_label(label_name: String, text: String, position: Vector3) -> void:
	var label := Label3D.new()
	label.name = label_name
	label.text = text
	label.position = position
	label.modulate = Color("#e8d6b2")
	label.font_size = 26
	label.outline_size = 7
	label.outline_modulate = Color("#191714")
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	add_child(label)

func _mesh_box(mesh_name: String, size: Vector3, position: Vector3, material: Material) -> MeshInstance3D:
	var mesh_node := MeshInstance3D.new()
	mesh_node.name = mesh_name
	var mesh := BoxMesh.new()
	mesh.size = size
	mesh.material = material
	mesh_node.mesh = mesh
	mesh_node.position = position
	return mesh_node

func _mesh_cylinder(mesh_name: String, radius: float, height: float, position: Vector3, material: Material) -> MeshInstance3D:
	var mesh_node := MeshInstance3D.new()
	mesh_node.name = mesh_name
	var mesh := CylinderMesh.new()
	mesh.top_radius = radius
	mesh.bottom_radius = radius
	mesh.height = height
	mesh.material = material
	mesh_node.mesh = mesh
	mesh_node.position = position
	return mesh_node

func _mesh_wedge(mesh_name: String, lower_left: Vector3, lower_right: Vector3, upper_left_base: Vector3, upper_right_base: Vector3, upper_left: Vector3, upper_right: Vector3, material: Material) -> MeshInstance3D:
	var triangles: Array[PackedVector3Array] = [
		PackedVector3Array([lower_left, upper_left_base, lower_right]), PackedVector3Array([lower_right, upper_left_base, upper_right_base]),
		PackedVector3Array([lower_left, lower_right, upper_left]), PackedVector3Array([lower_right, upper_right, upper_left]),
		PackedVector3Array([upper_left_base, upper_left, upper_right_base]), PackedVector3Array([upper_right_base, upper_left, upper_right]),
		PackedVector3Array([lower_left, upper_left, upper_left_base]), PackedVector3Array([lower_right, upper_right_base, upper_right]),
	]
	var surface := SurfaceTool.new()
	surface.begin(Mesh.PRIMITIVE_TRIANGLES)
	surface.set_material(material)
	for triangle: PackedVector3Array in triangles:
		for vertex: Vector3 in triangle:
			surface.add_vertex(vertex)
	surface.generate_normals()
	var mesh_node := MeshInstance3D.new()
	mesh_node.name = mesh_name
	mesh_node.mesh = surface.commit()
	return mesh_node
