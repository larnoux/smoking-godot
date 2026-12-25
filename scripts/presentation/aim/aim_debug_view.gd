extends Node3D
## Aim guide. Bound V2 previews the frozen-bore physics adapter; the unbound
## branch is retained for the isolated V1/mounted compatibility fixtures.

const RAY_LENGTH: float = 80.0
const BoxedShotQuery = preload("res://scripts/adapters/aim/boxed_shot_query.gd")
const BoreQuery = preload("res://scripts/adapters/aim/weapon_bore_query.gd")
const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")

## One pixel, not a glyph: a wider marker covers a small, far target.
const MARKER_COLOR := Color(1.0, 0.0, 1.0)
const MARKER_SIZE := Vector2.ONE

## Below this the segment is a dot and says nothing.
const MIN_RAY_LENGTH: float = 0.5

## In from the right edge; the two readout lines fit at 1280x720 and above.
const STATUS_WIDTH: float = 200.0

var _player: CharacterBody3D
var _camera: Camera3D
var _mode_visible: bool = false
var _line_visible: bool = true
var _line: ImmediateMesh
var _line_material: StandardMaterial3D
var _status: Label
var _marker: ColorRect
var _guide: Panel
var _visuals_visible: bool = true
## Pushed in by the owner of the indicator choices rather than read from the config
## record, so the settings screen and the cycle key reach a running match.
var _box_visible: bool = false
var _marker_visible: bool = false


func configure(player: CharacterBody3D) -> void:
	_player = player
	_camera = player.call("get_camera") as Camera3D
	_build_view()


func set_aim_visible(mode_visible: bool, line_visible: bool) -> void:
	_mode_visible = mode_visible
	_line_visible = line_visible
	_apply_visuals()
	if _line != null and not mode_visible:
		_line.clear_surfaces()


func set_indicators(box_visible: bool, marker_visible: bool) -> void:
	_box_visible = box_visible
	_marker_visible = marker_visible
	_apply_visuals()


func _process(_delta: float) -> void:
	if not _mode_visible or not is_instance_valid(_player) or not is_instance_valid(_camera) or not _camera.current:
		if _line != null:
			_line.clear_surfaces()
		return
	var authoritative: bool = _player.has_method("is_authoritative_aim_bound") and bool(_player.call("is_authoritative_aim_bound"))
	if not authoritative and _player.has_method("is_authoritative_aim_enabled") and bool(_player.call("is_authoritative_aim_enabled")):
		_line.clear_surfaces()
		_marker.visible = false
		_status.text = "AIM V2 UNSUPPORTED: no valid weapon binding"
		return
	var muzzle: Transform3D = _player.call("get_boxed_muzzle_transform")
	var origin: Vector3 = muzzle.origin
	var end: Vector3 = origin - muzzle.basis.z * RAY_LENGTH
	var blocked := false
	if authoritative:
		var request := {"eye_world": _player.call("authoritative_eye_world"), "max_distance_m": RAY_LENGTH, "emitters": [{"barrel_index": 0, "bore_world": muzzle}]}
		var rays: Array[Dictionary] = [{"pellet_index": 0, "barrel_index": 0, "origin": origin, "direction": -muzzle.basis.z, "max_distance_m": RAY_LENGTH}]
		var preview: Dictionary = BoreQuery.cast(request, rays, get_world_3d().direct_space_state, [_player.get_rid()])
		if bool(preview.get("ok", false)):
			blocked = bool(preview.pellets[0].muzzle_obstructed)
			end = preview.pellets[0].endpoint
	else:
		var path: Dictionary = BoxedShotQuery.cast_from_actor(_player, Vector2.ZERO, 7)
		blocked = bool(path.get("muzzle_obstructed", false))
		if blocked:
			origin = path.origin
			end = path.end
		else:
			var hit: Dictionary = get_world_3d().direct_space_state.intersect_ray(
				PhysicsRayQueryParameters3D.create(origin, end, 7, [_player.get_rid()])
			)
			end = hit.get("position", end)
	_line_material.albedo_color = Color("#ff8266") if blocked else Color("#70f3a4")
	_line.clear_surfaces()
	if _line_visible and _visuals_visible:
		# A blocked muzzle draws the query's own segment: the shot exactly, showing what is in the way.
		var segment: Dictionary = {"from": origin, "to": end}
		if not authoritative and not blocked and _player.has_method("get_boxed_drawn_muzzle_origin"):
			segment = barrel_segment(muzzle, _player.call("get_boxed_drawn_muzzle_origin"), end)
		_line.surface_begin(Mesh.PRIMITIVE_LINES)
		_line.surface_add_vertex(to_local(segment["from"]))
		_line.surface_add_vertex(to_local(segment["to"]))
		_line.surface_end()
	_marker.visible = _mode_visible and _visuals_visible \
		and _marker_visible and not _camera.is_position_behind(end)
	if _marker.visible:
		_marker.position = (_camera.unproject_position(end) - MARKER_SIZE * 0.5).round()
	var offset: Vector2 = _player.call("get_boxed_aim_offset")
	_status.text = "AIM %s BOX%s\nGun %+0.1f° / %+0.1f°" % ["V2" if authoritative else "LEGACY V1", "  MUZZLE BLOCKED" if blocked else "", rad_to_deg(offset.x), rad_to_deg(offset.y)]
	var size: Vector2 = get_viewport().get_visible_rect().size
	_status.position = Vector2(size.x - STATUS_WIDTH, 10.0)
	var half_width: float = _player.call("get_boxed_aim_half_width")
	var half_height: float = _player.call("get_boxed_aim_half_height")
	var distance := 10.0
	var center: Vector2 = size * 0.5
	var right: Vector3 = _camera.to_global(Vector3(tan(half_width) * distance, 0.0, -distance))
	var top: Vector3 = _camera.to_global(Vector3(0.0, tan(half_height) * distance, -distance))
	var half_size := Vector2(
		absf(_camera.unproject_position(right).x - center.x),
		absf(_camera.unproject_position(top).y - center.y)
	)
	_guide.position = center - half_size
	_guide.size = half_size * 2.0


