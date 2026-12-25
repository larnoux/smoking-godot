# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived CG_PlayerShadow, CG_ImpactMark (temporary marks) and the markShadow shader:
# SG 1.1 633725a6276cf2ab1be878d37fde0c953e79668a, code/cgame/cg_players.c:2601-2674,
# code/cgame/cg_marks.c:123-253, code/renderer/tr_marks.c:252-445, code/qcommon/q_math.c:352-420
# and :1039-1072, scripts/gfx.shader markShadow. Copyright 1999-2005 Id Software; 2000-2003 Iron
# Claw; 2005-2012 Smokin' Guns. GNU GPL version 2 or later; without warranty.
extends Node3D
## CG_PlayerShadow traces a box 128 units down from the feet and darkens the hit plane
## by 1 - fraction. Draw a flat markShadow quad when the world hook is unavailable.

const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const ContentImage = preload("res://scripts/adapters/content/content_image.gd")
const ByteOutput = preload("res://scripts/presentation/maps/map_byte_output.gd")

const CASTER_GROUP: StringName = &"player_shadow_caster"
const META_YAW: StringName = &"player_shadow_yaw"
const META_SUPPRESS: StringName = &"player_shadow_suppress"
const META_WHEN_HIDDEN: StringName = &"player_shadow_when_hidden"

## The image `markShadow` names (`scripts/gfx.shader`, `map gfx/damage/shadow.tga`).
const DEFAULT_TEXTURE := "res://assets/_restricted_upstream/sg_pak0/gfx/damage/shadow.tga"

## cg_players.c:2610.
const SHADOW_DISTANCE_UNITS: float = 128.0
## cg_players.c:2616, in source units: mins (-15, -15, 0), maxs (15, 15, 2).
const BOX_HALF_WIDTH_UNITS: float = 15.0
const BOX_MIN_Z_UNITS: float = 0.0
const BOX_MAX_Z_UNITS: float = 2.0
## cg_players.c:2668, the radius CG_ImpactMark is called with.
const MARK_RADIUS_UNITS: float = 24.0

const UNITS_PER_METRE: float = 32.0
## The start-solid test uses a box this much smaller on every side, in metres.
const START_SOLID_SHRINK: float = 0.03
## Metres. A player flush against a wall, or resting 2 cm into it, must be given the floor under
## them, not the wall beside them, as the original's trace is.
const CONTACT_SHRINK: float = 0.05
const CONTACT_MARGIN: float = 0.02
## Metres: how far beyond an edge contact the downward face ray is cast, and how far it runs each way.
const FACE_NUDGE: float = 0.03
const FACE_REACH: float = 0.25
## Metres along the normal standing in for `polygonOffset`, growing with camera distance up to LIFT_MAX.
const LIFT_BASE: float = 0.006
const LIFT_PER_METRE: float = 0.001
const LIFT_MAX: float = 0.05
## Metres from the origin that a mark can touch: the trace down, the mark's corner, and the 32 units
## above its plane the hook still projects (its MARK_ABOVE).
const PRECULL_RADIUS: float = (SHADOW_DISTANCE_UNITS + MARK_RADIUS_UNITS * 1.4143 + 32.0) / UNITS_PER_METRE
const TEXTURE_RETRY_MSEC: int = 5000

const SKIP_NOT_NODE3D := "not_node3d"
const SKIP_SUPPRESSED := "suppressed"
const SKIP_HIDDEN := "hidden"
const SKIP_TEXTURE_MISSING := "texture_missing"
const SKIP_START_SOLID := "start_solid"
const SKIP_NO_GROUND := "no_ground"
const SKIP_NO_WORLD := "no_world"
const SKIP_OUTSIDE_VIEW := "outside_view"
const SKIP_TOO_FAR := "too_far"
const PATH_NONE := "none"
const PATH_HOOK := "world_hook"
const PATH_QUAD := "flat_quad"

## A legacy path for the content resolver. Set it before the node enters the tree, or call `reload_texture()`.
var texture_path: String = DEFAULT_TEXTURE
## The port's player-solid mask.
var world_mask: int = 1
## A world_capsule_shadows.gd node, or null. While it `is_attached()`, the marks go to it and no
## quad is shown.
var world_hook: Node = null

