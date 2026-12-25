extends MeshInstance3D
## The port brightens unshaded lightmaps through scene depth because OmniLight3D cannot
## light them. Apply this only to the main world. The gun viewport uses the actual light.

const ByteOutput = preload("res://scripts/presentation/maps/map_byte_output.gd")

## The most shapes a light's shadow takes (the shader's array size).
const MAX_SHAPES := 4

static var _shaders: Dictionary = {}
var _shape_a := PackedVector3Array()
var _shape_b := PackedVector3Array()
var _shape_r := PackedFloat32Array()


static func create() -> MeshInstance3D:
	var made: MeshInstance3D = new()
	made.name = "MuzzleLightVolume"
	var sphere := SphereMesh.new()
	sphere.radius = 1.0
	sphere.height = 2.0
	sphere.radial_segments = 16
	sphere.rings = 8
	made.mesh = sphere
	var material := ShaderMaterial.new()
	material.shader = _shader()
	made.material_override = material
	made.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# Never culled by the sphere's own box: it is drawn from inside.
	made.extra_cull_margin = 16.0
	return made


## `radius` in metres; `strength` is the light's energy.
func apply(radius: float, light_color: Color, strength: float, floor_share: float, back_share: float = 1.0, behind_share: float = 1.0, cone_start: float = -0.7, cone_end: float = 0.3) -> void:
	scale = Vector3.ONE * maxf(radius, 0.01)
	var material := material_override as ShaderMaterial
	material.set_shader_parameter("back_share", clampf(back_share, 0.0, 1.0))
	material.set_shader_parameter("behind_share", clampf(behind_share, 0.0, 1.0))
	material.set_shader_parameter("cone_start", cone_start)
	material.set_shader_parameter("cone_end", maxf(cone_end, cone_start + 0.001))
	material.set_shader_parameter("light_radius", maxf(radius, 0.01))
	material.set_shader_parameter("light_color", Vector3(light_color.r, light_color.g, light_color.b))
	material.set_shader_parameter("strength", maxf(strength, 0.0))
	material.set_shader_parameter("floor_share", floor_share)


## `barrel` is a world direction (zero: omnidirectional); each shape is `[a, b, radius]`
## in world space, and only the first MAX_SHAPES are used.
func aim(barrel: Vector3, shapes: Array, shadow_strength: float) -> void:
	var material := material_override as ShaderMaterial
	material.set_shader_parameter("barrel_dir", barrel.normalized() if barrel.is_finite() and barrel.length() > 0.001 else Vector3.ZERO)
	var count := 0
	if shadow_strength > 0.0:
		if _shape_a.size() != MAX_SHAPES:
			_shape_a.resize(MAX_SHAPES)
			_shape_b.resize(MAX_SHAPES)
			_shape_r.resize(MAX_SHAPES)
		for shape: Variant in shapes:
			if count >= MAX_SHAPES:
				break
			if not shape is Array or (shape as Array).size() != 3:
				continue
			_shape_a[count] = (shape as Array)[0] as Vector3
			_shape_b[count] = (shape as Array)[1] as Vector3
			_shape_r[count] = maxf(float((shape as Array)[2]), 0.01)
			count += 1
		if count > 0:
			material.set_shader_parameter("shape_a", _shape_a)
			material.set_shader_parameter("shape_b", _shape_b)
			material.set_shader_parameter("shape_r", _shape_r)
	material.set_shader_parameter("shape_count", count)
	material.set_shader_parameter("shadow_strength", clampf(shadow_strength, 0.0, 1.0) if count > 0 else 0.0)


