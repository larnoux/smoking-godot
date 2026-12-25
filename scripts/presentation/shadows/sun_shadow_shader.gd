extends RefCounted
## Apply the live receiver after the capsule variant and only while the pass holds its
## globals. The offline split and live PCSS test combine as L - T * max(0, V2 - S_live).

## Must not contain sun_edge_shader.gd's `sg_sun_` or world_capsule_shadows.gd's `sg_shadow_`, or
## those hooks would take this variant for theirs.
const MARKER := "sg_live_"
const GLOBAL_MAP := &"sg_live_map"
const GLOBAL_VIEW := &"sg_live_view"
const GLOBAL_BOX := &"sg_live_box"
const GLOBAL_CTL := &"sg_live_ctl"
const GLOBAL_CTL2 := &"sg_live_ctl2"
const PARAM_T := &"sg_live_t"
const PARAM_V2 := &"sg_live_v2"
const PARAM_T_SCALE := &"sg_live_t_scale"
const V2_SCALE := 4  # V2's resolution over its page's
const VERDICT_LIVE := "live"
const VERDICT_WEAK_SUN := "weak_sun"

const FRAGMENT_HEAD := "void fragment"
const LIGHTMAP_READ := "texture\\(\\s*lightmap_texture\\s*,\\s*UV2\\s*\\)"
const LIGHTMAP_HINTS := "uniform\\s+sampler2D\\s+lightmap_texture\\s*:\\s*([^;]*);"
const DEFAULT_LIGHTMAP_HINTS := "hint_default_white, filter_linear, repeat_enable"
## Only the depth branch writes this name.
const DEPTH_MARKER := "sg_live_dq"

const GLOBALS := """
global uniform sampler2D sg_live_map : filter_nearest, repeat_disable;
global uniform mat4 sg_live_view;
global uniform vec4 sg_live_box;
global uniform vec4 sg_live_ctl;
global uniform vec4 sg_live_ctl2;
"""

const CASTER_GLOBALS := """
global uniform vec4 sg_live_box;
"""

const BYTE := """
vec3 sg_live_byte(vec3 c) {
	c = clamp(c, vec3(0.0), vec3(1.0));
	vec3 y = pow((c + 0.055) / 1.055, vec3(2.4));
	vec3 x = mix(1.055 * pow(y, vec3(1.0 / 2.4)) - 0.055, y * 12.92, lessThanEqual(y, vec3(0.0031308)));
	for (int i = 0; i < 3; i++) {
		vec3 f = x * (x * (x * 0.305306011 + 0.682171111) + 0.012522878) - y;
		vec3 d = x * (x * 0.915918033 + 1.364342222) + 0.012522878;
		x = clamp(x - f / d, vec3(0.0), vec3(1.0));
	}
	return x;
}
"""

## 1 lit, 0 shadowed. PCSS: a 5 x 5 blocker search, then a 7 x 7 filter as wide as the sun's
## deviance makes the penumbra at that distance.
const LIVE := """
float sg_live_depth_at(ivec2 p) {
	int n = int(sg_live_box.w);
	if (p.x < 0 || p.y < 0 || p.x >= n || p.y >= n) {
		return -1.0;
	}
	ivec2 at = p;
	if (sg_live_ctl2.y > 0.5) {
		at.y = n - 1 - p.y;
	}
	vec4 c = texelFetch(sg_live_map, at, 0);
	if (c.b < 0.5) {
		return -1.0;
	}
	float q = floor(c.r * 255.0 + 0.5) * 256.0 + floor(c.g * 255.0 + 0.5);
	return sg_live_box.y + q / 65535.0 * (sg_live_box.z - sg_live_box.y);
}
float sg_live_test(vec3 wp) {
	vec4 v = sg_live_view * vec4(wp, 1.0);
	float n = sg_live_box.w;
	vec2 uv = v.xy / (2.0 * sg_live_box.x) + 0.5;
	uv.y = 1.0 - uv.y;
	if (uv.x <= 0.0 || uv.y <= 0.0 || uv.x >= 1.0 || uv.y >= 1.0) {
		return 1.0;
	}
	float d = -v.z - sg_live_ctl.y;
	vec2 tc = uv * n;
	float texel = 2.0 * sg_live_box.x / n;
	float search = sg_live_ctl.w;
	float sum = 0.0;
	float found = 0.0;
	for (int j = -2; j <= 2; j++) {
		for (int i = -2; i <= 2; i++) {
			vec2 o = vec2(float(i), float(j)) * search * 0.5;
			float dc = sg_live_depth_at(ivec2(floor(tc + o)));
			if (dc >= 0.0 && dc < d) {
				sum += dc;
				found += 1.0;
			}
		}
	}
	if (found < 0.5) {
		return 1.0;
	}
	float pen = clamp((d - sum / found) * sg_live_ctl.z / texel, 0.75, sg_live_ctl2.x);
	float lit = 0.0;
	for (int j = -3; j <= 3; j++) {
		for (int i = -3; i <= 3; i++) {
			vec2 o = vec2(float(i), float(j)) * (pen / 3.0);
			float dc = sg_live_depth_at(ivec2(floor(tc + o)));
			lit += (dc < 0.0 || dc >= d) ? 1.0 : 0.0;
		}
	}
	return lit / 49.0;
}
"""

