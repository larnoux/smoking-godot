extends Node
## The port blurs only the near gun during iron_sight_blend(). Compatibility needs a
## depth, gather and composite pass. Disable all three at the hip.

## Visual layer 20, unused by the registered view; the gun camera's cull mask drops the
## bit while the quad exists.
const PRIVATE_LAYER_BIT := 19
## The thin-lens constant: CoC = aperture * (1/depth - 1/focus) * COC_METRES, clamped to
## 0..1, so an aperture of 1 reaches full blur at a dioptre gap of 1/COC_METRES.
const COC_METRES := 0.5
const REFERENCE_HEIGHT := 720.0
## A scattered disc is never resolved by fewer than this many taps.
const MIN_TAPS_PER_DISC := 3.0

var enabled := true
## Pixels of a REFERENCE_HEIGHT frame; scaled by the real height.
var max_radius_px := 3.0
## Blur is zero at and beyond it. <= 0 is the depth of the record's front sight.
var focus_distance_m := 0.0
var aperture := 1.0
## Exponent on the normalised CoC (clamped to 0.25..8). Above 1 the mid-distance parts stay
## near sharp and the blur ramps up only close to the eye. 1 is the plain thin-lens CoC.
var progression := 1.0
## Relative to the gun viewport.
var resolution_scale := 0.5
## Full by default, or a thin front blade loses its CoC-0 texels and softens.
var coc_resolution_scale := 1.0
var taps := 48
## 0..1. 0 is physical partial occlusion: the blurred rear notch veils the front blade. 1
## draws in-focus gun texels as shipped, as an eye focused on the front sight reads it.
## World texels are never protected.
var focus_protection := 1.0
var fill_behind := true
## Full-resolution pixels by which a neighbour's radius must be smaller to count fully as
## a part behind; less votes in proportion.
var behind_margin_px := 0.5
## Negative controls for the capture driver: premultiply the gun texture and near layer
## again, and give every gun pixel the full CoC.
var control_straight_alpha := false
var control_no_focus := false

var _view: Node3D
var _gun_viewport: SubViewport
var _gun_camera: Camera3D
var _display: TextureRect
var _original_material: Material
var _original_cull_mask := 0
var _cull_mask_changed := false

var _depth_viewport: SubViewport
var _depth_camera: Camera3D
var _coc_quad: MeshInstance3D
var _coc_material: ShaderMaterial
var _blur_viewport: SubViewport
var _blur_rect: ColorRect
var _blur_material: ShaderMaterial
var _composite_material: ShaderMaterial
var _last_focus := 0.0
var _last_radius := 0.0


## 0..1, exactly 0 at and beyond focus. Must match COC_SHADER's `coc_of`.
static func circle_of_confusion(depth_m: float, focus_m: float, aperture_value: float, progression_value := 1.0) -> float:
	if not is_finite(depth_m) or depth_m <= 0.0 or focus_m <= 0.0 or depth_m >= focus_m:
		return 0.0
	var coc := clampf(aperture_value * (1.0 / depth_m - 1.0 / focus_m) * COC_METRES, 0.0, 1.0)
	var exponent := clampf(progression_value, 0.25, 8.0)
	return coc if exponent == 1.0 or coc <= 0.0 else pow(coc, exponent)


func attach(view: Node3D) -> bool:
	if is_instance_valid(_view):
		detach()
	if not is_instance_valid(view):
		return false
	var gun_viewport := view.get_node_or_null("RegisteredWeaponViewport") as SubViewport
	var display := view.get_node_or_null("RegisteredWeaponOverlay/RegisteredWeaponImage") as TextureRect
	if gun_viewport == null or display == null:
		return false
	var gun_camera: Camera3D = null
	for child: Node in gun_viewport.get_children():
		if child is Camera3D:
			gun_camera = child as Camera3D
			break
	if gun_camera == null:
		return false
	_view = view
	_gun_viewport = gun_viewport
	_gun_camera = gun_camera
	_display = display
	_original_material = display.material
	if get_parent() == null:
		view.add_child(self)
	set_process(true)
	return true


