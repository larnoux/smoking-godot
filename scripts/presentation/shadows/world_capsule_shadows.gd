# SPDX-License-Identifier: GPL-2.0-or-later
# The projected-mark rules in the shader below are derived from SG 1.1
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/renderer/tr_marks.c:256-445 (R_MarkFragments)
# and code/cgame/cg_marks.c:183-227 (CG_ImpactMark). Copyright 1999-2005 Id Software; 2000-2003
# Iron Claw; 2005-2012 Smokin' Guns. GNU GPL version 2 or later; without warranty.
extends Node
## Gives each world material a variant that projects `cg_shadows 1` blob marks (R_MarkFragments, per
## pixel) and can dim the lightmap under capsules. One instance per process: a second shares the globals.

const MapLightGrid = preload("res://scripts/adapters/maps/map_light_grid.gd")

const CASTER_GROUP := "player_shadow_caster"
## The same string as player_blob_shadow.gd's META_WHEN_HIDDEN; this script does not load the blob's.
const META_WHEN_HIDDEN: StringName = &"player_shadow_when_hidden"

## Every lightmapped pixel pays a fetch per live row, so the caps bound the worst frame (design, "Caps").
const MAX_CASTERS := 16
const MAX_MARKS := 24
## As the muzzle light (muzzle_flash.gd ENHANCED_MAX_SHAPES): torso and legs, head, gun arm, gun.
const MAX_CAPSULES := 4
const DATA_WIDTH := 2 + MAX_CAPSULES * 2
const DATA_HEIGHT := MAX_CASTERS + MAX_MARKS
## A player is lit 24 units above the feet; a caster carrying META_LIGHT_HEIGHT is read there instead.
const LIGHT_HEIGHT: float = 24.0 / 32.0
const META_LIGHT_HEIGHT: StringName = &"map_grid_light_height"
const MIN_STRENGTH := 0.02
## The original lights a model with no world grid with ambient equal to directed (tr_light.c:309-316).
const NO_GRID_STRENGTH := 0.5
## A sphere this far above the feet and this wide holds a standing player with their gun arm out.
const BODY_CENTRE_HEIGHT := 0.95
const BODY_RADIUS := 1.25
const PENUMBRA_MAX := 0.4
## tr_marks.c:306 and :309, in metres: 32 units above the plane and 20 below.
const MARK_ABOVE: float = 32.0 / 32.0
const MARK_BELOW: float = 20.0 / 32.0
## tr_marks.c:172 and :407.
const MARK_FACING := 0.5

const LIGHT_CACHE_SWEEP := 300  # refreshes between sweeps for casters that went away
const EMPTY_ANSWER: Array = []

const GLOBAL_DATA: StringName = &"sg_shadow_data"
const GLOBAL_COUNT: StringName = &"sg_shadow_count"
const GLOBAL_PARAMS: StringName = &"sg_shadow_params"
const GLOBAL_MARK_COUNT: StringName = &"sg_shadow_mark_count"
const GLOBAL_MARK_IMAGE: StringName = &"sg_shadow_mark_image"

## The map reader's template, to the character: without it or BLEND_SIGNATURE a shader is not world.
const FRAGMENT_HEAD := "void fragment(){"
const SIGNATURE := "void fragment(){ vec4 tex=texture(albedo_texture,UV); ALBEDO=tex.rgb*texture(lightmap_texture,UV2).rgb;"
## map_blend_stages.gd's terrain blend, to the character; a test holds the two files to one string.
const BLEND_SIGNATURE := "ALBEDO=mix(base,overlay,"
const ASSIGNMENT := "ALBEDO=tex.rgb*"
const LIGHTMAP_TERM := "texture(lightmap_texture,UV2).rgb"
const VERTEX_TERM := "vertex_light(COLOR.rgb)"
const LIGHTMAP_TAIL := "texture(lightmap_texture,UV2).rgb;"
const EXTERNAL_TAIL := "max(texture(lightmap_texture,UV2).rgb*2.0,vec3(0.25));"
const VERTEX_TAIL := "vertex_light(COLOR.rgb);"
const CONSTANT_TAIL := "constant_light;"
## map_byte_output.gd `fragment_tail()`: when present it must stay the last statement.
const BYTE_TAIL := "ALBEDO = sg_byte_output(ALBEDO);"
const MARK_STATEMENT := "if (sg_ok && sg_shadow_mark_count > 0) { ALBEDO *= sg_shadow_marks(sg_wp, sg_wn, sg_dx, sg_dy); }"