## Legacy V1 only: a cosmetic ray from the drawn muzzle to the impact. V2 never uses it:
## its diagnostic and bullet both leave WeaponAimRuntime's bore, resolved by WeaponBoreQuery.
static func barrel_segment(shot: Transform3D, drawn_muzzle: Vector3, impact: Vector3) -> Dictionary:
	var forward: Vector3 = -shot.basis.z
	var from: Vector3 = drawn_muzzle if drawn_muzzle.is_finite() else shot.origin
	var to: Vector3 = impact if impact.is_finite() else shot.origin + forward * MIN_RAY_LENGTH
	# A shot stopped beside or behind the muzzle carries on along the barrel instead.
	if (to - from).dot(forward) < MIN_RAY_LENGTH:
		to = from + forward * MIN_RAY_LENGTH
	return {"from": from, "to": to}


## The whole overlay, for judging a sight picture with nothing drawn over it. The shot is
## unaffected.
func set_visuals_visible(value: bool) -> void:
	_visuals_visible = value
	_apply_visuals()


func _apply_visuals() -> void:
	if _status == null:
		return
	var shown: bool = _mode_visible and _visuals_visible
	# The readout never stands alone over a clean screen.
	_status.visible = shown and (_line_visible or _box_visible or _marker_visible)
	_marker.visible = shown and _marker_visible
	_guide.visible = shown and _box_visible
	if _line != null and not shown:
		_line.clear_surfaces()


func _build_view() -> void:
	_line = ImmediateMesh.new()
	var mesh_instance := MeshInstance3D.new()
	mesh_instance.name = "MuzzleDebugRay"
	mesh_instance.mesh = _line
	mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_line_material = StandardMaterial3D.new()
	_line_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_line_material.albedo_color = Color("#70f3a4")
	_line_material.no_depth_test = true
	mesh_instance.material_override = _line_material
	add_child(mesh_instance)
	var layer := CanvasLayer.new()
	layer.layer = 15
	add_child(layer)
	_status = Label.new()
	_status.add_theme_color_override("font_color", Color("#b5f8d0"))
	_status.add_theme_font_size_override("font_size", UiScale.debug_font(16))
	_status.visible = false
	layer.add_child(_status)
	_marker = ColorRect.new()
	_marker.name = "AimPointMarker"
	_marker.color = MARKER_COLOR
	_marker.size = MARKER_SIZE
	_marker.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_marker.visible = false
	layer.add_child(_marker)
	_guide = Panel.new()
	_guide.visible = false
	_guide.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var style := StyleBoxFlat.new()
	style.bg_color = Color.TRANSPARENT
	style.border_color = Color(0.38, 0.95, 0.65, 0.48)
	style.set_border_width_all(1)
	_guide.add_theme_stylebox_override("panel", style)
	layer.add_child(_guide)