func detach() -> void:
	if is_instance_valid(_display):
		_display.material = _original_material
	if _cull_mask_changed and is_instance_valid(_gun_camera):
		_gun_camera.cull_mask = _original_cull_mask
	_cull_mask_changed = false
	for node: Node in [_blur_viewport, _depth_viewport]:
		if is_instance_valid(node):
			node.get_parent().remove_child(node)
			node.free()
	_depth_viewport = null
	_depth_camera = null
	_coc_quad = null
	_blur_viewport = null
	_blur_rect = null
	_coc_material = null
	_blur_material = null
	_composite_material = null
	_view = null
	_gun_viewport = null
	_gun_camera = null
	_display = null
	_original_material = null


func is_attached() -> bool:
	return is_instance_valid(_view)


func strength() -> float:
	if not enabled or not is_instance_valid(_view):
		return 0.0
	var blend := float(_view.call("iron_sight_blend"))
	return clampf(blend, 0.0, 1.0) if is_finite(blend) else 0.0


func is_idle() -> bool:
	return strength() <= 0.0


## Empty until the first non-zero strength.
func owned_viewports() -> Array[SubViewport]:
	var result: Array[SubViewport] = []
	for viewport: SubViewport in [_depth_viewport, _blur_viewport]:
		if is_instance_valid(viewport):
			result.append(viewport)
	return result


## Metres in the gun camera's space.
func resolved_focus_m() -> float:
	if focus_distance_m > 0.0:
		return focus_distance_m
	var auto := _front_sight_depth()
	return auto if auto > 0.0 else 1.0


## Pixels of the gun viewport at the current strength.
func radius_px() -> float:
	if not is_instance_valid(_gun_viewport):
		return 0.0
	return max_radius_px * float(_gun_viewport.size.y) / REFERENCE_HEIGHT * strength()


## The CoC pass's last frame (R = coc*covered, G = covered, B = depth / 4 m), or null.
func coc_image() -> Image:
	return _depth_viewport.get_texture().get_image() if is_instance_valid(_depth_viewport) else null


func near_layer_image() -> Image:
	return _blur_viewport.get_texture().get_image() if is_instance_valid(_blur_viewport) else null


func _process(_delta: float) -> void:
	if not is_instance_valid(_view):
		return
	var value := strength()
	if value <= 0.0:
		_go_idle()
		return
	_ensure_passes()
	_sync_passes(value)


func _go_idle() -> void:
	if is_instance_valid(_display) and _display.material != _original_material:
		_display.material = _original_material
	for viewport: SubViewport in owned_viewports():
		if viewport.render_target_update_mode != SubViewport.UPDATE_DISABLED:
			viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED


func _ensure_passes() -> void:
	if is_instance_valid(_depth_viewport):
		return
	_depth_viewport = SubViewport.new()
	_depth_viewport.name = "SightBlurDepthViewport"
	_depth_viewport.world_3d = _gun_viewport.world_3d
	_depth_viewport.transparent_bg = true
	_depth_viewport.msaa_3d = Viewport.MSAA_DISABLED
	_depth_viewport.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
	_depth_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_depth_viewport)
	_depth_camera = Camera3D.new()
	_depth_camera.name = "SightBlurDepthCamera"
	_depth_camera.current = true
	_depth_viewport.add_child(_depth_camera)
	_coc_quad = MeshInstance3D.new()
	_coc_quad.name = "SightBlurCocQuad"
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	_coc_quad.mesh = quad
	_coc_quad.layers = 1 << PRIVATE_LAYER_BIT
	_coc_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_coc_quad.custom_aabb = AABB(Vector3(-1.0e4, -1.0e4, -1.0e4), Vector3(2.0e4, 2.0e4, 2.0e4))
	_coc_quad.position = Vector3(0.0, 0.0, -1.0)
	_coc_material = ShaderMaterial.new()
	_coc_material.shader = _shader(COC_SHADER)
	_coc_quad.material_override = _coc_material
	_depth_camera.add_child(_coc_quad)
	_original_cull_mask = _gun_camera.cull_mask
	_gun_camera.cull_mask = _original_cull_mask & ~(1 << PRIVATE_LAYER_BIT)
	_cull_mask_changed = true
	_depth_camera.cull_mask = 0xFFFFF

	_blur_viewport = SubViewport.new()
	_blur_viewport.name = "SightBlurNearViewport"
	_blur_viewport.disable_3d = true
	_blur_viewport.transparent_bg = true
	_blur_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_blur_viewport)
	_blur_rect = ColorRect.new()
	_blur_rect.name = "SightBlurGather"
	_blur_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_blur_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_blur_material = ShaderMaterial.new()
	_blur_material.shader = _shader(GATHER_SHADER)
	_blur_rect.material = _blur_material
	_blur_viewport.add_child(_blur_rect)

	_composite_material = ShaderMaterial.new()
	_composite_material.shader = _shader(COMPOSITE_SHADER)


