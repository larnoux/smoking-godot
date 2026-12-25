## The box worlds the multi-participant hosts share. Collision first; meshes, lights and sky
## are optional, so a dedicated server never needs the renderer or a visual asset.
extends RefCounted

const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const WesternYard = preload("res://scripts/adapters/arenas/western_yard.gd")

const FIXTURES: Array[String] = ["covered", "open", "western"]
const FIXTURE_NAMES: Dictionary = {
	"covered": "Covered arena",
	"open": "Open arena",
	"western": "Western yard",
}


## In picker order. The map catalogue lists them before the staged maps, so a checkout with
## no private lane still has a match that starts.
static func catalogue_entries() -> Array:
	var entries: Array = []
	for fixture_id: String in FIXTURES:
		entries.append(MapCatalogue.box_entry(fixture_id, str(FIXTURE_NAMES.get(fixture_id, fixture_id))))
	return entries


## `participant_count` sizes the covered lanes; `include_visuals` is ignored for the Western yard.
## Returns "" or a stable error id.
static func build(parent: Node3D, fixture: String, participant_count: int, include_visuals: bool) -> String:
	if not is_instance_valid(parent):
		return "fixture_parent_invalid"
	match fixture:
		"western":
			# This adapter may not name the yard's view; a drawing host dresses it afterwards.
			var western := Node3D.new()
			western.name = WesternYard.NODE_NAME
			WesternYard.build_collision(western)
			parent.add_child(western)
			return ""
		"covered", "open":
			add_box(parent, "DiagnosticGround", Vector3(26.0, 0.2, 26.0), Vector3(0.0, -0.1, 0.0), Color("6e5840"), include_visuals)
			add_box(parent, "NorthBoundary", Vector3(26.0, 2.0, 0.25), Vector3(0.0, 1.0, -12.9), Color("43372d"), include_visuals)
			add_box(parent, "SouthBoundary", Vector3(26.0, 2.0, 0.25), Vector3(0.0, 1.0, 12.9), Color("43372d"), include_visuals)
			add_box(parent, "WestBoundary", Vector3(0.25, 2.0, 26.0), Vector3(-12.9, 1.0, 0.0), Color("43372d"), include_visuals)
			add_box(parent, "EastBoundary", Vector3(0.25, 2.0, 26.0), Vector3(12.9, 1.0, 0.0), Color("43372d"), include_visuals)
			if fixture == "covered":
				_build_covered_baffles(parent, participant_count, include_visuals)
			else:
				add_box(parent, "CentralLowCover", Vector3(3.0, 0.9, 2.0), Vector3(0.0, 0.45, -3.0), Color("806044"), include_visuals)
				add_box(parent, "CentralTallCover", Vector3(2.0, 2.0, 3.0), Vector3(0.0, 1.0, 4.0), Color("594638"), include_visuals)
			if include_visuals:
				_add_lighting(parent)
			return ""
		_:
			return "unknown_fixture"


## Only plausible: ArenaDefinition checks floor, hull clearance and occupancy.
static func spawn_points(fixture: String, participant_count: int) -> Array[Vector3]:
	var points: Array[Vector3] = []
	match fixture:
		"western":
			for z: int in range(-11, 12, 4):
				for x: int in range(-11, 12, 4):
					points.append(Vector3(float(x), 0.05, float(z)))
		"covered":
			for lane_x: float in lane_centers(participant_count):
				points.append(Vector3(lane_x, 0.05, -10.5))
				points.append(Vector3(lane_x, 0.05, 10.5))
		_:
			for z: int in range(-12, 13, 2):
				points.append(Vector3(-10.0, 0.05, float(z)))
				points.append(Vector3(10.0, 0.05, float(z)))
	return points


static func lane_centers(participant_count: int) -> Array[float]:
	var lanes := ceili(float(maxi(participant_count, 1)) / 2.0)
	var result: Array[float] = []
	if lanes <= 1:
		return [0.0]
	for index: int in lanes:
		result.append(lerpf(-10.5, 10.5, float(index) / float(lanes - 1)))
	return result


static func add_box(parent: Node3D, box_name: String, size: Vector3, position: Vector3, color: Color, include_visuals: bool) -> void:
	var body := StaticBody3D.new()
	body.name = box_name
	body.collision_layer = 1
	body.collision_mask = 1
	body.position = position
	var collision := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = size
	collision.shape = shape
	body.add_child(collision)
	if include_visuals:
		var visual := MeshInstance3D.new()
		var mesh := BoxMesh.new()
		mesh.size = size
		var material := StandardMaterial3D.new()
		material.albedo_color = color
		material.roughness = 0.95
		mesh.material = material
		visual.mesh = mesh
		body.add_child(visual)
	parent.add_child(body)


static func _build_covered_baffles(parent: Node3D, participant_count: int, include_visuals: bool) -> void:
	var lanes := lane_centers(participant_count)
	for index: int in range(lanes.size() - 1):
		var divider_x := (lanes[index] + lanes[index + 1]) * 0.5
		# Two 2 m cross-passages at z≈±5.8 keep all lanes connected.
		add_box(parent, "LaneBaffle%dNorth" % index, Vector3(0.35, 3.0, 5.2), Vector3(divider_x, 1.5, -9.4), Color("594638"), include_visuals)
		add_box(parent, "LaneBaffle%dMiddle" % index, Vector3(0.35, 3.0, 9.6), Vector3(divider_x, 1.5, 0.0), Color("594638"), include_visuals)
		add_box(parent, "LaneBaffle%dSouth" % index, Vector3(0.35, 3.0, 5.2), Vector3(divider_x, 1.5, 9.4), Color("594638"), include_visuals)


static func _add_lighting(parent: Node3D) -> void:
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-55.0, -30.0, 0.0)
	light.light_energy = 1.2
	parent.add_child(light)
	var environment := WorldEnvironment.new()
	var sky := Environment.new()
	sky.background_mode = Environment.BG_COLOR
	sky.background_color = Color("28231f")
	sky.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	sky.ambient_light_color = Color("bca585")
	sky.ambient_light_energy = 0.7
	environment.environment = sky
	parent.add_child(environment)