var _texture: Texture2D = null
var _texture_state: String = "untried"
var _next_texture_try_msec: int = 0
var _shader: Shader = null
var _quad: ArrayMesh = null
var _pool: Array[MeshInstance3D] = []
var _materials: Array[ShaderMaterial] = []
var _alphas: Array[float] = []
var _used: int = 0
var _box: BoxShape3D = null
var _probe_box: BoxShape3D = null
var _contact_box: BoxShape3D = null
var _sweep_query: PhysicsShapeQueryParameters3D = null
var _overlap_query: PhysicsShapeQueryParameters3D = null
var _contact_query: PhysicsShapeQueryParameters3D = null
var _face_query: PhysicsRayQueryParameters3D = null
var _edge_normals: int = 0
var _records: Array[Dictionary] = []
var _frame_skipped: Dictionary = {}
var _total_skipped: Dictionary = {}
var _casters: int = 0
var _frames: int = 0
var _sweeps: int = 0
var _normal_fallbacks: int = 0
var _path: String = PATH_NONE
## Told when the marks stop coming.
var _fed_hook: Node = null


func _ready() -> void:
	reload_texture()


func _exit_tree() -> void:
	_release_hook()
	# The engine refuses to free a child in the middle of its parent's own exit.
	for mark: MeshInstance3D in _pool:
		if is_instance_valid(mark):
			mark.queue_free()
	_pool.clear()
	_materials.clear()
	_alphas.clear()
	_records.clear()
	_used = 0


## True when the image is loaded; the component draws nothing until it is.
func reload_texture() -> bool:
	_texture = null
	_texture_state = "missing"
	_next_texture_try_msec = Time.get_ticks_msec() + TEXTURE_RETRY_MSEC
	# Through the content resolver, never the editor's import cache. Mipmaps as the original builds
	# them for a mark shader.
	var image: Image = ContentImage.load_image(texture_path, false, false)
	if image != null and not image.is_empty():
		image.generate_mipmaps()
		_texture = ImageTexture.create_from_image(image)
		_texture_state = "loaded"
		for material: ShaderMaterial in _materials:
			material.set_shader_parameter("mark_texture", _texture)
	return _texture != null


## `skipped` counts the last frame's casters with no mark, by reason; `skipped_total` since the start.
func diagnostics() -> Dictionary:
	return {
		"casters": _casters,
		"marks_drawn": _records.size(),
		"skipped": _frame_skipped.duplicate(),
		"skipped_total": _total_skipped.duplicate(),
		"pool": _pool.size(),
		"texture": _texture_state,
		"texture_path": texture_path,
		"frames": _frames,
		"sweeps": _sweeps,
		"normal_fallbacks": _normal_fallbacks,
		"edge_normals": _edge_normals,
		"path": _path,
		"quads_shown": _used,
	}


## The marks drawn last frame. `centre` is the point on the plane; `position` is the quad's centre
## after the lift on the flat-quad path, and `centre` through the hook.
func marks() -> Array[Dictionary]:
	return _records.duplicate()


## The trace of `CG_PlayerShadow` from feet in Godot metres. `position` is on the contact plane
## under the origin; `reason` is "" on a hit.
func trace_below(feet: Vector3) -> Dictionary:
	var result := {"hit": false, "reason": SKIP_NO_WORLD, "fraction": 1.0, "position": feet, "normal": Vector3.UP}
	var world := get_world_3d()
	if world == null:
		return result
	var space: PhysicsDirectSpaceState3D = world.direct_space_state
	if space == null:
		return result
	_prepare_queries()
	var origin: Vector3 = feet + Vector3.UP * SourceSpace.ORIGIN_ABOVE_FEET_METRES
	var centre: Vector3 = origin + Vector3.UP * (0.5 * (BOX_MIN_Z_UNITS + BOX_MAX_Z_UNITS) / UNITS_PER_METRE)
	var motion: Vector3 = Vector3.DOWN * (SHADOW_DISTANCE_UNITS / UNITS_PER_METRE)
	# trace.startsolid / allsolid. Asked first and separately: `cast_motion` never reports what the
	# shape already touches at its start (it answers "nothing in the way").
	_overlap_query.transform = Transform3D(Basis.IDENTITY, centre)
	if not space.intersect_shape(_overlap_query, 1).is_empty():
		result["reason"] = SKIP_START_SOLID
		return result
	_sweep_query.transform = Transform3D(Basis.IDENTITY, centre)
	_sweep_query.motion = motion
	_sweeps += 1
	var swept: PackedFloat32Array = space.cast_motion(_sweep_query)
	# `fraction == 1.0`: the box reached the end of its fall without touching anything.
	if swept.size() < 2 or swept[1] >= 1.0:
		result["reason"] = SKIP_NO_GROUND
		return result
	var fraction: float = clampf(swept[0], 0.0, 1.0)
	var end_origin: Vector3 = origin + motion * fraction
	# The box is left a little short of the floor, so the contact is searched for within a margin.
	_contact_query.transform = Transform3D(Basis.IDENTITY, centre + motion * fraction)
	var rest: Dictionary = space.get_rest_info(_contact_query)
	var normal := Vector3.UP
	var point: Vector3 = end_origin
	if rest.is_empty() or not (rest["normal"] as Vector3).is_finite() or (rest["normal"] as Vector3).is_zero_approx():
		_normal_fallbacks += 1
	else:
		normal = (rest["normal"] as Vector3).normalized()
		# The engine's normal may point either way; the plane faces the box that came down onto it.
		if normal.dot(motion) > 0.0:
			normal = -normal
		point = rest["point"] as Vector3
		# On an edge the engine answers between the two faces; the original takes the face the box
		# crossed last, which one ray straight down just beyond the contact finds.
		if normal.y < 0.9999:
			var box_centre: Vector3 = centre + motion * fraction
			var away := Vector3(point.x - box_centre.x, 0.0, point.z - box_centre.z)
			if away.length_squared() > 0.000001:
				var over: Vector3 = point + away.normalized() * FACE_NUDGE
				_face_query.from = over + Vector3.UP * FACE_REACH
				_face_query.to = over - Vector3.UP * FACE_REACH
				var face: Dictionary = space.intersect_ray(_face_query)
				if not face.is_empty() and (face["normal"] as Vector3).y > normal.y + 0.0001:
					normal = (face["normal"] as Vector3).normalized()
					point = face["position"] as Vector3
					_edge_normals += 1
		# On a slope the box rests off the plane under the player.
		end_origin = end_origin - normal * (end_origin - point).dot(normal)
	result["hit"] = true
	result["reason"] = ""
	result["fraction"] = fraction
	result["position"] = end_origin
	result["normal"] = normal
	return result