const KIND_LIGHTMAPPED := "lightmapped"
const KIND_EXTERNAL := "lightmapped_external"
const KIND_VERTEX := "vertex_lit"
const KIND_CONSTANT := "constant_lit"
const KIND_UNLIT := "unlit"
const SKIP_NOT_SHADER := "not_shader_material"
const SKIP_NO_SHADER := "shader_missing"
const SKIP_NOT_WORLD := "not_world_shader"
const SKIP_DISCARDED := "never_drawn"
const SKIP_UNRECOGNISED := "unrecognised"
const SKIP_VARIANT := "already_variant"

const DECLARATIONS := """
global uniform sampler2D sg_shadow_data : filter_nearest, repeat_disable;
global uniform int sg_shadow_count;
global uniform vec4 sg_shadow_params;
global uniform int sg_shadow_mark_count;
global uniform sampler2D sg_shadow_mark_image : source_color, filter_linear_mipmap, repeat_disable;
// Closest approach of segments p1-q1 and p2-q2 (Ericson 5.1.9): x the distance, y the
// parameter along p1-q1.
vec2 sg_shadow_seg(vec3 p1, vec3 q1, vec3 p2, vec3 q2) {
	vec3 d1 = q1 - p1;
	vec3 d2 = q2 - p2;
	vec3 r = p1 - p2;
	float a = dot(d1, d1);
	float e = dot(d2, d2);
	float f = dot(d2, r);
	float s = 0.0;
	float t = 0.0;
	float c = dot(d1, r);
	if (e <= 0.000001) {
		s = clamp(-c / a, 0.0, 1.0);
	} else {
		float b = dot(d1, d2);
		float denom = a * e - b * b;
		s = denom > 0.000001 ? clamp((b * f - c * e) / denom, 0.0, 1.0) : 0.0;
		t = (b * s + f) / e;
		if (t < 0.0) {
			t = 0.0;
			s = clamp(-c / a, 0.0, 1.0);
		} else if (t > 1.0) {
			t = 1.0;
			s = clamp((b - c) / a, 0.0, 1.0);
		}
	}
	return vec2(length((p1 + d1 * s) - (p2 + d2 * t)), s);
}
// How much of the directed light the casters take away at world point `wp` with world
// normal `wn`: 0 with nobody in the way. One caster's capsules take the largest cover
// (they are one body, not four occluders); casters take the smallest remaining light
// (one sun cannot be blocked twice).
float sg_shadow_cover(vec3 wp, vec3 wn) {
	float reach = sg_shadow_params.z;
	float left = 1.0;
	for (int i = 0; i < SG_MAX_CASTERS; i++) {
		if (i >= sg_shadow_count) {
			break;
		}
		vec4 centre = texelFetch(sg_shadow_data, ivec2(0, i), 0);
		vec3 dc = centre.xyz - wp;
		// The widest a penumbra gets is SG_PENUMBRA_MAX; nothing further off is touched.
		float far = reach + centre.w + SG_PENUMBRA_MAX;
		if (dot(dc, dc) > far * far) {
			continue;
		}
		vec4 light = texelFetch(sg_shadow_data, ivec2(1, i), 0);
		float nl = dot(wn, light.xyz);
		// Written so that a NaN normal fails it too.
		if (!(nl > 0.0) || !(light.w > 0.0)) {
			continue;
		}
		float along = dot(dc, light.xyz);
		if (along < -centre.w || along > reach + centre.w || length(dc - light.xyz * along) > centre.w + SG_PENUMBRA_MAX) {
			continue;
		}
		float cover = 0.0;
		for (int j = 0; j < SG_MAX_CAPSULES; j++) {
			vec4 a = texelFetch(sg_shadow_data, ivec2(2 + j * 2, i), 0);
			if (a.w <= 0.0) {
				break;
			}
			vec3 b = texelFetch(sg_shadow_data, ivec2(3 + j * 2, i), 0).xyz;
			vec2 h = sg_shadow_seg(wp, wp + light.xyz * reach, a.xyz, b);
			float t = h.y * reach;
			// The penumbra widens with the distance to the occluder: sharp at the feet.
			float w = 0.015 + 0.07 * t;
			float c = 1.0 - smoothstep(a.w - w, a.w + w, h.x);
			c *= 1.0 - smoothstep(sg_shadow_params.w, reach, t);
			cover = max(cover, c);
		}
		left = min(left, 1.0 - light.w * cover * smoothstep(0.0, 0.2, nl));
	}
	return clamp(1.0 - left, 0.0, 1.0);
}
// The lightmap term `lm` under `cover`. `scale` is what the surface multiplies its
// lightmap by before use, so the gate reads the same brightness on every kind. With no
// cover the term comes back untouched, to the bit.
vec3 sg_shadow_lit(vec3 lm, float cover, float scale) {
	if (!(cover > 0.0)) {
		return lm;
	}
	float gate = smoothstep(sg_shadow_params.x, sg_shadow_params.y, max(lm.r, max(lm.g, lm.b)) * scale);
	return lm * (1.0 - cover * gate);
}
// What the projected marks multiply the colour by at world point `wp` with world normal
// `wn`; `dx` and `dy` are the world position's screen derivatives, for the mip level.
// R_MarkFragments per pixel: inside the mark's square carried along its normal, between
// SG_MARK_ABOVE above its plane and SG_MARK_BELOW under it, on a face turned at least
// SG_MARK_FACING towards the normal; then the markShadow blend, one mark after another.
vec3 sg_shadow_marks(vec3 wp, vec3 wn, vec3 dx, vec3 dy) {
	vec3 keep = vec3(1.0);
	for (int i = 0; i < SG_MAX_MARKS; i++) {
		if (i >= sg_shadow_mark_count) {
			break;
		}
		int row = SG_MAX_CASTERS + i;
		vec4 centre = texelFetch(sg_shadow_data, ivec2(0, row), 0);
		vec3 d = wp - centre.xyz;
		// The square's corners are radius * sqrt(2) out, and the slab reaches SG_MARK_ABOVE.
		float far = centre.w * 1.4143 + SG_MARK_ABOVE;
		if (dot(d, d) > far * far) {
			continue;
		}
		vec4 plane = texelFetch(sg_shadow_data, ivec2(1, row), 0);
		float height = dot(d, plane.xyz);
		// Written so that a NaN normal fails the facing test too.
		if (height > SG_MARK_ABOVE || height < -SG_MARK_BELOW || !(dot(wn, plane.xyz) >= SG_MARK_FACING)) {
			continue;
		}
		vec3 s = texelFetch(sg_shadow_data, ivec2(2, row), 0).xyz;
		vec3 t = texelFetch(sg_shadow_data, ivec2(3, row), 0).xyz;
		float scale = 0.5 / centre.w;
		vec2 st = vec2(0.5) + vec2(dot(d, s), dot(d, t)) * scale;
		if (st.x < 0.0 || st.x > 1.0 || st.y < 0.0 || st.y > 1.0) {
			continue;
		}
		vec3 image = textureGrad(sg_shadow_mark_image, st, vec2(dot(dx, s), dot(dx, t)) * scale, vec2(dot(dy, s), dot(dy, t)) * scale).rgb;
		keep *= vec3(1.0) - image * plane.w;
	}
	return keep;
}
"""

