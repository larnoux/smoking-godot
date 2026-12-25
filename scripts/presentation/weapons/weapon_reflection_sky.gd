extends RefCounted

const Surroundings = preload("res://scripts/presentation/weapons/weapon_environment_capture.gd")

const A_SKY_TOP := Color(0.85, 0.86, 0.90)
const A_SKY_HORIZON := Color(0.40, 0.40, 0.42)
const A_GROUND_HORIZON := Color(0.46, 0.44, 0.41)
const A_GROUND_BOTTOM := Color(0.22, 0.20, 0.18)
const A_SKY_ENERGY := 1.3
const A_KEY_WEIGHT := 0.6
const A_ENERGY_MIN := 0.08
const A_ENERGY_MAX := 2.0
const A_ENERGY_STEP := 0.03
const A_LOBE_SPREAD := 4.0
const A_LOBE_GAIN := 1.0
const A_LOBE_STEP_DEG := 1.0
const A_SKY_SHADER := """
shader_type sky;
uniform vec4 sky_top_color : source_color;
uniform vec4 sky_horizon_color : source_color;
uniform vec4 ground_horizon_color : source_color;
uniform vec4 ground_bottom_color : source_color;
uniform float sky_curve = 0.15;
uniform float ground_curve = 0.02;
uniform float energy = 1.0;
uniform vec3 sun_direction = vec3(0.0, 1.0, 0.0);
uniform vec4 sun_color : source_color = vec4(1.0);
uniform float sun_energy = 0.0;
uniform float sun_spread = 4.0;

void sky() {
	float v_angle = acos(clamp(EYEDIR.y, -1.0, 1.0));
	float c = 1.0 - v_angle / (PI * 0.5);
	vec3 upper = mix(sky_horizon_color.rgb, sky_top_color.rgb, clamp(1.0 - pow(1.0 - c, 1.0 / sky_curve), 0.0, 1.0));
	c = (v_angle - PI * 0.5) / (PI * 0.5);
	vec3 lower = mix(ground_horizon_color.rgb, ground_bottom_color.rgb, clamp(1.0 - pow(1.0 - c, 1.0 / ground_curve), 0.0, 1.0));
	float lobe = pow(max(dot(EYEDIR, sun_direction), 0.0), sun_spread);
	COLOR = mix(lower, upper, step(0.0, EYEDIR.y)) * energy + sun_color.rgb * sun_energy * lobe;
}
"""
const A_SAVED_META: StringName = &"weapon_reflection_saved"

const D_SKY_SHADER := """
shader_type sky;
uniform sampler2D face_rt : source_color, filter_linear, repeat_disable;
uniform sampler2D face_bk : source_color, filter_linear, repeat_disable;
uniform sampler2D face_lf : source_color, filter_linear, repeat_disable;
uniform sampler2D face_ft : source_color, filter_linear, repeat_disable;
uniform sampler2D face_up : source_color, filter_linear, repeat_disable;
uniform sampler2D face_dn : source_color, filter_linear, repeat_disable;
uniform vec4 ground_horizon_color : source_color;
uniform vec4 ground_bottom_color : source_color;
uniform float ground_fade = 0.25;
uniform float energy = 1.0;
uniform vec3 sun_direction = vec3(0.0, 1.0, 0.0);
uniform vec4 sun_color : source_color = vec4(1.0);
uniform float sun_energy = 0.0;
uniform float sun_spread = 4.0;

vec2 source_uv(vec2 st) {
	return clamp(vec2((st.x + 1.0) * 0.5, (1.0 - st.y) * 0.5), 0.0, 1.0);
}

void sky() {
	vec3 q = vec3(-EYEDIR.x, EYEDIR.z, EYEDIR.y);
	vec3 a = abs(q);
	vec3 color;
	if (a.x >= a.y && a.x >= a.z) {
		color = q.x >= 0.0 ? texture(face_rt, source_uv(vec2(-q.y, q.z) / a.x)).rgb : texture(face_lf, source_uv(vec2(q.y, q.z) / a.x)).rgb;
	} else if (a.y >= a.z) {
		color = q.y >= 0.0 ? texture(face_bk, source_uv(vec2(q.x, q.z) / a.y)).rgb : texture(face_ft, source_uv(vec2(-q.x, q.z) / a.y)).rgb;
	} else {
		color = q.z >= 0.0 ? texture(face_up, source_uv(vec2(-q.y, -q.x) / a.z)).rgb : texture(face_dn, source_uv(vec2(-q.y, q.x) / a.z)).rgb;
	}
	vec3 ground = mix(ground_horizon_color.rgb, ground_bottom_color.rgb, clamp(-EYEDIR.y, 0.0, 1.0));
	color = mix(color, ground, smoothstep(0.0, ground_fade, -EYEDIR.y));
	float lobe = pow(max(dot(EYEDIR, sun_direction), 0.0), sun_spread);
	COLOR = color * energy + sun_color.rgb * sun_energy * lobe;
}
"""
const QUAKE_SKY_SHADER_PATH := "res://scripts/presentation/maps/quake_sky.gdshader"
const D_FACES: Array[String] = ["rt", "bk", "lf", "ft", "up", "dn"]
const D_GROUND_FADE := 0.25
const D_GROUND_BOTTOM_SCALE := 0.5
const D_GAIN_MIN := 0.5
const D_GAIN_MAX := 2.0
const D_LOBE_GAIN := 0.5
const LOOK_SKY_META: StringName = &"weapon_reflection_sky"
const GAIN_META: StringName = &"weapon_reflection_gain"
const LOBE_META: StringName = &"weapon_reflection_lobe"
const SOURCE_META: StringName = &"weapon_reflection_source"
const NO_MAP_SKY := "no map sky: studio"