func _process(_delta: float) -> void:
	FrameProfiler.begin(&"shadows/blob")
	_frames += 1
	_frame_skipped = {}
	_records.clear()
	_used = 0
	var casters: Array[Node] = get_tree().get_nodes_in_group(CASTER_GROUP)
	_casters = casters.size()
	FrameProfiler.count(&"shadow casters", _casters)
	if _texture == null and _casters > 0 and Time.get_ticks_msec() >= _next_texture_try_msec:
		reload_texture()
	var camera: Camera3D = get_viewport().get_camera_3d() if get_viewport() != null else null
	var hooked: bool = _hook_ready()
	if _fed_hook != null and (not hooked or _fed_hook != world_hook):
		_release_hook()
	var frustum: Array[Plane] = camera.get_frustum() if camera != null else ([] as Array[Plane])
	var reach: float = 0.0
	if hooked and world_hook.get("max_distance") is float:
		reach = world_hook.get("max_distance")
	for node: Node in casters:
		_draw_for(node, camera, hooked, frustum, reach)
	_path = PATH_NONE
	if hooked:
		# Given every frame, an empty list too: that is what clears the hook's marks.
		world_hook.call("set_marks", _records, _texture)
		_fed_hook = world_hook
		_path = PATH_HOOK
	elif not _records.is_empty():
		_path = PATH_QUAD
	# Hidden, never freed: a steady crowd allocates nothing after its first frame.
	for index: int in range(_used, _pool.size()):
		if _pool[index].visible:
			_pool[index].visible = false
	FrameProfiler.end(&"shadows/blob")


func _hook_ready() -> bool:
	# A freed hook compares equal to null in some checks and calling it would raise.
	if not is_instance_valid(world_hook) or not world_hook.has_method("set_marks") or not world_hook.has_method("is_attached"):
		return false
	return bool(world_hook.call("is_attached"))


func _release_hook() -> void:
	if is_instance_valid(_fed_hook) and _fed_hook.has_method("set_marks"):
		var none: Array[Dictionary] = []
		_fed_hook.call("set_marks", none, null)
	_fed_hook = null