## The reader's meshes are not asked for normals, and a derivative normal is the flat face.
const VARIANT_HEAD := """void fragment(){
	float sg_sh = 0.0;
	bool sg_ok = false;
	vec3 sg_wp = vec3(0.0);
	vec3 sg_wn = vec3(0.0);
	vec3 sg_dx = vec3(0.0);
	vec3 sg_dy = vec3(0.0);
	if (sg_shadow_count > 0 || sg_shadow_mark_count > 0) {
		vec3 sg_vx = dFdx(VERTEX);
		vec3 sg_vy = dFdy(VERTEX);
		vec3 sg_vn = cross(sg_vx, sg_vy);
		float sg_len = length(sg_vn);
		if (sg_len > 0.0) {
			sg_vn /= sg_len;
			if (dot(sg_vn, VERTEX) > 0.0) { sg_vn = -sg_vn; }
			sg_ok = true;
			sg_wp = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
			sg_wn = normalize((INV_VIEW_MATRIX * vec4(sg_vn, 0.0)).xyz);
			sg_dx = (INV_VIEW_MATRIX * vec4(sg_vx, 0.0)).xyz;
			sg_dy = (INV_VIEW_MATRIX * vec4(sg_vy, 0.0)).xyz;
			if (sg_shadow_count > 0) {
				sg_sh = sg_shadow_cover(sg_wp, sg_wn);
			}
		}
	}
"""

var light_grid: RefCounted = null:
	set(value):
		light_grid = value
		_light_cache.clear()
var cache_enabled: bool = true
## Towards the sun in Godot space. Zero: the grid's direction at each caster.
var sun_direction: Vector3 = Vector3.ZERO
var capsules_enabled: bool = true
var strength_scale: float = 1.0
## On the brightest lightmap channel; chosen on dm_canyon's baked shade (design, "The lightmap gate").
var gate_low: float = 0.27
var gate_high: float = 0.65
## Metres from the caster, fading out from `fade_start`.
var reach: float = 5.0
var fade_start: float = 2.75
## Metres from the camera; strength fades over the last quarter so nothing pops. 0 or less: no test.
var max_distance: float = 80.0
var keep_weak_casters: bool = false