const E_SKY_SHADER := """
shader_type sky;
uniform sampler2D face_px : source_color, filter_linear, repeat_disable;
uniform sampler2D face_nx : source_color, filter_linear, repeat_disable;
uniform sampler2D face_py : source_color, filter_linear, repeat_disable;
uniform sampler2D face_ny : source_color, filter_linear, repeat_disable;
uniform sampler2D face_pz : source_color, filter_linear, repeat_disable;
uniform sampler2D face_nz : source_color, filter_linear, repeat_disable;
uniform float energy = 1.0;
uniform float revision = 0.0;

vec2 face_uv(vec3 d, vec3 f, vec3 u) {
	vec3 r = cross(f, u);
	float z = dot(d, f);
	return clamp(vec2(0.5 + 0.5 * dot(d, r) / z, 0.5 - 0.5 * dot(d, u) / z), 0.0, 1.0);
}

void sky() {
	vec3 d = EYEDIR;
	vec3 a = abs(d);
	vec3 color;
	if (a.x >= a.y && a.x >= a.z) {
		color = d.x >= 0.0 ? texture(face_px, face_uv(d, vec3(1.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0))).rgb
			: texture(face_nx, face_uv(d, vec3(-1.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0))).rgb;
	} else if (a.y >= a.z) {
		color = d.y >= 0.0 ? texture(face_py, face_uv(d, vec3(0.0, 1.0, 0.0), vec3(0.0, 0.0, 1.0))).rgb
			: texture(face_ny, face_uv(d, vec3(0.0, -1.0, 0.0), vec3(0.0, 0.0, -1.0))).rgb;
	} else {
		color = d.z >= 0.0 ? texture(face_pz, face_uv(d, vec3(0.0, 0.0, 1.0), vec3(0.0, 1.0, 0.0))).rgb
			: texture(face_nz, face_uv(d, vec3(0.0, 0.0, -1.0), vec3(0.0, 1.0, 0.0))).rgb;
	}
	COLOR = color * energy + vec3(revision * 0.0);
}
"""
const ATLAS_SAMPLING := """
shader_type sky;
uniform sampler2D atlas : source_color, filter_linear, repeat_disable;
uniform float tile_texels = 16.0;
uniform float energy = 1.0;

vec2 face_uv(vec3 d, vec3 f, vec3 u) {
	vec3 r = cross(f, u);
	float z = dot(d, f);
	return vec2(0.5 + 0.5 * dot(d, r) / z, 0.5 - 0.5 * dot(d, u) / z);
}

vec3 tap(float index, vec2 uv) {
	float edge = 0.5 / tile_texels;
	uv = clamp(uv, vec2(edge), vec2(1.0 - edge));
	return texture(atlas, vec2((index + uv.x) / 6.0, uv.y)).rgb;
}

"""
const SHARED_ATLAS_SKY_SHADER := ATLAS_SAMPLING + """void sky() {
	vec3 d = EYEDIR;
	vec3 a = abs(d);
	vec3 color;
	if (a.x >= a.y && a.x >= a.z) {
		color = d.x >= 0.0 ? tap(0.0, face_uv(d, vec3(1.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0)))
			: tap(1.0, face_uv(d, vec3(-1.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0)));
	} else if (a.y >= a.z) {
		color = d.y >= 0.0 ? tap(2.0, face_uv(d, vec3(0.0, 1.0, 0.0), vec3(0.0, 0.0, 1.0)))
			: tap(3.0, face_uv(d, vec3(0.0, -1.0, 0.0), vec3(0.0, 0.0, -1.0)));
	} else {
		color = d.z >= 0.0 ? tap(4.0, face_uv(d, vec3(0.0, 0.0, 1.0), vec3(0.0, 1.0, 0.0)))
			: tap(5.0, face_uv(d, vec3(0.0, 0.0, -1.0), vec3(0.0, 1.0, 0.0)));
	}
	COLOR = color * energy;
}
"""
const E_ATLAS_SKY_SHADER := ATLAS_SAMPLING + """void sky() {
	vec3 d = EYEDIR;
	vec3 a = abs(d);
	// Cross the last half texel using the adjacent face's own projection.
	// At a join the two weights match, at a corner all three match.
	float major = max(a.x, max(a.y, a.z));
	vec3 gap = (vec3(1.0) - a / major) * tile_texels;
	vec3 w = max(vec3(1.0) - gap, vec3(0.0)) / (vec3(1.0) + gap);
	vec3 color = vec3(0.0);
	if (w.x > 0.0) {
		color += w.x * (d.x >= 0.0 ? tap(0.0, face_uv(d, vec3(1.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0)))
			: tap(1.0, face_uv(d, vec3(-1.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0))));
	}
	if (w.y > 0.0) {
		color += w.y * (d.y >= 0.0 ? tap(2.0, face_uv(d, vec3(0.0, 1.0, 0.0), vec3(0.0, 0.0, 1.0)))
			: tap(3.0, face_uv(d, vec3(0.0, -1.0, 0.0), vec3(0.0, 0.0, -1.0))));
	}
	if (w.z > 0.0) {
		color += w.z * (d.z >= 0.0 ? tap(4.0, face_uv(d, vec3(0.0, 0.0, 1.0), vec3(0.0, 1.0, 0.0)))
			: tap(5.0, face_uv(d, vec3(0.0, 0.0, -1.0), vec3(0.0, 1.0, 0.0))));
	}
	color /= w.x + w.y + w.z;
	COLOR = color * energy;
}
"""
const E_ENERGY := 1.0
const LIVE_TUNABLES := {
	"faces_per_second": {"default": 36.0, "min": 6.0, "max": 6000.0, "step": 15.0},
	"blend_seconds": {"default": 0.10, "min": 0.0, "max": 0.5, "step": 0.01},
	"face_size": {"default": 32.0, "min": 16.0, "max": 128.0, "step": "x2"},
	"radiance_size": {"default": 64.0, "min": 64.0, "max": 256.0, "step": "x2"},
	"energy": {"default": 1.0, "min": 0.5, "max": 2.0, "step": 0.05},
	"legacy": {"default": 0.0, "min": 0.0, "max": 1.0, "step": 1.0},
}
const LIVE_RADIANCE := {64: Sky.RADIANCE_SIZE_64, 128: Sky.RADIANCE_SIZE_128, 256: Sky.RADIANCE_SIZE_256}
const LIVE_REBUILD: Array[String] = ["radiance_size", "legacy"]
const NO_LIVE := "no live capture (%s): %s"
const SURROUNDINGS_NAME := "WeaponEnvironmentCapture"
const REVISION_META: StringName = &"weapon_reflection_revision"
const E_REFRESH := "poke"
const E_RADIANCE_SIZE := Sky.RADIANCE_SIZE_256
const E_POKE_EVERY := 1
static var e_radiance_size := E_RADIANCE_SIZE
static var e_poke_every := E_POKE_EVERY
static var _live: Dictionary = {}
static var version := 0
static var _d_shader: Shader
static var _e_shader: Shader
static var _e_atlas_shader: Shader
static var _shared_atlas_shader: Shader
static var _map_sky_info: Dictionary = {}
static var _a_upper := -1.0
static var _sky_shader: Shader


