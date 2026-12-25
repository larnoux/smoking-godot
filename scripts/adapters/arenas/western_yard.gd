## The Western practice yard's collision, which a server builds with no renderer; the view is
## `western_greybox.gd`. Bodies and markers keep one order and fixed names: the navigation
## bake, the tests and the view find them by name.
extends RefCounted

const NODE_NAME := "WesternGreybox"
const BODY_LAYER := 1
const BODY_MASK := 1


static func build_collision(parent: Node3D) -> void:
	_add_box(parent, "Ground", Vector3(28.0, 0.2, 28.0), Vector3(0.0, -0.1, 0.0))
	_add_box(parent, "NorthBoundary", Vector3(28.0, 2.5, 0.3), Vector3(0.0, 1.25, -13.85))
	_add_box(parent, "SouthBoundary", Vector3(28.0, 2.5, 0.3), Vector3(0.0, 1.25, 13.85))
	_add_box(parent, "WestBoundary", Vector3(0.3, 2.5, 28.0), Vector3(-13.85, 1.25, 0.0))
	_add_box(parent, "EastBoundary", Vector3(0.3, 2.5, 28.0), Vector3(13.85, 1.25, 0.0))

	_add_marker(parent, "RouteStart", Vector3(0.0, 0.0, 10.0))
	_add_marker(parent, "RouteNorthSightline", Vector3(0.0, 0.0, 4.0))
	_add_marker(parent, "RouteWestDoorway", Vector3(-6.0, 0.0, 1.0))
	_add_marker(parent, "RouteEastDoorway", Vector3(6.0, 0.0, 1.0))
	_add_marker(parent, "RouteRampBase", Vector3(3.0, 0.0, 4.8))
	_add_marker(parent, "RouteRampTop", Vector3(3.0, 0.75, 1.2))
	_add_marker(parent, "RouteFarSightline", Vector3(0.0, 0.0, -8.0))

	_add_box(parent, "NearCover", Vector3(3.2, 1.0, 1.0), Vector3(-3.6, 0.5, 5.0))
	_add_box(parent, "FarCover", Vector3(3.2, 1.0, 1.0), Vector3(3.6, 0.5, -5.0))

	# A ramp rather than steps, so the vertical route never relies on stepping up a box edge.
	_add_ramp(parent, "LookoutRamp", 2.6, 0.75, 4.0, Vector3(3.0, 0.0, 3.0))
	# Starts where the ramp's top surface ends: no step lip between them.
	_add_box(parent, "LookoutDeck", Vector3(2.8, 0.22, 1.0), Vector3(3.0, 0.64, 0.5))

	_add_box(parent, "WestDoorwayLeft", Vector3(0.45, 2.8, 3.8), Vector3(-7.7, 1.4, 1.0))
	_add_box(parent, "WestDoorwayRight", Vector3(0.45, 2.8, 3.8), Vector3(-4.3, 1.4, 1.0))
	_add_box(parent, "WestDoorwayHeader", Vector3(3.8, 0.45, 0.45), Vector3(-6.0, 2.58, 1.0))
	_add_box(parent, "EastDoorwayLeft", Vector3(0.45, 2.8, 3.8), Vector3(4.3, 1.4, 1.0))
	_add_box(parent, "EastDoorwayRight", Vector3(0.45, 2.8, 3.8), Vector3(7.7, 1.4, 1.0))
	_add_box(parent, "EastDoorwayHeader", Vector3(3.8, 0.45, 0.45), Vector3(6.0, 2.58, 1.0))

	_add_box(parent, "WestCornerNorth", Vector3(4.0, 2.0, 0.45), Vector3(-10.0, 1.0, -4.0))
	_add_box(parent, "WestCornerEast", Vector3(0.45, 2.0, 4.0), Vector3(-8.0, 1.0, -2.0))
	_add_box(parent, "EastCornerNorth", Vector3(4.0, 2.0, 0.45), Vector3(10.0, 1.0, -4.0))
	_add_box(parent, "EastCornerWest", Vector3(0.45, 2.0, 4.0), Vector3(8.0, 1.0, -2.0))


static func _add_marker(parent: Node3D, marker_name: String, position: Vector3) -> void:
	var marker := Marker3D.new()
	marker.name = marker_name
	marker.position = position
	parent.add_child(marker)


static func _add_box(parent: Node3D, box_name: String, size: Vector3, position: Vector3) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.name = box_name
	body.collision_layer = BODY_LAYER
	body.collision_mask = BODY_MASK
	body.position = position
	var shape_node := CollisionShape3D.new()
	shape_node.name = "CollisionShape3D"
	var box_shape := BoxShape3D.new()
	box_shape.size = size
	shape_node.shape = box_shape
	body.add_child(shape_node)
	parent.add_child(body)
	return body


## A wedge, low edge at +Z, rising to `height` at -Z. The view builds the ramp's mesh from
## the six points in this order.
static func _add_ramp(parent: Node3D, ramp_name: String, width: float, height: float, length: float, position: Vector3) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.name = ramp_name
	body.collision_layer = BODY_LAYER
	body.collision_mask = BODY_MASK
	body.position = position
	var half_width := width * 0.5
	var half_length := length * 0.5
	var lower_left := Vector3(-half_width, 0.0, half_length)
	var lower_right := Vector3(half_width, 0.0, half_length)
	var upper_left_base := Vector3(-half_width, 0.0, -half_length)
	var upper_right_base := Vector3(half_width, 0.0, -half_length)
	var upper_left := Vector3(-half_width, height, -half_length)
	var upper_right := Vector3(half_width, height, -half_length)
	var shape_node := CollisionShape3D.new()
	shape_node.name = "CollisionShape3D"
	var shape := ConvexPolygonShape3D.new()
	shape.points = PackedVector3Array([lower_left, lower_right, upper_left_base, upper_right_base, upper_left, upper_right])
	shape_node.shape = shape
	body.add_child(shape_node)
	parent.add_child(body)
	return body