var _records: Array[Dictionary] = []
var _variants: Dictionary = {}
var _seen: Dictionary = {}
var _skipped: Dictionary = {}
var _kinds: Dictionary = {}
var _texture: ImageTexture = null
var _placeholder: ImageTexture = null
var _mark_image: Texture2D = null
var _rows := PackedFloat32Array()
var _next := PackedFloat32Array()
var _caster_rows := 0
var _mark_rows := 0
var _holds_globals := false
var _count := 0
var _mark_count := 0
var _marks_frame := -1
var _members := 0
var _culled_view := 0
var _culled_distance := 0
var _culled_cap := 0
var _marks_given := 0
var _marks_culled_view := 0
var _marks_culled_distance := 0
var _marks_culled_cap := 0
var _params := Vector4.ZERO
## Caster id -> [origin, directed share, grid direction, refresh last used on]; MapLightGrid only.
var _light_cache: Dictionary = {}
var _light_refreshes: int = 0
var _light_samples: int = 0
var _casters: Array[Node3D] = []
var _lights: Array[Vector3] = []
var _strengths: Array[float] = []
var _order: Array[int] = []
var _chosen: Array[int] = []
var _distances: Array[float] = []

static var _global_users := 0


func _process(_delta: float) -> void:
	FrameProfiler.begin(&"shadows/capsules")
	refresh()
	FrameProfiler.end(&"shadows/capsules")


func _exit_tree() -> void:
	detach()


func attach(world_root: Node) -> int:
	if not is_instance_valid(world_root):
		return 0
	var converted := 0
	var meshes: Array[Node] = world_root.find_children("*", "MeshInstance3D", true, false)
	if world_root is MeshInstance3D:
		meshes.append(world_root)
	for node: Node in meshes:
		var instance := node as MeshInstance3D
		converted += _convert(instance.material_override)
		if instance.mesh == null:
			continue
		for surface: int in instance.mesh.get_surface_count():
			converted += _convert(instance.get_active_material(surface))
	return converted


func is_attached() -> bool:
	return not _records.is_empty()


## A material whose shader somebody else changed since is left as it is.
func detach() -> void:
	for record: Dictionary in _records:
		var material: ShaderMaterial = record["material"]
		if material.shader == record["variant"]:
			material.shader = record["original"] as Shader
	_records.clear()
	_variants.clear()
	_seen.clear()
	_skipped.clear()
	_kinds.clear()
	_light_cache.clear()
	_count = 0
	_mark_count = 0
	_marks_frame = -1
	_members = 0
	_rows = PackedFloat32Array()
	_next = PackedFloat32Array()
	_caster_rows = 0
	_mark_rows = 0
	if _holds_globals:
		_holds_globals = false
		_global_users -= 1
		if _global_users <= 0:
			_global_users = 0
			RenderingServer.global_shader_parameter_remove(GLOBAL_COUNT)
			RenderingServer.global_shader_parameter_remove(GLOBAL_MARK_COUNT)
			RenderingServer.global_shader_parameter_remove(GLOBAL_PARAMS)
			RenderingServer.global_shader_parameter_remove(GLOBAL_MARK_IMAGE)
			RenderingServer.global_shader_parameter_remove(GLOBAL_DATA)
	_texture = null
	_placeholder = null
	_mark_image = null


## `globals_registered` is this node's record: outside the editor the renderer will not list globals.
func diagnostics() -> Dictionary:
	return {
		"converted": _records.size(),
		"converted_by_kind": _kinds.duplicate(),
		"skipped": _skipped.duplicate(),
		"capsules_enabled": capsules_enabled,
		"casters": _count,
		"caster_group_members": _members,
		"light_samples": _light_samples,
		"light_cache_entries": _light_cache.size(),
		"culled": {"outside_view": _culled_view, "too_far": _culled_distance, "over_cap": _culled_cap},
		"max_casters": MAX_CASTERS,
		"marks": _mark_count,
		"marks_given": _marks_given,
		"marks_culled": {"outside_view": _marks_culled_view, "too_far": _marks_culled_distance, "over_cap": _marks_culled_cap},
		"max_marks": MAX_MARKS,
		"shader_variants": _variants.size(),
		"data_texture_size": Vector2i(DATA_WIDTH, DATA_HEIGHT) if _texture != null else Vector2i.ZERO,
		"globals_registered": _holds_globals,
		"global_users": _global_users,
	}


func packed_rows() -> PackedFloat32Array:
	return _rows