static func live_tunable(name: String) -> float:
	if not LIVE_TUNABLES.has(name):
		return NAN
	return float(_live.get(name, (LIVE_TUNABLES[name] as Dictionary).default))


static func live_tunables() -> Dictionary:
	var out := {}
	for name: String in LIVE_TUNABLES:
		var spec: Dictionary = LIVE_TUNABLES[name]
		out[name] = {"value": live_tunable(name), "default": float(spec.default), "min": float(spec.min), "max": float(spec.max)}
	return out


static func set_live_tunable(name: String, value: float) -> bool:
	if not LIVE_TUNABLES.has(name) or not is_finite(value):
		return false
	var spec: Dictionary = LIVE_TUNABLES[name]
	if value < float(spec.min) - 1e-9 or value > float(spec.max) + 1e-9:
		return false
	if str(spec.step) == "x2" and (value != floorf(value) or not _power_of_two(int(value))):
		return false
	if name == "legacy" and value != 0.0 and value != 1.0:
		return false
	if is_equal_approx(live_tunable(name), value):
		_live[name] = value
		return true
	_live[name] = value
	version += 1
	return true


static func nudge_live_tunable(name: String, steps: int) -> bool:
	if not LIVE_TUNABLES.has(name) or steps == 0:
		return false
	var spec: Dictionary = LIVE_TUNABLES[name]
	var now := live_tunable(name)
	var next := now
	if name == "legacy":
		next = 1.0 - now if absi(steps) % 2 == 1 else now
	elif str(spec.step) == "x2":
		next = clampf(now * pow(2.0, steps), float(spec.min), float(spec.max))
	else:
		next = clampf(snappedf(now + steps * float(spec.step), 0.0001), float(spec.min), float(spec.max))
	if is_equal_approx(next, now):
		return false
	return set_live_tunable(name, next)