func _sync_passes(value: float) -> void:
	var full := _gun_viewport.size
	if full.x <= 0 or full.y <= 0:
		return
	var scale := clampf(resolution_scale, 0.1, 1.0)
	var low := Vector2i(maxi(1, roundi(full.x * scale)), maxi(1, roundi(full.y * scale)))
	var coc_scale := clampf(coc_resolution_scale, 0.1, 1.0)
	var coc_size := Vector2i(maxi(1, roundi(full.x * coc_scale)), maxi(1, roundi(full.y * coc_scale)))
	if _depth_viewport.size != coc_size:
		_depth_viewport.size = coc_size
	# The gather rect's anchors follow the viewport's size; sizing it by hand fights them.
	if _blur_viewport.size != low:
		_blur_viewport.size = low
	_depth_camera.global_transform = _gun_camera.global_transform
	_depth_camera.projection = _gun_camera.projection
	_depth_camera.fov = _gun_camera.fov
	_depth_camera.size = _gun_camera.size
	_depth_camera.frustum_offset = _gun_camera.frustum_offset
	_depth_camera.keep_aspect = _gun_camera.keep_aspect
	_depth_camera.h_offset = _gun_camera.h_offset
	_depth_camera.v_offset = _gun_camera.v_offset
	_depth_camera.near = _gun_camera.near
	_depth_camera.far = _gun_camera.far
	# The quad must sit inside the frustum so it is not culled before its vertex
	# shader can pin it to the screen.
	_coc_quad.position = Vector3(0.0, 0.0, -(_gun_camera.near + _gun_camera.far) * 0.5)
	_last_focus = resolved_focus_m()
	_last_radius = radius_px()
	_coc_material.set_shader_parameter("near_m", _gun_camera.near)
	_coc_material.set_shader_parameter("far_m", _gun_camera.far)
	_coc_material.set_shader_parameter("focus_m", _last_focus)
	_coc_material.set_shader_parameter("aperture", aperture)
	_coc_material.set_shader_parameter("progression", clampf(progression, 0.25, 8.0))
	_coc_material.set_shader_parameter("coc_metres", COC_METRES)
	_coc_material.set_shader_parameter("ignore_depth", control_no_focus)
	var tap_count := clampi(taps, 4, 256)
	var fades := _fade_band(_last_radius, scale, tap_count)
	_blur_material.set_shader_parameter("gun_texture", _gun_viewport.get_texture())
	_blur_material.set_shader_parameter("coc_texture", _depth_viewport.get_texture())
	_blur_material.set_shader_parameter("gun_size", Vector2(full))
	_blur_material.set_shader_parameter("radius_px", _last_radius)
	_blur_material.set_shader_parameter("tap_count", tap_count)
	_blur_material.set_shader_parameter("min_disc_px", _min_disc_px(_last_radius, tap_count))
	_blur_material.set_shader_parameter("fade_lo_px", fades.x)
	_blur_material.set_shader_parameter("fade_hi_px", fades.y)
	_blur_material.set_shader_parameter("straight_source", control_straight_alpha)
	_composite_material.set_shader_parameter("near_texture", _blur_viewport.get_texture())
	_composite_material.set_shader_parameter("coc_texture", _depth_viewport.get_texture())
	_composite_material.set_shader_parameter("radius_px", _last_radius)
	_composite_material.set_shader_parameter("straight_near", control_straight_alpha)
	_composite_material.set_shader_parameter("focus_protection", 0.0 if control_no_focus else clampf(focus_protection, 0.0, 1.0))
	_composite_material.set_shader_parameter("fade_lo_px", fades.x)
	_composite_material.set_shader_parameter("fade_hi_px", fades.y)
	_composite_material.set_shader_parameter("fill_behind", fill_behind)
	_composite_material.set_shader_parameter("behind_margin_px", maxf(behind_margin_px, 0.01))
	for viewport: SubViewport in owned_viewports():
		if viewport.render_target_update_mode != SubViewport.UPDATE_ALWAYS:
			viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	if _display.material != _composite_material:
		_display.material = _composite_material