static func _shader() -> Shader:
	var key := str(ByteOutput.enabled)
	if _shaders.has(key):
		return _shaders[key]
	var shader := Shader.new()
	shader.code = """shader_type spatial;
render_mode unshaded, blend_add, cull_front, depth_test_disabled, depth_draw_never;
%s
uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;
uniform sampler2D screen_texture : hint_screen_texture, repeat_disable, filter_nearest;
uniform vec3 light_color = vec3(1.0, 0.8, 0.6);
uniform float light_radius = 8.0;
uniform float strength = 1.0;
uniform float floor_share = 0.25;
uniform float back_share = 1.0;
uniform float behind_share = 1.0;
uniform float edge_start = 0.06;
uniform float edge_end = 0.2;
uniform vec3 barrel_dir = vec3(0.0);
uniform float cone_start = -0.7;
uniform float cone_end = 0.3;
uniform vec3 shape_a[MAX_SHAPES_N];
uniform vec3 shape_b[MAX_SHAPES_N];
uniform float shape_r[MAX_SHAPES_N];
uniform int shape_count = 0;
uniform float shadow_strength = 0.0;

vec3 view_at(vec2 uv, mat4 inv_projection) {
	float d = texture(depth_texture, uv).x;
	vec4 v = inv_projection * vec4(uv * 2.0 - 1.0, d * 2.0 - 1.0, 1.0);
	return v.xyz / v.w;
}

// Distance between segments p1-q1 and p2-q2 (Ericson, Real-Time Collision Detection 5.1.9).
float segment_distance(vec3 p1, vec3 q1, vec3 p2, vec3 q2) {
	vec3 d1 = q1 - p1;
	vec3 d2 = q2 - p2;
	vec3 r = p1 - p2;
	float a = dot(d1, d1);
	float e = dot(d2, d2);
	float f = dot(d2, r);
	float s = 0.0;
	float t = 0.0;
	if (a <= 0.000001 && e <= 0.000001) {
		return length(r);
	}
	if (a <= 0.000001) {
		t = clamp(f / e, 0.0, 1.0);
	} else {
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
	}
	return length((p1 + d1 * s) - (p2 + d2 * t));
}

void fragment() {
	float depth = texture(depth_texture, SCREEN_UV).x;
	vec3 view = view_at(SCREEN_UV, INV_PROJECTION_MATRIX);
	vec3 light_view = (VIEW_MATRIX * MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	vec3 to_light = light_view - view;
	float distance_to = length(to_light);
	vec3 light_dir = to_light / max(distance_to, 0.001);
	float reach = clamp(1.0 - distance_to / light_radius, 0.0, 1.0);
	reach *= reach;
	// The normal from the depth buffer: per axis the smaller of the forward and backward step, so a
	// silhouette's depth jump is not read as a slope; where even that step is large the pixel is
	// on an edge and its facing fades to a neutral value.
	vec2 px = 1.0 / VIEWPORT_SIZE;
	vec3 vl = view_at(SCREEN_UV - vec2(px.x, 0.0), INV_PROJECTION_MATRIX);
	vec3 vr = view_at(SCREEN_UV + vec2(px.x, 0.0), INV_PROJECTION_MATRIX);
	vec3 vu = view_at(SCREEN_UV - vec2(0.0, px.y), INV_PROJECTION_MATRIX);
	vec3 vd = view_at(SCREEN_UV + vec2(0.0, px.y), INV_PROJECTION_MATRIX);
	vec3 dx = abs(view.z - vl.z) < abs(vr.z - view.z) ? view - vl : vr - view;
	vec3 dy = abs(view.z - vu.z) < abs(vd.z - view.z) ? view - vu : vd - view;
	vec3 normal = normalize(cross(dx, dy));
	if (dot(normal, view) > 0.0) {
		normal = -normal;
	}
	float jump = max(abs(dx.z), abs(dy.z)) / max(-view.z, 0.5);
	float edge = smoothstep(edge_start, edge_end, jump);
	// A soft knee: a low-poly body's facets differ by 0.2 to 0.5 of cosine, and a straight cosine shows
	// every one; from 0.6 up a face counts as fully turned to the light, at 0 and below it is turned away.
	float turned = smoothstep(0.0, 0.6, dot(normal, light_dir));
	turned = mix(turned, 0.5, edge);
	float facing = back_share + (1.0 - back_share) * turned;
	float sky = depth >= 0.99999 ? 0.0 : 1.0;
	// Along the barrel: full ahead of the muzzle plane, behind_share directly behind it.
	float ahead = 1.0;
	if (dot(barrel_dir, barrel_dir) > 0.25) {
		vec3 barrel_view = normalize((VIEW_MATRIX * vec4(barrel_dir, 0.0)).xyz);
		ahead = mix(behind_share, 1.0, smoothstep(cone_start, cone_end, dot(barrel_view, -light_dir)));
	}
	// The shooter's shapes between the light and this point; the covers multiply.
	float shadow = 1.0;
	if (shadow_strength > 0.0) {
		for (int i = 0; i < MAX_SHAPES_N; i++) {
			if (i >= shape_count) {
				break;
			}
			vec3 ca = (VIEW_MATRIX * vec4(shape_a[i], 1.0)).xyz;
			vec3 cb = (VIEW_MATRIX * vec4(shape_b[i], 1.0)).xyz;
			float rad = shape_r[i];
			float point_axis = segment_distance(view, view, ca, cb);
			float light_axis = segment_distance(light_view, light_view, ca, cb);
			float miss = segment_distance(view, light_view, ca, cb);
			float cover = 1.0 - smoothstep(rad * 0.75, rad * 1.25, miss);
			cover *= smoothstep(rad * 1.2, rad * 1.8, point_axis);
			cover *= smoothstep(rad * 0.9, rad * 1.5, light_axis);
			shadow *= 1.0 - shadow_strength * cover;
		}
	}
	vec3 added = light_color * strength * reach * facing * sky * ahead * shadow;
	vec3 under = texture(screen_texture, SCREEN_UV).rgb;
	// Only the DELTA is written, added to the frame: nothing already drawn is replaced (the screen
	// texture is the opaque pass alone, so a mix would wipe smoke, marks and flashes drawn before
	// this), and two volumes add. A blend adds on the stored bytes, which is the space
	// sg_byte_output writes in, so the delta goes through it like any colour.
	vec3 delta = under * added + added * floor_share;
	ALBEDO = %s;
}
""" % [ByteOutput.declarations(), "sg_byte_output(delta)" if ByteOutput.enabled else "delta"]
	shader.code = shader.code.replace("MAX_SHAPES_N", str(MAX_SHAPES))
	_shaders[key] = shader
	return shader