static func reset_live_tunables() -> bool:
	var moved := false
	for name: String in LIVE_TUNABLES:
		moved = moved or not is_equal_approx(live_tunable(name), float((LIVE_TUNABLES[name] as Dictionary).default))
	_live = {}
	if moved:
		version += 1
	return moved


static func _power_of_two(value: int) -> bool:
	return value > 0 and (value & (value - 1)) == 0


static func live_legacy() -> bool:
	return live_tunable("legacy") >= 0.5


static func apply_sky(rig: Node, mode: String, view: Node = null, join_edges := false) -> String:
	var environment: Environment = rig.call("view_environment")
	var key: DirectionalLight3D = rig.call("key_light")
	if environment == null or key == null:
		_drop_surroundings(view)
		return ""
	var live_note := ""
	var capture: Node = null
	if mode == "live":
		var why := Surroundings.unavailable_reason(_main_world(rig))
		if why.is_empty() and view != null:
			capture = _surroundings_for(view, rig)
		if capture == null:
			live_note = why if not why.is_empty() else "no view to hang it on"
			mode = "sky"
	if capture == null:
		_drop_surroundings(view)
	rig.call("set_live_lighting", capture != null)
	var has := environment.has_meta(A_SAVED_META)
	if mode != "A" and mode != "sky" and mode != "live":
		if has:
			var saved: Dictionary = environment.get_meta(A_SAVED_META)
			environment.sky = saved.sky
			environment.reflected_light_source = saved.reflected
			key.sky_mode = saved.key_sky_mode
			environment.sky_rotation = saved.sky_rotation
			environment.remove_meta(A_SAVED_META)
			environment.remove_meta(LOOK_SKY_META)
		return ""
	var source: Sky = map_sky(rig) if mode == "sky" else null
	var kind := "A"
	if mode == "sky":
		kind = "sky-studio" if source == null else ("sky" if _quake_faces(source) else "sky-shared")
	elif mode == "live":
		kind = "live"
	var source_id := source.get_instance_id() if source != null else (capture.get_instance_id() if capture != null else 0)
	var note := NO_MAP_SKY if kind == "sky-studio" else ""
	if not live_note.is_empty():
		note = NO_LIVE % [live_note, "studio" if kind == "sky-studio" else "map sky"]
	var tag: Dictionary = environment.get_meta(LOOK_SKY_META, {})
	# E's sky is made again when its radiance size or mode changed (LIVE_REBUILD).
	var config := live_sky_config() if kind == "live" else ""
	if kind == "live" and join_edges and not live_legacy():
		config += "|joined"
	if has and str(tag.get("kind", "")) == kind and int(tag.get("source_id", 0)) == source_id and str(tag.get("config", "")) == config:
		return note
	if not has:
		environment.set_meta(A_SAVED_META, {"sky": environment.sky, "reflected": environment.reflected_light_source,
			"key_sky_mode": key.sky_mode, "sky_rotation": environment.sky_rotation})
	var gain := 1.0
	var lobe := A_LOBE_GAIN
	var main_turn := Basis.IDENTITY
	match kind:
		"A", "sky-studio":
			var sky := Sky.new()
			sky.sky_material = studio_sky_material()
			environment.sky = sky
		"sky":
			var info := map_sky_info(source.sky_material as ShaderMaterial)
			var sky := Sky.new()
			sky.sky_material = map_sky_material(source.sky_material as ShaderMaterial, info)
			environment.sky = sky
			gain = float(info.gain)
			lobe = D_LOBE_GAIN
		"sky-shared":
			# Not a Q3 box (a procedural or panorama sky): the very Sky resource, shared, as it is.
			environment.sky = source
			lobe = 0.0
		"live":
			environment.sky = live_sky(capture, join_edges)
			lobe = 0.0
	if kind == "sky" or kind == "sky-shared":
		var main := _main_environment(rig)
		main_turn = Basis.from_euler(main.sky_rotation) if main != null else Basis.IDENTITY
	elif kind == "live":
		# The box is world-aligned in play; a diagnostic turn of it (`Surroundings.box_yaw_deg`) is
		# undone at lookup as D undoes the main sky's own turn.
		main_turn = Surroundings.box_turn()
	environment.set_meta(LOOK_SKY_META, {"kind": kind, "source_id": source_id, "gain": gain, "lobe": lobe, "main_turn": main_turn, "config": config})
	environment.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	# The key lights the gun; it is not a disc in the sky the metal reflects twice.
	key.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	return note