static func classify(code: String) -> String:
	if code.contains("sg_shadow_"):
		return SKIP_VARIANT
	var blend: bool = code.contains(BLEND_SIGNATURE)
	if not blend and not code.contains(SIGNATURE):
		return SKIP_NOT_WORLD
	if code.count(FRAGMENT_HEAD) != 1 or _fragment_end(code) < 0:
		return SKIP_UNRECOGNISED
	if blend:
		var statement: String = code.substr(code.find(BLEND_SIGNATURE)).get_slice(";", 0)
		return KIND_LIGHTMAPPED if statement.contains(LIGHTMAP_TERM) else KIND_UNLIT
	# Each later case overwrites the template's lightmap product, so the last assignment is the light.
	var last: String = code.substr(code.rfind(ASSIGNMENT) + ASSIGNMENT.length())
	var kind := KIND_UNLIT
	if last.begins_with(LIGHTMAP_TAIL):
		kind = KIND_LIGHTMAPPED
	elif last.begins_with(EXTERNAL_TAIL):
		kind = KIND_EXTERNAL
	elif last.begins_with(VERTEX_TAIL):
		kind = KIND_VERTEX
	elif last.begins_with(CONSTANT_TAIL):
		kind = KIND_CONSTANT
	# A surface its resolver hides ends in a bare `discard;`: nothing to shadow.
	if code.contains(";discard;"):
		return SKIP_DISCARDED
	if code.contains("ALBEDO+=texture(glow_texture_"):
		kind += "_glow"
	if code.contains("ALPHA=tex.a;"):
		kind += "_blend"
	return kind


static func takes_capsules(kind: String) -> bool:
	return kind.begins_with(KIND_LIGHTMAPPED) or kind.begins_with(KIND_VERTEX)


static func variant_code(code: String, kind: String) -> String:
	var marks_only: bool = kind.begins_with(KIND_CONSTANT) or kind.begins_with(KIND_UNLIT)
	if not marks_only and not takes_capsules(kind):
		return ""
	var end: int = _fragment_end(code)
	if end < 0:
		return ""
	# After every write to ALBEDO, glow included, and before the byte output, which must stay last.
	var at: int = end
	if code.substr(0, end).ends_with(BYTE_TAIL):
		at = end - BYTE_TAIL.length()
	var body: String = code.substr(0, at) + MARK_STATEMENT + code.substr(at)
	if not marks_only:
		var term := LIGHTMAP_TERM
		var scale := "1.0"
		if kind.begins_with(KIND_EXTERNAL):
			scale = "2.0"
		elif kind.begins_with(KIND_VERTEX):
			term = VERTEX_TERM
		# Substituted before the declarations go in, so only the fragment function's own uses change.
		body = body.replace(term, "sg_shadow_lit(%s,sg_sh,%s)" % [term, scale])
	var declarations: String = DECLARATIONS.replace("SG_MAX_CASTERS", str(MAX_CASTERS)) \
		.replace("SG_MAX_CAPSULES", str(MAX_CAPSULES)).replace("SG_MAX_MARKS", str(MAX_MARKS)) \
		.replace("SG_PENUMBRA_MAX", "%.3f" % PENUMBRA_MAX).replace("SG_MARK_ABOVE", "%.4f" % MARK_ABOVE) \
		.replace("SG_MARK_BELOW", "%.4f" % MARK_BELOW).replace("SG_MARK_FACING", "%.2f" % MARK_FACING)
	return body.replace(FRAGMENT_HEAD, declarations + VARIANT_HEAD)


static func _fragment_end(code: String) -> int:
	var start: int = code.find(FRAGMENT_HEAD)
	if start < 0:
		return -1
	var depth := 1
	var at: int = start + FRAGMENT_HEAD.length()
	while at < code.length():
		var character: String = code[at]
		if character == "{":
			depth += 1
		elif character == "}":
			depth -= 1
			if depth == 0:
				return at
		at += 1
	return -1