## Only under an orthographic camera, which only the sun camera is: the distance from its plane as two
## exact bytes, R high and G low, with B marking a caster.
const DEPTH_BRANCH := " if (PROJECTION_MATRIX[3][3] == 1.0) { float sg_live_dt = clamp((-VERTEX.z - sg_live_box.y) / (sg_live_box.z - sg_live_box.y), 0.0, 1.0); float sg_live_dq = floor(sg_live_dt * 65535.0 + 0.5); float sg_live_dh = floor(sg_live_dq / 256.0); ALBEDO = sg_live_byte(vec3(sg_live_dh / 255.0, (sg_live_dq - sg_live_dh * 256.0) / 255.0, 1.0)); }\n"
const FRAGMENT_START := " vec3 sg_live_wp = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz; float sg_live_or = PROJECTION_MATRIX[3][3] == 1.0 ? 1.0 : 0.0;"
const REPLACEMENT := "sg_live_lm(UV2, sg_live_wp, sg_live_or)"


## Receiver or caster.
static func is_variant(code: String) -> bool:
	return code.contains(MARKER)


static func has_depth_branch(code: String) -> bool:
	return code.contains(DEPTH_MARKER)


## Routes every lightmap read of the fragment function through `sg_live_lm` and closes it with the depth
## branch, so a world-material entity on the caster layer casts. "" when there is nothing to convert.
## `emulate_cull` draws both sides and discards the culled one, for the GLES3 driver crash with a third
## sampler under back-face culling (as sun_edge_shader.gd `variant_code`).
static func receiver_code(code: String, emulate_cull: bool = false) -> String:
	if is_variant(code):
		return ""
	var fragment: int = code.find(FRAGMENT_HEAD)
	if fragment < 0:
		return ""
	var open: int = code.find("{", fragment)
	if open < 0:
		return ""
	var close: int = _matching_brace(code, open)
	if close < 0:
		return ""
	var pattern := RegEx.new()
	pattern.compile(LIGHTMAP_READ)
	var body: String = code.substr(open + 1, close - open - 1)
	if pattern.search(body) == null:
		return ""
	body = pattern.sub(body, REPLACEMENT, true)
	var head: String = code.substr(0, fragment)
	var signature: String = code.substr(fragment, open - fragment)
	var rest: String = code.substr(close + 1)
	var guard := ""
	if emulate_cull:
		var mode_at: int = head.find("render_mode")
		if mode_at >= 0:
			var mode_end: int = head.find(";", mode_at)
			if mode_end < 0:
				return ""
			var modes: String = head.substr(0, mode_end)
			if modes.contains("cull_front"):
				guard = "if(FRONT_FACING){discard;}"
				modes = modes.replace("cull_front", "cull_disabled")
			elif modes.contains("cull_back"):
				guard = "if(!FRONT_FACING){discard;}"
				modes = modes.replace("cull_back", "cull_disabled")
			elif not modes.contains("cull_disabled"):
				guard = "if(!FRONT_FACING){discard;}"
				modes += ", cull_disabled"
			head = modes + head.substr(mode_end)
		else:
			# No render_mode: Godot's default is cull_back.
			var type_end: int = head.find(";", head.find("shader_type"))
			if type_end < 0:
				return ""
			guard = "if(!FRONT_FACING){discard;}"
			head = head.substr(0, type_end + 1) + " render_mode cull_disabled;" + head.substr(type_end + 1)
	var hints: String = lightmap_hints(code)
	return head + GLOBALS + BYTE + LIVE + helper(hints) + signature + "{" + guard + FRAGMENT_START + body + DEPTH_BRANCH + "}" + rest


## T takes the lightmap sampler's own hints (black by default instead of white), so a mipmapped lightmap
## gets a mipmapped T; V2 is linear without mipmaps.
static func helper(lightmap_sampler_hints: String) -> String:
	var t_hints: String = t_hints_for(lightmap_sampler_hints)
	var mipmapped: bool = lightmap_sampler_hints.contains("mipmap")
	var t_read: String = "textureGrad(sg_live_t,uv,sg_live_dx,sg_live_dy)" if mipmapped else "texture(sg_live_t,uv)"
	var derivatives: String = " vec2 sg_live_dx=dFdx(uv); vec2 sg_live_dy=dFdy(uv);" if mipmapped else ""
	return "uniform sampler2D sg_live_t : " + t_hints + ";\n" \
		+ "uniform sampler2D sg_live_v2 : hint_default_black, filter_linear, repeat_enable;\n" \
		+ "uniform float sg_live_t_scale = 0.0;\n" \
		+ "vec4 sg_live_lm(vec2 uv, vec3 wp, float ortho){ vec4 l=texture(lightmap_texture,uv);" + derivatives \
		+ " if(sg_live_ctl.x > 0.5 && ortho < 0.5){ float v=texture(sg_live_v2,uv).r;" \
		+ " if(v > 0.0){ float k=max(0.0, v - sg_live_test(wp));" \
		+ " if(k > 0.0){ vec3 t=" + t_read + ".rgb * sg_live_t_scale; l.rgb=max(l.rgb - t * k, vec3(0.0)); } } }" \
		+ " return l; }\n"