static func _main_world(rig: Node) -> World3D:
	var probe: Node3D = rig.get("probe") if rig != null else null
	return probe.get_world_3d() if is_instance_valid(probe) and probe.is_inside_tree() else null


static func _surroundings_for(view: Node, rig: Node) -> Node:
	var legacy := live_legacy()
	var existing := surroundings(view)
	if existing != null and bool(existing.get("legacy")) == legacy:
		return existing
	if existing != null:
		_drop_surroundings(view)
	var eye := view.get("_source_camera") as Node3D
	if not is_instance_valid(eye) or not eye.is_inside_tree():
		return null
	var parent: Node = view
	var gun_viewport := view.get("_viewport") as SubViewport
	if not legacy and is_instance_valid(gun_viewport) and gun_viewport.is_inside_tree():
		parent = gun_viewport
	var capture: Node = Surroundings.new()
	capture.name = SURROUNDINGS_NAME
	parent.add_child(capture)
	capture.call("configure", _main_world(rig), eye, legacy)
	_tune_capture(capture)
	return capture


static func _tune_capture(capture: Node) -> void:
	if capture.has_meta(&"view_capture_tuning"):
		var profile: Dictionary = capture.get_meta(&"view_capture_tuning")
		capture.call("set_tuning", profile.rate, profile.blend, profile.size)
		return
	capture.call("set_tuning", live_tunable("faces_per_second"), live_tunable("blend_seconds"), int(live_tunable("face_size")))


static func surroundings(view: Node) -> Node:
	if view == null or not is_instance_valid(view):
		return null
	var found: Node = null
	for holder: Variant in [view.get("_viewport"), view]:
		if found == null and is_instance_valid(holder) and holder is Node:
			found = (holder as Node).get_node_or_null(SURROUNDINGS_NAME)
	return found if is_instance_valid(found) and not found.is_queued_for_deletion() else null


static func _drop_surroundings(view: Node) -> void:
	var capture := surroundings(view)
	if capture == null:
		return
	if capture.get_parent() != null:
		capture.get_parent().remove_child(capture)
	capture.queue_free()


static func _main_environment(rig: Node) -> Environment:
	var probe: Node3D = rig.get("probe") if rig != null else null
	var world: World3D = probe.get_world_3d() if is_instance_valid(probe) and probe.is_inside_tree() else null
	if world == null:
		return null
	return world.environment if world.environment != null else world.fallback_environment


static func map_sky(rig: Node) -> Sky:
	var main := _main_environment(rig)
	if main == null or main.sky == null or main.background_mode != Environment.BG_SKY:
		return null
	return main.sky


static func _quake_faces(sky: Sky) -> bool:
	var material := sky.sky_material as ShaderMaterial if sky != null else null
	if material == null or material.shader == null or material.shader.resource_path != QUAKE_SKY_SHADER_PATH:
		return false
	for face: String in D_FACES:
		if not (material.get_shader_parameter("face_" + face) is Texture2D):
			return false
	return true