## In Godot metres; s and t are cg_marks.c axis[1] and axis[2] (design, "Marks"). Give them every
## frame: marks not given again by the frame after next are dropped.
func set_marks(rows: Array[Dictionary], image: Texture2D) -> int:
	_marks_given = rows.size()
	_marks_culled_view = 0
	_marks_culled_distance = 0
	_marks_culled_cap = 0
	_marks_frame = Engine.get_process_frames()
	if _records.is_empty():
		return 0
	if image != null and image != _mark_image:
		_mark_image = image
		RenderingServer.global_shader_parameter_set(GLOBAL_MARK_IMAGE, image.get_rid())
	if rows.is_empty() or _mark_image == null:
		_publish_mark_count(0)
		return 0
	var camera: Camera3D = get_viewport().get_camera_3d() if is_inside_tree() else null
	var frustum: Array[Plane] = camera.get_frustum() if camera != null else ([] as Array[Plane])
	var eye: Vector3 = camera.global_position if camera != null else Vector3.ZERO
	_order.clear()
	_distances.clear()
	_strengths.clear()
	for index: int in rows.size():
		var mark: Dictionary = rows[index]
		var centre: Vector3 = mark["centre"]
		var radius: float = float(mark["radius"])
		var strength: float = clampf(float(mark["strength"]), 0.0, 1.0)
		var distance := 0.0
		if camera != null:
			var bound: float = radius * 1.4143 + MARK_ABOVE
			if _outside(frustum, centre, bound):
				_marks_culled_view += 1
				continue
			distance = centre.distance_to(eye)
			strength *= _distance_fade(distance)
			if strength <= 0.0:
				_marks_culled_distance += 1
				continue
		if radius <= 0.0 or strength <= 0.0 or not centre.is_finite():
			continue
		_order.append(index)
		_distances.append(distance)
		_strengths.append(strength)
	_nearest(_order.size(), MAX_MARKS)
	_marks_culled_cap = _order.size() - _chosen.size()
	var first: int = MAX_CASTERS * DATA_WIDTH * 4
	var row := 0
	for pick: int in _chosen:
		var mark: Dictionary = rows[_order[pick]]
		var base: int = first + row * DATA_WIDTH * 4
		_put(base, mark["centre"] as Vector3, float(mark["radius"]))
		_put(base + 4, (mark["normal"] as Vector3).normalized(), _strengths[pick])
		_put(base + 8, mark["s_axis"] as Vector3, 0.0)
		_put(base + 12, mark["t_axis"] as Vector3, 0.0)
		row += 1
	for stale: int in range(row, _mark_rows):
		for slot: int in 16:
			_next[first + stale * DATA_WIDTH * 4 + slot] = 0.0
	_mark_rows = row
	_commit_rows()
	_publish_mark_count(row)
	return row


func refresh() -> void:
	if _records.is_empty() or not is_inside_tree():
		return
	if _mark_count > 0 and Engine.get_process_frames() - _marks_frame > 2:
		_publish_mark_count(0)
	_culled_view = 0
	_culled_distance = 0
	_culled_cap = 0
	_light_samples = 0
	if not capsules_enabled:
		_members = 0
		_clear_casters()
		return
	var members: Array[Node] = get_tree().get_nodes_in_group(CASTER_GROUP)
	_members = members.size()
	var has_sun: bool = sun_direction.length_squared() > 0.000001
	var has_grid: bool = light_grid != null and light_grid.has_method("sample") \
		and (not light_grid.has_method("is_valid") or bool(light_grid.call("is_valid")))
	if members.is_empty() or (not has_sun and not has_grid) or (strength_scale <= 0.0 and not keep_weak_casters):
		_clear_casters()
		return
	var use_cache: bool = cache_enabled and has_grid and light_grid is MapLightGrid
	_light_refreshes += 1
	if use_cache and _light_refreshes % LIGHT_CACHE_SWEEP == 0:
		_sweep_light_cache()
	var camera: Camera3D = get_viewport().get_camera_3d()
	var frustum: Array[Plane] = camera.get_frustum() if camera != null else ([] as Array[Plane])
	var eye: Vector3 = camera.global_position if camera != null else Vector3.ZERO
	_casters.clear()
	_lights.clear()
	_strengths.clear()
	_distances.clear()
	for member: Node in members:
		# A freed member compares equal to null and casting it would raise.
		if not is_instance_valid(member) or not (member is Node3D):
			continue
		var caster := member as Node3D
		if not caster.is_inside_tree():
			continue
		# A hidden body that still stands in the world casts: the presenter poses it.
		if not caster.is_visible_in_tree() and not bool(caster.get_meta(META_WHEN_HIDDEN, false)):
			continue
		if not caster.has_method("body_shapes"):
			continue
		var feet: Vector3 = caster.global_position
		var distance := 0.0
		var fade := 1.0
		if camera != null:
			distance = feet.distance_to(eye)
			fade = _distance_fade(distance)
			if fade <= 0.0:
				_culled_distance += 1
				continue
		var direction: Vector3 = sun_direction
		var strength: float = NO_GRID_STRENGTH
		if has_grid:
			var origin: Vector3 = feet + Vector3.UP * float(caster.get_meta(META_LIGHT_HEIGHT, LIGHT_HEIGHT))
			var kept: Array = _light_cache.get(caster.get_instance_id(), EMPTY_ANSWER) if use_cache else EMPTY_ANSWER
			var grid_direction: Vector3
			if not kept.is_empty() and origin == kept[0]:
				strength = kept[1]
				grid_direction = kept[2]
				kept[3] = _light_refreshes
			else:
				var light: Dictionary = light_grid.call("sample", origin)
				_light_samples += 1
				var ambient: float = _luminance(light["ambient"] as Color)
				var directed: float = _luminance(light["directed"] as Color)
				strength = directed / (ambient + directed) if ambient + directed > 0.0 else 0.0
				grid_direction = light["direction"] as Vector3
				if use_cache:
					_light_cache[caster.get_instance_id()] = [origin, strength, grid_direction, _light_refreshes]
			if not has_sun:
				direction = grid_direction
		if direction.length_squared() < 0.000001:
			continue
		direction = direction.normalized()
		if camera != null:
			var middle: Vector3 = feet + Vector3.UP * BODY_CENTRE_HEIGHT - direction * (reach * 0.5)
			if _outside(frustum, middle, reach * 0.5 + BODY_RADIUS + PENUMBRA_MAX):
				_culled_view += 1
				continue
		strength = clampf(strength * strength_scale * fade, 0.0, 1.0)
		if strength < MIN_STRENGTH and not keep_weak_casters:
			continue
		_casters.append(caster)
		_lights.append(direction)
		_strengths.append(strength)
		_distances.append(distance)
	_nearest(_casters.size(), MAX_CASTERS)
	_culled_cap = _casters.size() - _chosen.size()
	var row := 0
	for index: int in _chosen:
		if _pack_row(_next, row, _casters[index], _lights[index], _strengths[index]):
			row += 1
	_casters.clear()
	for stale: int in range(row, _caster_rows):
		for slot: int in DATA_WIDTH * 4:
			_next[stale * DATA_WIDTH * 4 + slot] = 0.0
	_caster_rows = row
	_commit_rows()
	var params := Vector4(gate_low, gate_high, reach, fade_start)
	if params != _params:
		_params = params
		RenderingServer.global_shader_parameter_set(GLOBAL_PARAMS, params)
	_publish_count(row)