## The smallest disc that holds MIN_TAPS_PER_DISC of the pattern's taps.
static func _min_disc_px(radius: float, tap_count: int) -> float:
	return radius * sqrt(MIN_TAPS_PER_DISC / float(maxi(tap_count, 1)))


## Full-resolution pixels: below `x` a texel is fully sharp, above `y` fully blurred. `y` is
## at least one blur-pass texel and the smallest resolved disc, so a texel is never handed
## to a blur the passes cannot draw.
static func _fade_band(radius: float, scale: float, tap_count: int) -> Vector2:
	var hi := maxf(_min_disc_px(radius, tap_count), 1.0 / clampf(scale, 0.1, 1.0))
	return Vector2(hi * 0.4, hi)


func _front_sight_depth() -> float:
	if not is_instance_valid(_view):
		return 0.0
	var pose: Variant = _view.get("_iron_sight")
	if not (pose is Object):
		return 0.0
	var record: Variant = (pose as Object).get("record")
	if not (record is Dictionary) or not (record as Dictionary).has("front_sight"):
		return 0.0
	var raw: Variant = (record as Dictionary)["front_sight"]
	if not (raw is Array) or (raw as Array).size() != 3:
		return 0.0
	var point := Vector3(float(raw[0]), float(raw[1]), float(raw[2]))
	var at := _view.call("iron_sight_view_point", point) as Vector3
	return -at.z if at.is_finite() and at.z < 0.0 else 0.0


static var _shaders: Dictionary = {}


static func _shader(code: String) -> Shader:
	if not _shaders.has(code):
		var shader := Shader.new()
		shader.code = code
		_shaders[code] = shader
	return _shaders[code] as Shader


## Writes data: this renderer stores an unshaded ALBEDO into the 8-bit target unchanged,
## so no encoding step is applied.
const COC_SHADER := "shader_type spatial;
render_mode unshaded, cull_disabled, depth_test_disabled, depth_draw_never, fog_disabled, shadows_disabled, ambient_light_disabled;
uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;
uniform float focus_m = 1.0;
uniform float aperture = 1.0;
uniform float coc_metres = 0.5;
uniform float progression = 1.0;
uniform bool ignore_depth = false;
uniform float probe_constant = -1.0;
uniform bool probe_raw = false;
uniform bool probe_inverse = false;
uniform float near_m = 0.05;
uniform float far_m = 20.0;
uniform bool prelinearise = false;

float coc_of(float depth, float focus, float ap) {
	if (depth <= 0.0 || focus <= 0.0 || depth >= focus) return 0.0;
	float coc = clamp(ap * (1.0 / depth - 1.0 / focus) * coc_metres, 0.0, 1.0);
	// Skipped at 1, so the default is the plain thin-lens CoC bit for bit.
	return (progression == 1.0 || coc <= 0.0) ? coc : pow(coc, progression);
}

vec3 srgb_to_linear(vec3 c) {
	return mix(pow((c + vec3(0.055)) * (1.0 / 1.055), vec3(2.4)), c * (1.0 / 12.92), lessThan(c, vec3(0.04045)));
}

void vertex() {
	POSITION = vec4(VERTEX.xy, 0.0, 1.0);
}

void fragment() {
	// Measured on this renderer (capture_sight_blur.gd --probe): the depth buffer is
	// reversed, 1 at the near plane and 0 at the far plane and on empty pixels.
	float raw = texture(depth_texture, SCREEN_UV).r;
	float depth = near_m * far_m / (raw * (far_m - near_m) + near_m);
	// The same point through the shader's own inverse projection, for the probe.
	vec4 view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, raw, 1.0);
	float inverse_depth = -view.z / view.w;
	float covered = raw > 0.0 ? 1.0 : 0.0;
	float coc = ignore_depth ? 1.0 : coc_of(depth, focus_m, aperture);
	vec3 data = vec3(coc * covered, covered, clamp((probe_inverse ? inverse_depth : depth) / 4.0, 0.0, 1.0));
	if (probe_constant >= 0.0) data = vec3(probe_constant);
	if (probe_raw) data = vec3(raw, fract(raw * 256.0), fract(raw * 65536.0));
	ALBEDO = prelinearise ? srgb_to_linear(data) : data;
	ALPHA = 1.0;
}
"