static func map_sky_info(source: ShaderMaterial) -> Dictionary:
	var id := source.get_instance_id()
	var cached: Dictionary = _map_sky_info.get(id, {})
	if not cached.is_empty() and (cached.ref as WeakRef).get_ref() == source:
		return cached
	var upper := Color(0, 0, 0)
	var lower := Color(0, 0, 0)
	var up := Color(0, 0, 0)
	var read := 0
	for face: String in ["rt", "bk", "lf", "ft", "up"]:
		var halves := _face_halves(source.get_shader_parameter("face_" + face) as Texture2D)
		if halves.is_empty():
			continue
		read += 1
		if face == "up":
			up = (halves[0] + halves[1]) * 0.5
		else:
			upper += halves[0] * 0.25
			lower += halves[1] * 0.25
	var gain := 1.0
	var ground := A_GROUND_HORIZON
	if read == 5:
		ground = Color(lower.r, lower.g, lower.b)
		var luminance := (up.get_luminance() + 2.0 * Color(upper.r, upper.g, upper.b).get_luminance()) / 3.0
		gain = clampf(_a_upper_luminance() / luminance, D_GAIN_MIN, D_GAIN_MAX) if luminance > 0.0 else D_GAIN_MAX
	var bottom := Color(ground.r * D_GROUND_BOTTOM_SCALE, ground.g * D_GROUND_BOTTOM_SCALE, ground.b * D_GROUND_BOTTOM_SCALE)
	var info := {"ref": weakref(source), "ground_horizon": ground, "ground_bottom": bottom, "gain": gain, "faces_read": read}
	_map_sky_info[id] = info
	return info


static func _face_halves(face: Texture2D) -> Array:
	var image := face.get_image() if face != null else null
	if image == null or image.is_empty():
		return []
	image = image.duplicate() as Image
	if image.is_compressed() and image.decompress() != OK:
		return []
	image.convert(Image.FORMAT_RGB8)
	while image.get_width() > 8 or image.get_height() > 8:
		image.resize(maxi(8, image.get_width() / 2), maxi(8, image.get_height() / 2), Image.INTERPOLATE_BILINEAR)
	var top := Color(0, 0, 0)
	var bottom := Color(0, 0, 0)
	var half := image.get_height() / 2
	for y: int in image.get_height():
		for x: int in image.get_width():
			var pixel := image.get_pixel(x, y)
			if y < half:
				top += pixel
			else:
				bottom += pixel
	var count := float(image.get_width() * half)
	return [top / count, bottom / count]


static func _a_upper_luminance() -> float:
	if _a_upper >= 0.0:
		return _a_upper
	var total := 0.0
	var samples := 256
	for i: int in samples:
		var y := (float(i) + 0.5) / float(samples)
		var c := 1.0 - acos(y) / (PI * 0.5)
		var t := clampf(1.0 - pow(1.0 - c, 1.0 / 0.15), 0.0, 1.0)
		total += A_SKY_HORIZON.lerp(A_SKY_TOP, t).get_luminance()
	_a_upper = total / float(samples)
	return _a_upper


static func map_sky_material(source: ShaderMaterial, info: Dictionary) -> ShaderMaterial:
	if _d_shader == null:
		_d_shader = Shader.new()
		_d_shader.code = D_SKY_SHADER
	var material := ShaderMaterial.new()
	material.shader = _d_shader
	for face: String in D_FACES:
		material.set_shader_parameter("face_" + face, source.get_shader_parameter("face_" + face))
	material.set_shader_parameter(&"ground_horizon_color", info.ground_horizon)
	material.set_shader_parameter(&"ground_bottom_color", info.ground_bottom)
	material.set_shader_parameter(&"ground_fade", D_GROUND_FADE)
	material.set_shader_parameter(&"energy", A_SKY_ENERGY * float(info.gain))
	material.set_shader_parameter(&"sun_spread", A_LOBE_SPREAD)
	material.set_shader_parameter(&"sun_energy", 0.0)
	material.set_shader_parameter(&"sun_direction", Vector3.UP)
	material.set_shader_parameter(&"sun_color", Color.WHITE)
	return material


static func live_sky_config() -> String:
	return "legacy" if live_legacy() else "smooth|%d" % int(live_tunable("radiance_size"))


static func live_sky(capture: Node, join_edges := false) -> Sky:
	var sky := Sky.new()
	if live_legacy() or not capture.has_method("atlas_texture") or capture.call("atlas_texture") == null:
		sky.radiance_size = e_radiance_size
		sky.process_mode = Sky.PROCESS_MODE_AUTOMATIC
	else:
		sky.radiance_size = LIVE_RADIANCE.get(int(live_tunable("radiance_size")), Sky.RADIANCE_SIZE_64)
		sky.process_mode = Sky.PROCESS_MODE_QUALITY
	sky.sky_material = live_sky_material(capture, join_edges)
	return sky