func _sweep_light_cache() -> void:
	for id: int in _light_cache.keys():
		if _light_refreshes - int((_light_cache[id] as Array)[3]) >= LIGHT_CACHE_SWEEP:
			_light_cache.erase(id)


func _distance_fade(distance: float) -> float:
	if max_distance <= 0.0:
		return 1.0
	return clampf((max_distance - distance) / (max_distance * 0.25), 0.0, 1.0)


## The frustum's plane normals point out of the view.
static func _outside(frustum: Array[Plane], centre: Vector3, radius: float) -> bool:
	for plane: Plane in frustum:
		if plane.distance_to(centre) > radius:
			return true
	return false


func _clear_casters() -> void:
	if _caster_rows > 0:
		for slot: int in _caster_rows * DATA_WIDTH * 4:
			_next[slot] = 0.0
		_caster_rows = 0
		_commit_rows()
	_publish_count(0)


func _nearest(count: int, limit: int) -> void:
	_chosen.clear()
	for index: int in count:
		_chosen.append(index)
	if count > limit:
		_chosen.sort_custom(func(a: int, b: int) -> bool: return _distances[a] < _distances[b])
		_chosen.resize(limit)


func _commit_rows() -> void:
	if _next == _rows:
		return
	_rows = _next.duplicate()
	var image: Image = Image.create_from_data(DATA_WIDTH, DATA_HEIGHT, false, Image.FORMAT_RGBAF, _rows.to_byte_array())
	_texture.update(image)


func _put(at: int, xyz: Vector3, w: float) -> void:
	_next[at] = xyz.x
	_next[at + 1] = xyz.y
	_next[at + 2] = xyz.z
	_next[at + 3] = w


func _pack_row(rows: PackedFloat32Array, row: int, caster: Node3D, light: Vector3, strength: float) -> bool:
	if not caster.has_method("body_shapes"):
		return false
	var answer: Variant = caster.call("body_shapes", true)
	if not (answer is Array):
		return false
	var shapes: Array = answer
	var base: int = row * DATA_WIDTH * 4
	var low := Vector3.INF
	var high := -Vector3.INF
	var used := 0
	for raw: Variant in shapes:
		if used >= MAX_CAPSULES:
			break
		if not (raw is Array) or (raw as Array).size() < 3:
			continue
		var shape: Array = raw
		var a: Vector3 = shape[0]
		var b: Vector3 = shape[1]
		var radius: float = float(shape[2])
		if radius <= 0.0 or not a.is_finite() or not b.is_finite():
			continue
		var at: int = base + (2 + used * 2) * 4
		rows[at] = a.x
		rows[at + 1] = a.y
		rows[at + 2] = a.z
		rows[at + 3] = radius
		rows[at + 4] = b.x
		rows[at + 5] = b.y
		rows[at + 6] = b.z
		low = low.min(a - Vector3.ONE * radius).min(b - Vector3.ONE * radius)
		high = high.max(a + Vector3.ONE * radius).max(b + Vector3.ONE * radius)
		used += 1
	if used == 0:
		# Capsule slots are written in order, so nothing of this row has been touched.
		return false
	for slot: int in range(used, MAX_CAPSULES):
		for part: int in 8:
			rows[base + (2 + slot * 2) * 4 + part] = 0.0
	var centre: Vector3 = (low + high) * 0.5
	rows[base] = centre.x
	rows[base + 1] = centre.y
	rows[base + 2] = centre.z
	rows[base + 3] = (high - low).length() * 0.5
	rows[base + 4] = light.x
	rows[base + 5] = light.y
	rows[base + 6] = light.z
	rows[base + 7] = strength
	return true