func _draw_for(node: Node, camera: Camera3D, hooked: bool, frustum: Array[Plane] = [], reach: float = 0.0) -> void:
	if not (node is Node3D):
		_skip(SKIP_NOT_NODE3D)
		return
	var caster := node as Node3D
	if bool(caster.get_meta(META_SUPPRESS, false)):
		_skip(SKIP_SUPPRESSED)
		return
	if not caster.is_visible_in_tree() and not bool(caster.get_meta(META_WHEN_HIDDEN, false)):
		_skip(SKIP_HIDDEN)
		return
	# Before the three physics queries, so a caster whose mark cannot reach the picture costs none.
	if camera != null:
		var origin: Vector3 = caster.global_position + Vector3.UP * SourceSpace.ORIGIN_ABOVE_FEET_METRES
		if _outside_view(frustum, origin):
			_skip(SKIP_OUTSIDE_VIEW)
			return
		# The mark lies at most the trace's length under the origin, and the hook shows
		# nothing at `reach` or beyond from the eye.
		if reach > 0.0 and origin.distance_to(camera.global_position) - SHADOW_DISTANCE_UNITS / UNITS_PER_METRE >= reach:
			_skip(SKIP_TOO_FAR)
			return
	if _texture == null:
		_skip(SKIP_TEXTURE_MISSING)
		return
	var hit: Dictionary = trace_below(caster.global_position)
	if not bool(hit["hit"]):
		_skip(str(hit["reason"]))
		return
	var fraction: float = hit["fraction"]
	# cg_players.c:2659. CG_ImpactMark then stores the colour as bytes, truncated (`cg_marks.c:205-208`).
	var alpha: float = 1.0 - fraction
	var strength: float = floorf(clampf(alpha, 0.0, 1.0) * 255.0) / 255.0
	var yaw: float = _legs_yaw(caster)
	var normal: Vector3 = hit["normal"]
	var basis_axes: Basis = mark_basis(normal, yaw)
	var radius: float = MARK_RADIUS_UNITS / UNITS_PER_METRE
	var on_plane: Vector3 = hit["position"]
	var centre: Vector3 = on_plane
	if not hooked:
		var lift: float = LIFT_BASE
		if camera != null:
			lift = minf(LIFT_BASE + LIFT_PER_METRE * camera.global_position.distance_to(centre), LIFT_MAX)
		centre += normal * lift
		var mark := _mark_at(_used)
		_used += 1
		mark.global_transform = Transform3D(Basis(basis_axes.x * radius, basis_axes.y, basis_axes.z * radius), centre)
		mark.visible = true
		if not is_equal_approx(_alphas[_used - 1], strength):
			_materials[_used - 1].set_shader_parameter("strength", strength)
			_alphas[_used - 1] = strength
	_records.append({"caster": caster, "position": centre, "normal": normal, "alpha": strength,
		"fraction": fraction, "yaw": yaw, "radius": radius, "basis": basis_axes,
		"centre": on_plane, "s_axis": basis_axes.x, "t_axis": basis_axes.z, "strength": strength})


func _skip(reason: String) -> void:
	_frame_skipped[reason] = int(_frame_skipped.get(reason, 0)) + 1
	_total_skipped[reason] = int(_total_skipped.get(reason, 0)) + 1


## The frustum's plane normals point out of the view.
static func _outside_view(frustum: Array[Plane], origin: Vector3) -> bool:
	for plane: Plane in frustum:
		if plane.distance_to(origin) > PRECULL_RADIUS:
			return true
	return false


## `cent->pe.legs.yawAngle` in source degrees: the caster's metadata, else its own yaw.
func _legs_yaw(caster: Node3D) -> float:
	# `get_meta` with a null default is an error when the key is absent, so ask first.
	if caster.has_meta(META_YAW):
		var given: Variant = caster.get_meta(META_YAW)
		if given is float or given is int:
			var degrees: float = float(given)
			if is_finite(degrees):
				return degrees
	var forward: Vector3 = caster.global_transform.basis.z
	return SourceSpace.yaw(atan2(forward.x, forward.z))


## As `CG_ImpactMark` builds it (`cg_marks.c:183-187`), in Godot space: x the s axis (`axis[1]`),
## y the normal (`axis[0]`), z the t axis (`axis[2]`); turned counter-clockwise seen from the normal's tip.
static func mark_basis(godot_normal: Vector3, yaw_degrees: float) -> Basis:
	var axis0: Vector3 = _to_source_unit(godot_normal)
	var axis2: Vector3 = _perpendicular(axis0).rotated(axis0, deg_to_rad(yaw_degrees))
	var axis1: Vector3 = axis0.cross(axis2)
	return Basis(_to_godot_unit(axis1), _to_godot_unit(axis0), _to_godot_unit(axis2))


## q_math.c:1042-1072. Assumes a unit `src`.
static func _perpendicular(src: Vector3) -> Vector3:
	var pos: int = 0
	var smallest: float = 1.0
	for index: int in 3:
		if absf(src[index]) < smallest:
			pos = index
			smallest = absf(src[index])
	var axis := Vector3.ZERO
	axis[pos] = 1.0
	# ProjectPointOnPlane, then VectorNormalize.
	return (axis - src * (axis.dot(src) / src.dot(src))).normalized()