static func live_sky_material(capture: Node, join_edges := false) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	var atlas: Texture2D = capture.call("atlas_texture") if capture.has_method("atlas_texture") else null
	if atlas != null and not live_legacy():
		if join_edges:
			if _e_atlas_shader == null:
				_e_atlas_shader = Shader.new()
				_e_atlas_shader.code = E_ATLAS_SKY_SHADER
			material.shader = _e_atlas_shader
		else:
			if _shared_atlas_shader == null:
				_shared_atlas_shader = Shader.new()
				_shared_atlas_shader.code = SHARED_ATLAS_SKY_SHADER
			material.shader = _shared_atlas_shader
		material.set_shader_parameter(&"atlas", atlas)
		material.set_shader_parameter(&"tile_texels", float(capture.call("accum_size")))
		material.set_shader_parameter(&"energy", live_tunable("energy"))
	else:
		if _e_shader == null:
			_e_shader = Shader.new()
			_e_shader.code = E_SKY_SHADER
		material.shader = _e_shader
		var textures: Array = capture.call("textures")
		for index: int in Surroundings.FACES.size():
			material.set_shader_parameter("face_" + str(Surroundings.FACES[index][0]), textures[index])
		material.set_shader_parameter(&"energy", E_ENERGY)
	material.set_meta(REVISION_META, -1)
	return material


static func studio_sky_material() -> ShaderMaterial:
	if _sky_shader == null:
		_sky_shader = Shader.new()
		_sky_shader.code = A_SKY_SHADER
	var material := ShaderMaterial.new()
	material.shader = _sky_shader
	material.set_shader_parameter(&"sky_top_color", A_SKY_TOP)
	material.set_shader_parameter(&"sky_horizon_color", A_SKY_HORIZON)
	material.set_shader_parameter(&"ground_horizon_color", A_GROUND_HORIZON)
	material.set_shader_parameter(&"ground_bottom_color", A_GROUND_BOTTOM)
	material.set_shader_parameter(&"energy", A_SKY_ENERGY)
	material.set_shader_parameter(&"sun_spread", A_LOBE_SPREAD)
	material.set_shader_parameter(&"sun_energy", 0.0)
	material.set_shader_parameter(&"sun_direction", Vector3.UP)
	material.set_shader_parameter(&"sun_color", Color.WHITE)
	return material


static func studio_sky(view: Node) -> ShaderMaterial:
	var rig: Node = view.get("lighting") if view != null else null
	var environment: Environment = rig.call("view_environment") if rig != null else null
	if environment == null or not environment.has_meta(A_SAVED_META) or environment.sky == null:
		return null
	var material := environment.sky.sky_material as ShaderMaterial
	return material if material != null and material.shader == _sky_shader else null


static func look_sky(view: Node) -> ShaderMaterial:
	var rig: Node = view.get("lighting") if view != null else null
	var environment: Environment = rig.call("view_environment") if rig != null else null
	if environment == null or not environment.has_meta(A_SAVED_META) or environment.sky == null:
		return null
	var material := environment.sky.sky_material as ShaderMaterial
	if material == null or (material.shader != _sky_shader and (_d_shader == null or material.shader != _d_shader)
			and (_e_shader == null or material.shader != _e_shader) and not _is_atlas_shader(material.shader)):
		return null
	return material


static func _is_atlas_shader(shader: Shader) -> bool:
	return shader != null and (shader == _e_atlas_shader or shader == _shared_atlas_shader)


static func look_sky_kind(view: Node) -> String:
	var rig: Node = view.get("lighting") if view != null else null
	var environment: Environment = rig.call("view_environment") if rig != null else null
	if environment == null or not environment.has_meta(A_SAVED_META):
		return ""
	return str((environment.get_meta(LOOK_SKY_META, {}) as Dictionary).get("kind", ""))


static func release(view: Node) -> void:
	var rig: Node = view.get("lighting") if view != null else null
	if rig != null:
		apply_sky(rig, "", view)
	else:
		_drop_surroundings(view)


static func rig_brightness(rig: Node) -> float:
	var environment: Environment = rig.call("view_environment")
	var key: DirectionalLight3D = rig.call("key_light")
	if environment == null or key == null:
		return 1.0
	var studio: float = rig.call("studio_brightness", A_KEY_WEIGHT)
	var now := environment.ambient_light_color.get_luminance() * environment.ambient_light_energy \
		+ A_KEY_WEIGHT * key.light_energy * key.light_color.get_luminance()
	return now / studio