func _publish_count(count: int) -> void:
	if count == _count:
		return
	_count = count
	RenderingServer.global_shader_parameter_set(GLOBAL_COUNT, count)


func _publish_mark_count(count: int) -> void:
	if count == _mark_count:
		return
	_mark_count = count
	RenderingServer.global_shader_parameter_set(GLOBAL_MARK_COUNT, count)


func _luminance(colour: Color) -> float:
	return 0.299 * colour.r + 0.587 * colour.g + 0.114 * colour.b


func _convert(material: Material) -> int:
	if material == null or _seen.has(material.get_instance_id()):
		return 0
	_seen[material.get_instance_id()] = true
	if not (material is ShaderMaterial):
		return _skip(SKIP_NOT_SHADER)
	var shader_material := material as ShaderMaterial
	var original: Shader = shader_material.shader
	if original == null:
		return _skip(SKIP_NO_SHADER)
	var code: String = original.code
	var kind: String = classify(code)
	if not _variants.has(code):
		var text: String = variant_code(code, kind)
		if text.is_empty():
			return _skip(kind)
		# The parameters must exist before a shader naming them is compiled.
		_register_globals()
		var variant := Shader.new()
		variant.code = text
		_variants[code] = variant
	_records.append({"material": shader_material, "original": original, "variant": _variants[code], "kind": kind})
	_kinds[kind] = int(_kinds.get(kind, 0)) + 1
	shader_material.shader = _variants[code] as Shader
	return 1


func _skip(reason: String) -> int:
	_skipped[reason] = int(_skipped.get(reason, 0)) + 1
	return 0


func _register_globals() -> void:
	if _holds_globals:
		return
	_holds_globals = true
	var blank: Image = Image.create_empty(DATA_WIDTH, DATA_HEIGHT, false, Image.FORMAT_RGBAF)
	_rows.resize(DATA_WIDTH * DATA_HEIGHT * 4)
	_rows.fill(0.0)
	_next = _rows.duplicate()
	_caster_rows = 0
	_mark_rows = 0
	_texture = ImageTexture.create_from_image(blank)
	# Until a mark image is given: one black texel, which darkens nothing.
	var black: Image = Image.create_empty(1, 1, false, Image.FORMAT_RGB8)
	_placeholder = ImageTexture.create_from_image(black)
	_mark_image = null
	_params = Vector4(gate_low, gate_high, reach, fade_start)
	if _global_users == 0:
		RenderingServer.global_shader_parameter_add(GLOBAL_DATA, RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, _texture.get_rid())
		RenderingServer.global_shader_parameter_add(GLOBAL_MARK_IMAGE, RenderingServer.GLOBAL_VAR_TYPE_SAMPLER2D, _placeholder.get_rid())
		RenderingServer.global_shader_parameter_add(GLOBAL_COUNT, RenderingServer.GLOBAL_VAR_TYPE_INT, 0)
		RenderingServer.global_shader_parameter_add(GLOBAL_MARK_COUNT, RenderingServer.GLOBAL_VAR_TYPE_INT, 0)
		RenderingServer.global_shader_parameter_add(GLOBAL_PARAMS, RenderingServer.GLOBAL_VAR_TYPE_VEC4, _params)
	else:
		RenderingServer.global_shader_parameter_set(GLOBAL_DATA, _texture.get_rid())
		RenderingServer.global_shader_parameter_set(GLOBAL_MARK_IMAGE, _placeholder.get_rid())
		RenderingServer.global_shader_parameter_set(GLOBAL_COUNT, 0)
		RenderingServer.global_shader_parameter_set(GLOBAL_MARK_COUNT, 0)
		RenderingServer.global_shader_parameter_set(GLOBAL_PARAMS, _params)
	_global_users += 1