static func _to_source_unit(godot_direction: Vector3) -> Vector3:
	return SourceSpace.vector(godot_direction).normalized()


static func _to_godot_unit(source_direction: Vector3) -> Vector3:
	return SourceSpace.godot_vector(source_direction).normalized()


func _mark_at(index: int) -> MeshInstance3D:
	while _pool.size() <= index:
		_ensure_resources()
		var mark := MeshInstance3D.new()
		mark.name = "PlayerBlobShadow%d" % _pool.size()
		mark.mesh = _quad
		var material := ShaderMaterial.new()
		material.shader = _shader
		material.set_shader_parameter("mark_texture", _texture)
		material.set_shader_parameter("strength", 0.0)
		mark.material_override = material
		mark.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mark.top_level = true
		mark.visible = false
		add_child(mark)
		_pool.append(mark)
		_materials.append(material)
		_alphas.append(0.0)
	return _pool[index]


func _ensure_resources() -> void:
	if _shader == null:
		_shader = Shader.new()
		# markShadow's `blendFunc GL_ZERO GL_ONE_MINUS_SRC_COLOR`: `blend_mul` multiplies the frame by
		# ALBEDO = 1 - image * strength. No depth write, as a blended poly writes none. The byte output
		# lands the dark products on the byte the original stores.
		_shader.code = """shader_type spatial;
render_mode unshaded, blend_mul, cull_disabled, depth_draw_never, shadows_disabled;
%suniform sampler2D mark_texture : source_color, filter_linear_mipmap, repeat_disable;
uniform float strength = 0.0;
void fragment() {
	vec3 dark = texture(mark_texture, UV).rgb * strength;
	ALBEDO = vec3(1.0) - dark;
	%s
}
""" % [ByteOutput.declarations(), ByteOutput.fragment_tail()]
	if _quad == null:
		# A unit square in the x-z plane that the node's basis scales and turns. UV (0, 0) is the corner
		# at -x, -z: s grows with the s axis, t with the t axis.
		var arrays: Array = []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([
			Vector3(-1.0, 0.0, -1.0), Vector3(1.0, 0.0, -1.0), Vector3(1.0, 0.0, 1.0), Vector3(-1.0, 0.0, 1.0)])
		arrays[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP])
		arrays[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2(0.0, 0.0), Vector2(1.0, 0.0), Vector2(1.0, 1.0), Vector2(0.0, 1.0)])
		arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 0, 2, 3])
		_quad = ArrayMesh.new()
		_quad.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		_quad.custom_aabb = AABB(Vector3(-1.0, -0.1, -1.0), Vector3(2.0, 0.2, 2.0))


func _prepare_queries() -> void:
	if _sweep_query != null:
		_sweep_query.collision_mask = world_mask
		_overlap_query.collision_mask = world_mask
		_contact_query.collision_mask = world_mask
		_face_query.collision_mask = world_mask
		return
	var half: float = BOX_HALF_WIDTH_UNITS / UNITS_PER_METRE
	var thickness: float = (BOX_MAX_Z_UNITS - BOX_MIN_Z_UNITS) / UNITS_PER_METRE
	_box = BoxShape3D.new()
	_box.size = Vector3(2.0 * half, thickness, 2.0 * half)
	# The shape's own margin rounds the box; keep it at a millimetre.
	_box.margin = 0.001
	_probe_box = BoxShape3D.new()
	_probe_box.size = Vector3(2.0 * half - 2.0 * START_SOLID_SHRINK, thickness, 2.0 * half - 2.0 * START_SOLID_SHRINK)
	_probe_box.margin = 0.001
	_sweep_query = PhysicsShapeQueryParameters3D.new()
	_sweep_query.shape = _box
	_sweep_query.margin = 0.0
	_sweep_query.collision_mask = world_mask
	_overlap_query = PhysicsShapeQueryParameters3D.new()
	_overlap_query.shape = _probe_box
	_overlap_query.margin = 0.0
	_overlap_query.collision_mask = world_mask
	_contact_box = BoxShape3D.new()
	_contact_box.size = Vector3(2.0 * half - 2.0 * CONTACT_SHRINK, thickness, 2.0 * half - 2.0 * CONTACT_SHRINK)
	_contact_box.margin = 0.001
	_contact_query = PhysicsShapeQueryParameters3D.new()
	_contact_query.shape = _contact_box
	_contact_query.margin = CONTACT_MARGIN
	_contact_query.collision_mask = world_mask
	_face_query = PhysicsRayQueryParameters3D.new()
	_face_query.collision_mask = world_mask