static func follow(view: Node) -> void:
	var rig: Node = view.get("lighting") if view != null else null
	var environment: Environment = rig.call("view_environment") if rig != null else null
	if environment == null or not environment.has_meta(A_SAVED_META):
		return
	var tag: Dictionary = environment.get_meta(LOOK_SKY_META, {})
	var kind := str(tag.get("kind", "A"))
	if kind == "live":
		_follow_live(view, rig, environment, tag)
		return
	if kind != "A":
		var source := map_sky(rig)
		if (source.get_instance_id() if source != null else 0) != int(tag.get("source_id", 0)):
			version += 1
			return
	var material := look_sky(view)
	if material == null and kind != "sky-shared":
		return
	var key: DirectionalLight3D = rig.call("key_light")
	if material != null:
		var energy := float(material.get_shader_parameter(&"energy"))
		var wanted := clampf(A_SKY_ENERGY * rig_brightness(rig), A_ENERGY_MIN, A_ENERGY_MAX) * float(tag.get("gain", 1.0))
		if absf(wanted - energy) > A_ENERGY_STEP * maxf(energy, A_ENERGY_MIN):
			material.set_shader_parameter(&"energy", wanted)
	# The lab can also update this sky outside the rig's frame callback.
	rig.call("turn_key")
	var main_turn: Basis = tag.get("main_turn", Basis.IDENTITY)
	var turn := sky_turn(rig) * main_turn
	var euler := turn.get_euler()
	if not environment.sky_rotation.is_equal_approx(euler):
		environment.sky_rotation = euler
	if material == null:
		return
	# The key shines along its -Z, so it sits at +Z; read in the sky's own frame.
	var toward: Vector3 = (sky_lookup(turn) * key.global_basis.orthonormalized().z).normalized()
	var was: Vector3 = material.get_shader_parameter(&"sun_direction")
	if was.angle_to(toward) > deg_to_rad(A_LOBE_STEP_DEG):
		material.set_shader_parameter(&"sun_direction", toward)
	var lobe := float(tag.get("lobe", A_LOBE_GAIN)) * key.light_energy
	var lobe_was := float(material.get_shader_parameter(&"sun_energy"))
	if absf(lobe - lobe_was) > A_ENERGY_STEP * maxf(lobe_was, A_ENERGY_MIN):
		material.set_shader_parameter(&"sun_energy", lobe)
	var color: Color = material.get_shader_parameter(&"sun_color")
	if not color.is_equal_approx(key.light_color):
		material.set_shader_parameter(&"sun_color", key.light_color)


static func _follow_live(view: Node, rig: Node, environment: Environment, tag: Dictionary) -> void:
	var capture := surroundings(view)
	if capture == null or capture.get_instance_id() != int(tag.get("source_id", 0)):
		version += 1
		return
	rig.call("turn_key")
	var main_turn: Basis = tag.get("main_turn", Basis.IDENTITY)
	var euler := (sky_turn(rig) * main_turn).get_euler()
	if not environment.sky_rotation.is_equal_approx(euler):
		environment.sky_rotation = euler
	var material := look_sky(view)
	if material == null:
		return
	follow_live_sky(capture, material)


# ViewportTexture content changes do not dirty radiance. Write the
# uniform only after the capture swaps atlas buffers.


static func follow_live_sky(capture: Node, material: ShaderMaterial) -> void:
	if not _is_atlas_shader(material.shader):
		var poke := int(capture.get("revision")) / maxi(e_poke_every, 1)
		if int(material.get_meta(REVISION_META, -1)) != poke:
			material.set_meta(REVISION_META, poke)
			if E_REFRESH == "poke":
				material.set_shader_parameter(&"revision", float(poke % 1000))
		return
	_tune_capture(capture)
	var energy := live_tunable("energy")
	var energy_now: Variant = material.get_shader_parameter(&"energy")
	if energy_now == null or not is_equal_approx(float(energy_now), energy):
		material.set_shader_parameter(&"energy", energy)
	var tile := float(capture.call("accum_size"))
	var tile_now: Variant = material.get_shader_parameter(&"tile_texels")
	if tile_now == null or not is_equal_approx(float(tile_now), tile):
		material.set_shader_parameter(&"tile_texels", tile)
	var revision := int(capture.get("revision"))
	if int(material.get_meta(REVISION_META, -1)) != revision:
		material.set_meta(REVISION_META, revision)
		material.set_shader_parameter(&"atlas", capture.call("atlas_texture"))


static func sky_turn(rig: Node) -> Basis:
	var share := float(rig.get("share"))
	return Basis(Quaternion((rig.call("view_from_world") as Basis).orthonormalized()).slerp(Quaternion.IDENTITY, share))


static func sky_lookup(turn: Basis) -> Basis:
	return turn.inverse()