static func t_hints_for(lightmap_sampler_hints: String) -> String:
	if lightmap_sampler_hints.contains("hint_default_white"):
		return lightmap_sampler_hints.replace("hint_default_white", "hint_default_black")
	if lightmap_sampler_hints.contains("hint_default_black"):
		return lightmap_sampler_hints
	return "hint_default_black, " + lightmap_sampler_hints


## A grid-lit model shader with the depth branch closing its fragment function. "" for a shaded shader
## (the pass's black ambient would make it write black, "nothing here") and for alpha blending (it would
## blend the depth bytes with the clear colour; alpha-scissor discards before the branch, so it is fine).
static func caster_code(code: String) -> String:
	if is_variant(code):
		return ""
	if not code.contains("shader_type spatial") or not code.contains("unshaded"):
		return ""
	if code.contains("ALPHA") and not code.contains("ALPHA_SCISSOR_THRESHOLD"):
		return ""
	var fragment: int = code.find(FRAGMENT_HEAD)
	if fragment < 0:
		return ""
	var open: int = code.find("{", fragment)
	if open < 0:
		return ""
	var close: int = _matching_brace(code, open)
	if close < 0:
		return ""
	return code.substr(0, fragment) + CASTER_GLOBALS + BYTE + code.substr(fragment, close - fragment) + DEPTH_BRANCH + code.substr(close)


static func lightmap_hints(code: String) -> String:
	var pattern := RegEx.new()
	pattern.compile(LIGHTMAP_HINTS)
	var found: RegExMatch = pattern.search(code)
	if found == null:
		return DEFAULT_LIGHTMAP_HINTS
	return found.get_string(1)


## A material that samples its lightmap with mipmaps needs a mipmapped T.
static func lightmap_mipmapped(code: String) -> bool:
	return lightmap_hints(code).contains("mipmap")


static func _matching_brace(code: String, open: int) -> int:
	var depth := 0
	for index: int in range(open, code.length()):
		var character: String = code[index]
		if character == "{":
			depth += 1
		elif character == "}":
			depth -= 1
			if depth == 0:
				return index
	return -1


## "" when `product` has the product's shape, else why not. The pages themselves are `check_entry`'s.
static func check_product(product: Dictionary) -> String:
	var verdict: Variant = product.get("verdict")
	if not (verdict is String) or not (str(verdict) in [VERDICT_LIVE, VERDICT_WEAK_SUN]):
		return "verdict %s" % str(verdict)
	var t_scale: Variant = product.get("t_scale")
	if not (t_scale is float or t_scale is int):
		return "t_scale missing"
	var scale: float = float(t_scale)
	if not is_finite(scale) or scale < 0.0:
		return "t_scale %s" % str(t_scale)
	if not (product.get("pages") is Array):
		return "pages missing"
	for page: Variant in product["pages"] as Array:
		if not (page is Dictionary):
			return "a page is not a Dictionary"
	return ""


## "" when the textures can be made from `entry`, else why not.
static func check_entry(entry: Dictionary) -> String:
	if not (entry.get("key") is String):
		return "key missing"
	if not (entry.get("w") is int) or not (entry.get("h") is int):
		return "page size missing"
	var w: int = int(entry["w"])
	var h: int = int(entry["h"])
	if w <= 0 or h <= 0:
		return "page size %dx%d" % [w, h]
	var expected: Dictionary = {"t": w * h * 3, "v2": w * h * V2_SCALE * V2_SCALE}
	for field: String in ["t", "v2"]:
		if not (entry.get(field) is PackedByteArray):
			return "%s missing" % field
		var bytes: PackedByteArray = entry[field]
		if bytes.size() != int(expected[field]):
			return "%s is %d bytes, %dx%d needs %d" % [field, bytes.size(), w, h, int(expected[field])]
	return ""


## The textures are null unless "ok". Pass `mipmaps` when `lightmap_mipmapped` says so.
static func build_textures(entry: Dictionary, mipmaps: bool = false) -> Dictionary:
	var result: Dictionary = {"ok": false, "error": "", "t": null, "v2": null}
	var problem: String = check_entry(entry)
	if not problem.is_empty():
		result["error"] = problem
		return result
	var w: int = int(entry["w"])
	var h: int = int(entry["h"])
	var t_image: Image = Image.create_from_data(w, h, false, Image.FORMAT_RGB8, entry["t"] as PackedByteArray)
	var v2_image: Image = Image.create_from_data(w * V2_SCALE, h * V2_SCALE, false, Image.FORMAT_R8, entry["v2"] as PackedByteArray)
	if t_image == null or v2_image == null:
		result["error"] = "image creation failed"
		return result
	if mipmaps:
		t_image.generate_mipmaps()
	result["t"] = ImageTexture.create_from_image(t_image)
	result["v2"] = ImageTexture.create_from_image(v2_image)
	result["ok"] = true
	return result