## The near-field layer, premultiplied, stored as it is (blend_disabled).
const GATHER_SHADER := "shader_type canvas_item;
render_mode blend_disabled;
uniform sampler2D gun_texture : filter_linear, repeat_disable;
uniform sampler2D coc_texture : filter_linear, repeat_disable;
uniform vec2 gun_size = vec2(1280.0, 720.0);
uniform float radius_px = 0.0;
uniform int tap_count = 48;
uniform float min_disc_px = 1.0;
uniform float fade_lo_px = 1.0;
uniform float fade_hi_px = 2.0;
uniform bool straight_source = false;

// Plain filtered CoC: an empty texel has no colour to scatter, so the composite's edge
// repair (below) is not needed here and would cost nine fetches per tap.
float coc_at(vec2 uv) {
	vec2 c = texture(coc_texture, uv).rg;
	return c.g > 0.002 ? clamp(c.r / c.g, 0.0, 1.0) : 0.0;
}

void fragment() {
	vec4 sum = vec4(0.0);
	if (radius_px > 0.5) {
		float n = float(tap_count);
		for (int i = 0; i < tap_count; i++) {
			float t = (float(i) + 0.5) / n;
			float distance_px = radius_px * sqrt(t);
			float angle = float(i) * 2.39996323;
			vec2 offset = distance_px * vec2(cos(angle), sin(angle));
			vec2 at = UV + offset / gun_size;
			float r = coc_at(at) * radius_px;
			float spread = smoothstep(fade_lo_px, fade_hi_px, r);
			if (spread <= 0.0) continue;
			float disc = max(r, min_disc_px);
			// Energy weight. Tap i stands for the ring of the pattern's area between i/n
			// and (i+1)/n of the full disc; a scattered disc of this radius covers the
			// first `area` = n * (disc / radius)^2 of those rings, so the tap counts by the
			// share of its ring inside, over `area`. A uniform region sums to exactly 1,
			// and the weight is continuous in the disc. The area-per-tap over disc-area
			// weight it replaces, with a hard distance test, summed to the integer number
			// of taps inside over `area`: 0.985 at a 2.4 px disc of a 3 px radius, so a
			// solid defocused part showed 1.5 % of the world; and where neighbouring taps
			// read a CoC either side of a tap's rim a hard test makes 2x2 speckles
			// (measured at 1440p with an interim integer-count weight: near-layer alpha
			// 147 in a uniform 195 region, a 1.62 px disc).
			float area = n * (disc / radius_px) * (disc / radius_px);
			float share = clamp(area - float(i), 0.0, 1.0);
			if (share <= 0.0) continue;
			vec4 texel = texture(gun_texture, at);
			if (straight_source) texel.rgb *= texel.a;
			sum += texel * (spread * share / area);
		}
		if (sum.a > 1.0) sum /= sum.a;
	}
	COLOR = sum;
}
"

## Builds the premultiplied result and hands it to the display's straight-alpha blend.
const COMPOSITE_SHADER := "shader_type canvas_item;
uniform sampler2D near_texture : filter_linear, repeat_disable;
uniform sampler2D coc_texture : filter_linear, repeat_disable;
uniform float radius_px = 0.0;
uniform float fade_lo_px = 1.0;
uniform float fade_hi_px = 2.0;
uniform float focus_protection = 1.0;
uniform bool straight_near = false;
uniform bool fill_behind = true;
uniform float behind_margin_px = 0.5;

// The depth pass has no MSAA, so a gun edge texel the colour pass half covers can read
// as empty here and would keep its sharp self as a one-pixel ghost line along a soft
// silhouette. An empty texel takes the largest CoC of its covered 3x3 neighbours.
float coc_at(vec2 uv) {
	vec2 c = texture(coc_texture, uv).rg;
	if (c.g > 0.002) return clamp(c.r / c.g, 0.0, 1.0);
	vec2 texel = 1.0 / vec2(textureSize(coc_texture, 0));
	float best = 0.0;
	for (int dy = -1; dy <= 1; dy++) {
		for (int dx = -1; dx <= 1; dx++) {
			vec2 n = texture(coc_texture, uv + vec2(float(dx), float(dy)) * texel).rg;
			if (n.g > 0.002) best = max(best, clamp(n.r / n.g, 0.0, 1.0));
		}
	}
	return best;
}

