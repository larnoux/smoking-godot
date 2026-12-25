extends Node3D
## The iron sight lab's diagnostic gizmos (sight line, sight points, muzzle tag),
## drawn on the live first-person model so the alignment can be judged in play.
##
## The bullet path is not drawn: the host's shot ray already is it, from
## `Profile.bullet_origin` parallel to the sights and below them by the sight
## height. If that ray stops running parallel below the sight line, the posing is
## wrong. Presentation only, debug-gated, and it never touches the shot.

const Profile = preload("res://scripts/domain/weapons/iron_sight_profile.gd")
const AimSettings = preload("res://scripts/domain/aim/aim_settings.gd")

## Matches the lab so the same thing is the same colour in both places.
const MARK_REAR := Color(0.85, 0.35, 0.0)
const MARK_FRONT := Color(0.0, 0.3, 0.85)
## The sight line carried by the animation: at rest it sits on the shot ray, and
## during a fire or reload clip the gap to that ray is the departure.
const SIGHT_COLOUR := Color(1.0, 0.0, 1.0)
## The authored muzzle tag, which on several weapons disagrees with both the sights
## and the drawn barrel.
const TAG_COLOUR := Color(1.0, 0.85, 0.0)

## Source model units; the holder scales by 1/32. A mark is an upright hairline:
## a ball big enough to see hides the sight it is lined up against.
const MARK_HAIRLINE_RADIUS := 0.04
const MARK_HAIRLINE_HEIGHT := 3.5
const MARK_RADIUS := 0.12
const LINE_RADIUS := 0.09
## How far past the front sight the lines run, in source units (about 1.9 m).
const LINE_OVERRUN := 60.0

## 0 off, 1 the host's shot ray alone (nothing here), 2 adds the sights, 3 the tag.
const LEVEL_SIGHTS := AimSettings.DEBUG_SIGHTS
const LEVEL_TAG := AimSettings.DEBUG_TAG

var level := 0

var _record: Dictionary = {}
var _tag: Node3D
var _hold_pose := Transform3D.IDENTITY
var _anchor: Node3D
var _sight_nodes: Array[Node3D] = []
var _tag_line: MeshInstance3D
var _built := false


## `tag` is the authored `tag_flash` node, or null. `hold_pose` is its transform, in
## this node's space, at the record's hold frame (where the sights were measured).
## The models animate by morphing vertices, so the marks ride the tag's movement
## relative to that frame to stay bolted to the weapon.
func configure(tag: Node3D, hold_pose: Transform3D = Transform3D.IDENTITY) -> void:
	_tag = tag
	_hold_pose = hold_pose
	refresh()


func set_record(value: Dictionary) -> void:
	_record = value if value is Dictionary else {}
	_built = false
	_rebuild()


func set_level(value: int) -> void:
	level = clampi(value, 0, LEVEL_TAG)
	_rebuild()


func refresh() -> void:
	if level < LEVEL_SIGHTS or not is_instance_valid(_tag):
		return
	var relative := global_transform.affine_inverse() * _tag.global_transform
	if is_instance_valid(_anchor):
		_anchor.transform = relative * _hold_pose.affine_inverse()
	if level < LEVEL_TAG or not is_instance_valid(_tag_line):
		return
	var start: Vector3 = relative.origin
	var direction: Vector3 = (relative.basis * Vector3.RIGHT).normalized()
	if direction.length_squared() < 0.000001:
		return
	_place(_tag_line, start, start + direction * LINE_OVERRUN)


func _rebuild() -> void:
	var want_sights := level >= LEVEL_SIGHTS and Profile.validation_error(_record).is_empty()
	var want_tag := level >= LEVEL_TAG and is_instance_valid(_tag)
	if not _built and want_sights:
		_build_sights()
	for node: Node3D in _sight_nodes:
		if is_instance_valid(node):
			node.visible = want_sights
	if want_tag and not is_instance_valid(_tag_line):
		_tag_line = _line(TAG_COLOUR, LINE_RADIUS)
		add_child(_tag_line)
	if is_instance_valid(_tag_line):
		_tag_line.visible = want_tag
	refresh()


func _build_sights() -> void:
	for node: Node3D in _sight_nodes:
		if is_instance_valid(node):
			node.queue_free()
	_sight_nodes.clear()
	if not is_instance_valid(_anchor):
		_anchor = Node3D.new()
		_anchor.name = "HoldFrameAnchor"
		add_child(_anchor)
	var rear := Profile.to_vector(_record.get("rear_sight"))
	var front := Profile.to_vector(_record.get("front_sight"))
	var axis := Profile.sight_axis(_record)
	if axis == Vector3.ZERO:
		return
	var line := _line(SIGHT_COLOUR, LINE_RADIUS)
	_anchor.add_child(line)
	_place(line, rear, front + axis * LINE_OVERRUN)
	_sight_nodes.append(line)
	for mark: Array in [[rear, MARK_REAR], [front, MARK_FRONT]]:
		var at := mark[0] as Vector3
		var colour := mark[1] as Color
		var half := Vector3.UP * (MARK_HAIRLINE_HEIGHT * 0.5)
		var hair := _line(colour, MARK_HAIRLINE_RADIUS)
		_anchor.add_child(hair)
		_place(hair, at - half, at + half)
		_sight_nodes.append(hair)
		_sight_nodes.append(_sphere(at, MARK_RADIUS, colour))
	_built = true


func _sphere(at: Vector3, radius: float, colour: Color) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	var sphere := SphereMesh.new()
	sphere.radius = radius
	sphere.height = radius * 2.0
	sphere.radial_segments = 12
	sphere.rings = 6
	instance.mesh = sphere
	instance.material_override = _material(colour)
	instance.position = at
	_anchor.add_child(instance)
	return instance


func _line(colour: Color, radius: float) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	var cylinder := CylinderMesh.new()
	cylinder.top_radius = radius
	cylinder.bottom_radius = radius
	cylinder.radial_segments = 6
	cylinder.rings = 0
	instance.mesh = cylinder
	instance.material_override = _material(colour)
	return instance


func _place(instance: MeshInstance3D, from: Vector3, to: Vector3) -> void:
	var length := from.distance_to(to)
	if length <= 0.0001:
		return
	instance.position = (from + to) * 0.5
	instance.basis = Basis(Quaternion(Vector3.UP, (to - from).normalized()))
	if instance.mesh is CylinderMesh:
		(instance.mesh as CylinderMesh).height = length


func _material(colour: Color) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = colour
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	# Readable through the weapon.
	material.no_depth_test = true
	material.render_priority = 2
	return material