void fragment() {
	vec4 sharp = texture(TEXTURE, UV);
	vec4 near = texture(near_texture, UV);
	if (straight_near) near.rgb *= near.a;
	float coc = sharp.a > 0.0 ? coc_at(UV) : 0.0;
	float keep = 1.0 - smoothstep(fade_lo_px, fade_hi_px, coc * radius_px);
	if (near.a <= 0.0 && keep >= 1.0) {
		COLOR = sharp;
	} else {
		// The near layer already holds this texel's own spread share, (1 - keep) of it,
		// so only the rest of the layer (spill from nearer neighbours) occludes the kept
		// share. Occluding by all of it would lose keep * (1 - keep) of every texel in
		// the fade band and let the world show through a uniformly blurred surface.
		float other = clamp(near.a - (1.0 - keep) * sharp.a, 0.0, 1.0);
		// What the shipped display makes of the sharp texel: colour * alpha over the world.
		float a = near.a + (1.0 - other) * keep * sharp.a;
		vec3 rgb = near.rgb + (1.0 - other) * keep * sharp.rgb * sharp.a;
		if (a > 1.0) { rgb /= a; a = 1.0; }
		// Background fill. Inside the edge band of a handed-over part the near layer is only
		// partly opaque (a defocused edge spreads to half coverage), and the rest shows what
		// lies behind it. Against the world that is right; at a depth step onto a farther gun
		// part (rear sight over the frame) it is that part, whose kept share never leaves its
		// own texels, so without this the board showed through solid gun metal at a small
		// radius (README, background fill). Eight neighbours at this texel's own blur
		// radius vote: a covered, farther one is gun behind (its colour), a covered,
		// nearer one hides this texel's surface (this texel's colour), an uncovered one is
		// world, and the same surface votes little. The hole is filled with the gun
		// colours by the gun share of the vote; an all-world vote (a silhouette) leaves
		// the texel as it was.
		float hole = 1.0 - a;
		if (fill_behind && hole > 0.0 && sharp.a > 0.0 && keep < 1.0) {
			float own = coc * radius_px;
			vec4 behind = vec4(0.0);
			float world = 0.0;
			for (int i = 0; i < 8; i++) {
				float angle = float(i) * 0.78539816;
				float reach = max(own * (i % 2 == 0 ? 1.0 : 0.5), 1.0);
				vec2 q = UV + reach * vec2(cos(angle), sin(angle)) * TEXTURE_PIXEL_SIZE;
				vec4 s = texture(TEXTURE, q);
				vec2 c = texture(coc_texture, q).rg;
				if (c.g > 0.5) {
					// Farther by behind_margin_px or more is fully a part behind; a slightly
					// farther sample (the same surface receding) votes only a little.
					// The gun texture is premultiplied at its MSAA edges, so a partly covered
					// sample adds its colour as it is and its coverage as its weight.
					float gap = own - clamp(c.r / c.g, 0.0, 1.0) * radius_px;
					behind += s * clamp(gap / behind_margin_px, 0.0, 1.0);
					// A nearer neighbour hides this texel's own surface, which goes on under
					// it: what the hole should show there is this texel's own colour (the
					// far side of a step onto a nearer part, at 1440p).
					behind += sharp * clamp(-gap / behind_margin_px, 0.0, 1.0);
				} else {
					world += 1.0 - s.a;
				}
			}
			if (behind.a > 0.0) {
				float share = hole * behind.a / (behind.a + world);
				rgb += behind.rgb / behind.a * share;
				a += share;
			}
		}
		vec4 blurred = a > 0.0 ? vec4(rgb / a, a) : vec4(0.0);
		// An in-focus, covered gun texel is drawn as shipped, by focus_protection.
		COLOR = mix(blurred, sharp, focus_protection * keep * sharp.a);
	}
}
"
