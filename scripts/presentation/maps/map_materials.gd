class_name MapMaterials
extends RefCounted
## Reads local restricted shader and image inputs at runtime only; no source asset is
## imported into the project or exported.

const PAK_ROOT := "res://assets/_restricted_upstream/sg_pak0"
const MAP_SOURCE_ROOT := "res://assets/_restricted_upstream/dm_xmas_source"
const IMAGE_EXTENSIONS = [".tga", ".png", ".jpg", ".jpeg"]
## shaderSort_t, tr_local.h:115-139, and ParseSort's names for it (tr_shader.c:1312-1338).
const SS_ENVIRONMENT := 2.0
const SS_OPAQUE := 3.0
const SS_DECAL := 4.0
const SS_SEE_THROUGH := 5.0
const SS_FOG := 7.0
const SS_BLEND0 := 9.0
const SORT_NAMES := {"portal": 1.0, "sky": 2.0, "opaque": 3.0, "decal": 4.0, "seethrough": 5.0, "banner": 6.0, "additive": 10.0, "nearest": 16.0, "underwater": 8.0}

var _roots: Array[String] = []
var _uses_default_roots := false
## Test-only: the original client's texture treatment on a reference capture.
var picmip: int = 0
var texture_filter: String = "filter_linear_mipmap_anisotropic"
## Images of a shader that declares `nopicmip`, which the original exempts from reduction.
var _nopicmip_images: Dictionary = {}
var _shader_data: Dictionary = {}
var _texture_cache: Dictionary = {}
var _stage_texture_cache: Dictionary = {}
var _external_lightmap_cache: Dictionary = {}
var _material_cache: Dictionary = {}
var _report := {
	"ok": true,
	"shader_files": [],
	"shader_count": 0,
	"resolved": [],
	"unresolved": [],
	"source_unavailable": [],
}

func _init(roots: Array[String] = []) -> void:
	_uses_default_roots = roots.is_empty()
	var default_roots: Array[String] = [PAK_ROOT, MAP_SOURCE_ROOT]
	_roots = default_roots if _uses_default_roots else roots.duplicate()
	# Roots are highest priority first.  Parse in reverse because later shader
	# declarations replace earlier aliases in the compact shader catalogue.
	for index: int in range(_roots.size() - 1, -1, -1):
		var root := _roots[index]
		if _root_is_available(root):
			_load_shader_files(root.path_join("scripts"))
		else:
			_record_unavailable_root(root)

func material_for(name: String) -> StandardMaterial3D:
	var key := _normalize(name)
	if _material_cache.has(key):
		return _material_cache[key] as StandardMaterial3D
	var material := StandardMaterial3D.new()
	material.roughness = 0.88
	material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	var surface := _surface_for(key)
	var classification := classify(key)
	if classification == "invisible_solid" or classification == "playerclip" or classification == "weaponclip" or classification == "ladder" or classification == "trigger":
		material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		material.albedo_color = Color(0.0, 0.0, 0.0, 0.0)
		_material_cache[key] = material
		return material
	var image_texture := _texture_for(key)
	if image_texture != null:
		material.albedo_texture = image_texture
		_report["resolved"].append(key)
	else:
		material.albedo_color = Color("#58605c")
		_record_unresolved(key)
	if _has_alpha_semantics(surface):
		material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		material.alpha_scissor_threshold = 0.5
		material.cull_mode = BaseMaterial3D.CULL_DISABLED
	elif _has_blend_semantics(surface):
		material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		material.cull_mode = BaseMaterial3D.CULL_DISABLED
		var representative := _representative_stage(surface)
		var additive := bool(representative.get("additive", false))
		if representative.is_empty() and str(surface.get("editor_image", "")).is_empty():
			additive = bool(surface.get("additive", false))
		if additive and bool((surface.get("parms", {}) as Dictionary).get("trans", false)):
			material.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
			material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_material_cache[key] = material
	return material

func classify(name: String) -> String:
	var key := _normalize(name)
	var parms: Dictionary = _surface_for(key).get("parms", {})
	if key == "common/trigger" or bool(parms.get("trigger", false)):
		return "trigger"
	if key == "common/weapclip" or bool(parms.get("weaponclip", false)):
		return "weaponclip"
	# `common/ladder` also declares playerclip; ladder semantics take precedence.
	if key == "common/ladder" or bool(parms.get("ladder", false)):
		return "ladder"
	if key == "common/clip" or bool(parms.get("playerclip", false)):
		return "playerclip"
	if bool(parms.get("sky", false)) or key.begins_with("sg_sky/"):
		return "sky"
	# Q3 compiler-only hints are discardable. `nodraw` alone is
	# not enough: caulk is solid and many clip surfaces include nodraw.
	if bool(parms.get("hint", false)) or bool(parms.get("skip", false)) or bool(parms.get("areaportal", false)) or bool(parms.get("clusterportal", false)):
		return "invisible"
	if key == "common/nodraw" or key == "common/hint":
		return "invisible"
	if bool(parms.get("nonsolid", false)) and bool(parms.get("nodraw", false)):
		return "invisible"
	if bool(parms.get("nonsolid", false)):
		return "nonsolid"
	if key == "common/caulk" or bool(parms.get("nodraw", false)):
		return "invisible_solid"
	return "visible"

func is_visible(name: String) -> bool:
	var classification := classify(name)
	return classification == "visible" or classification == "nonsolid"

func is_solid(name: String) -> bool:
	var classification := classify(name)
	return classification == "visible" or classification == "invisible_solid" or classification == "playerclip" or classification == "ladder" or classification == "sky"

func texture_size(name: String) -> Vector2:
	var texture := _texture_for(_normalize(name))
	if texture == null:
		return Vector2(128.0, 128.0)
	return Vector2(texture.get_width(), texture.get_height())

func get_report() -> Dictionary:
	return _report.duplicate(true)


## The ordered stages, lightmap stages left out.
func stage_data_for(name: String) -> Array:
	return (_surface_for(_normalize(name)).get("stages", []) as Array).duplicate(true)


## `position` is how many map stages precede the `$lightmap` stage. A compositor needs it
## wherever the lightmap is not the last multiply of an opaque surface.
func lightmap_stage_for(name: String) -> Dictionary:
	return (_surface_for(_normalize(name)).get("lightmap_stage", {}) as Dictionary).duplicate(true)


## The `deformVertexes` lines in authored order, each `{mode, values}`.
func deforms_for(name: String) -> Array:
	return (_surface_for(_normalize(name)).get("deforms", []) as Array).duplicate(true)


## Lightmap stages included. An empty `blend_func` declares none, which Q3 draws opaque.
func passes_for(name: String) -> Array:
	return (_surface_for(_normalize(name)).get("passes", []) as Array).duplicate(true)


func has_surface_parm(name: String, parm: String) -> bool:
	return bool((_surface_for(_normalize(name)).get("parms", {}) as Dictionary).get(parm.to_lower(), false))


## From `cull` (tr_shader.c ParseShader): "none" is CT_TWO_SIDED, "back" CT_BACK_SIDED, and
## "front" the CT_FRONT_SIDED a shader without the keyword gets.
func cull_for(name: String) -> String:
	return str(_surface_for(_normalize(name)).get("cull", "front"))


## `map $lightmap` or a Q3Map2 external lm_NNNN stage. Without one the original never applies a
## lightmap to the surface, whatever lightmap index the BSP gives it.
func has_lightmap_stage(name: String) -> bool:
	return bool(_surface_for(_normalize(name)).get("has_lightmap_stage", false))


func representative_rgb_gen(name: String) -> Dictionary:
	return (_representative_stage(_surface_for(_normalize(name))).get("rgb_gen", {}) as Dictionary).duplicate(true)


## FinishShader drops the index of a shader with no lightmap stage (tr_shader.c:2317-2324), and
## ComputeColors lights it by vertex or constant colour (tr_shade.c:813-836); design, "Ignored index".
## The vertex colours are already shifted by R_ColorShiftLightingBytes (tr_bsp.c:352, 419, 485).
func ignores_lightmap_index(name: String) -> bool:
	var surface := _surface_for(_normalize(name))
	if surface.is_empty() or bool(surface.get("has_lightmap_stage", false)):
		return false
	var mode := str((_representative_stage(surface).get("rgb_gen", {}) as Dictionary).get("mode", ""))
	return mode in ["vertex", "exactvertex", "const"]


## The faces a coplanar twin drawn later covers; `rows` in lump order (design, "Coplanar twins").
func covered_twins(name: String, rows: Array[Dictionary]) -> PackedInt32Array:
	var result := PackedInt32Array()
	if cull_for(name) != "none" or not has_lightmap_stage(name):
		return result
	var passes := passes_for(name)
	if passes.is_empty() or _blends(passes[0] as Dictionary):
		return result
	var created: Dictionary = {}
	for index: int in rows.size():
		var lightmap := maxi(int(rows[index]["lightmap"]), -1)
		if not created.has(lightmap):
			created[lightmap] = index
	var lit: Dictionary = {}
	for row: Dictionary in rows:
		if int(row["lightmap"]) < 0:
			continue
		var positions: PackedVector3Array = row["positions"]
		var st: PackedVector2Array = row["st"]
		for at: int in positions.size():
			var key := [positions[at], st[at]]
			if not lit.has(key):
				lit[key] = []
			(lit[key] as Array).append(row)
	var by_vertex_order: int = created.get(-1, -1)
	for row: Dictionary in rows:
		if int(row["lightmap"]) >= 0:
			continue
		var positions: PackedVector3Array = row["positions"]
		var st: PackedVector2Array = row["st"]
		var covered := not positions.is_empty()
		for at: int in range(0, positions.size(), 3):
			var winner := false
			for candidate: Variant in lit.get([positions[at], st[at]], []):
				var other := candidate as Dictionary
				if int(created[int(other["lightmap"])]) < by_vertex_order:
					continue
				if _holds(other, positions[at + 1], st[at + 1]) and _holds(other, positions[at + 2], st[at + 2]):
					winner = true
					break
			if not winner:
				covered = false
				break
		if covered:
			result.append(int(row["id"]))
	return result


static func _holds(row: Dictionary, position: Vector3, st: Vector2) -> bool:
	var positions: PackedVector3Array = row["positions"]
	var coordinates: PackedVector2Array = row["st"]
	for at: int in positions.size():
		if positions[at] == position and coordinates[at] == st:
			return true
	return false


## A stage ParseStage leaves blended; `GL_ONE GL_ZERO` it turns back into none (tr_shader.c:1059-1066).
static func _blends(stage: Dictionary) -> bool:
	var factors: Array = stage.get("blend_func", [])
	return not factors.is_empty() and factors != ["gl_one", "gl_zero"]


## shader.sort as FinishShader leaves it (tr_shader.c:2171-2172, 2178-2179, 2282-2287, 2297-2298,
## 2333-2334). A name with no script gets R_FindShader's implicit opaque stages.
func sort_for(name: String) -> float:
	var surface := _surface_for(_normalize(name))
	if surface.is_empty():
		return SS_OPAQUE
	if not str(surface.get("sky_box", "")).is_empty():
		return SS_ENVIRONMENT
	var passes: Array = surface.get("passes", [])
	if passes.is_empty():
		return SS_FOG
	var sort := float(surface.get("sort", 0.0))
	if sort == 0.0 and bool(surface.get("polygon_offset", false)):
		sort = SS_DECAL
	if sort == 0.0 and _blends(passes[0] as Dictionary):
		sort = SS_SEE_THROUGH if bool((passes[0] as Dictionary).get("depth_write", false)) else SS_BLEND0
	return SS_OPAQUE if sort == 0.0 else sort


## `equal`/`le` are GeneratePermanentShader's FP_EQUAL/FP_LE (tr_shader.c:2026-2030), else adjustColorsForFog
## (tr_shader.c:2264-2276). `unmodelled` is fog the original draws and map_fog_stages.gd does not.
func fog_treatment_for(name: String) -> String:
	var sort := sort_for(name)
	var passes := passes_for(name)
	if sort <= SS_OPAQUE:
		if not passes.is_empty() and _blends(passes[0] as Dictionary):
			return "unmodelled"
		return "equal"
	if has_surface_parm(name, "fog"):
		return "le" if passes.is_empty() else "unmodelled"
	if passes.is_empty() or not _blends(passes[0] as Dictionary):
		return ""
	if passes.size() > 1:
		return "unmodelled"
	var factors: Array = (passes[0] as Dictionary).get("blend_func", [])
	if factors == ["gl_one", "gl_one"] or factors == ["gl_zero", "gl_one_minus_src_color"]:
		return "modulate_rgb"
	if factors == ["gl_src_alpha", "gl_one_minus_src_alpha"]:
		return "modulate_alpha"
	if factors == ["gl_one", "gl_one_minus_src_alpha"]:
		return "modulate_rgba"
	# "we can't adjust this one correctly, so it won't be exactly correct in fog"
	return ""


## `fogParms ( r g b ) depthForOpaque` (tr_shader.c:1565-1577), `{color, depth}`; empty when
## the shader declares none, which R_LoadFogs reads as black and a depth of 1.
func fog_parms_for(name: String) -> Dictionary:
	return (_surface_for(_normalize(name)).get("fog_parms", {}) as Dictionary).duplicate(true)


func sky_box_for(name: String) -> String:
	return str(_surface_for(_normalize(name)).get("sky_box", ""))


## As tr_shader.c ParseSkyParms reads it: `atof`, so `-` is 0, and 0 becomes 512. 0.0 when the
## token is missing, where ParseSkyParms stops before the shader becomes a sky at all. Every parsed
## sky so draws its stages as a cloud layer (tr_sky.c R_BuildCloudData skips only a zero height).
func sky_cloud_height_for(name: String) -> float:
	var token := str(_surface_for(_normalize(name)).get("sky_cloud_height", ""))
	if token.is_empty():
		return 0.0
	var height := token.to_float()
	return 512.0 if is_zero_approx(height) else height


## The exact stage image, bypassing representative-stage selection.
func texture_for_stage(map_name: String) -> Texture2D:
	var key := _normalize(map_name)
	if _stage_texture_cache.has(key):
		return _stage_texture_cache[key] as Texture2D
	var image_path := _find_image(map_name)
	if image_path.is_empty():
		_stage_texture_cache[key] = null
		return null
	# Read from `res://`, never a globalized copy: an exported package has no such disk path.
	var image := Image.load_from_file(image_path)
	if image == null or image.is_empty():
		_stage_texture_cache[key] = null
		return null
	if not _nopicmip_images.has(key):
		_reduce_like_original(image)
	image.generate_mipmaps()
	var texture := ImageTexture.create_from_image(image)
	_stage_texture_cache[key] = texture
	return texture

## Per-map lanes hold only `textures/`, `models/` and `maps/`, while the client finds effect
## images such as `wqfx/flare` anywhere in its search path.
func texture_for_stage_or_pak(map_name: String) -> Texture2D:
	var found := texture_for_stage(map_name)
	if found != null or _roots.has(PAK_ROOT):
		return found
	var key := _normalize(map_name)
	var saved_roots := _roots
	_roots = [PAK_ROOT]
	_stage_texture_cache.erase(key)
	found = texture_for_stage(map_name)
	_roots = saved_roots
	return found

## As R_FindShader resolves an MD3 shader name: a scripted shader's stage image, else the image
## of that name. Model shaders often carry an extension and backslashes; both are normalised away.
func model_texture_for(name: String) -> Texture2D:
	var key := _normalize(name)
	var found := _texture_for(key)
	if found != null or _roots.has(PAK_ROOT):
		return found
	var saved_roots := _roots
	_roots = [PAK_ROOT]
	_texture_cache.erase(key)
	found = _texture_for(key)
	_roots = saved_roots
	return found

## A Q3Map2 `-external` `maps/<bsp>/lm_NNNN` stage. The original loads it through R_FindImageFile
## like any stage map (tr_shader.c ParseStage), so it is mipmapped and picmip reduced.
func external_lightmap_for(name: String) -> Texture2D:
	var surface := _surface_for(_normalize(name))
	var image_name := str(surface.get("external_lightmap", ""))
	if image_name.is_empty():
		return null
	var key := _normalize(image_name)
	if _external_lightmap_cache.has(key):
		return _external_lightmap_cache[key] as Texture2D
	var image_path := ""
	for root: String in _roots:
		for extension: String in IMAGE_EXTENSIONS:
			image_path = _case_preserved_path(root, key + extension)
			if not image_path.is_empty():
				break
		if not image_path.is_empty():
			break
	var texture: ImageTexture = null
	if not image_path.is_empty():
		var image := Image.load_from_file(image_path)
		if image != null and not image.is_empty():
			if not bool(surface.get("nopicmip", false)):
				_reduce_like_original(image)
			image.generate_mipmaps()
			texture = ImageTexture.create_from_image(image)
	_external_lightmap_cache[key] = texture
	return texture

func _texture_for(key: String) -> ImageTexture:
	if _texture_cache.has(key):
		return _texture_cache[key] as ImageTexture
	var surface := _surface_for(key)
	var candidates := _representative_candidates(surface)
	if candidates.is_empty():
		candidates.append(key)
	for candidate: String in candidates:
		var image_path := _find_image(candidate)
		if image_path.is_empty():
			continue
		var image := Image.load_from_file(image_path)
		if image == null or image.is_empty():
			continue
		if not bool(surface.get("nopicmip", false)):
			_reduce_like_original(image)
		image.generate_mipmaps()
		var texture := ImageTexture.create_from_image(image)
		_texture_cache[key] = texture
		return texture
	_texture_cache[key] = null
	return null

func _find_image(candidate: String) -> String:
	var normalized := _normalize(candidate)
	if normalized.is_empty() or normalized.begins_with("$") or _is_baked_lightmap(normalized):
		return ""
	var relatives: Array[String] = []
	if normalized.begins_with("models/") or normalized.begins_with("gfx/") or normalized.begins_with("maps/"):
		relatives.append(normalized)
	else:
		relatives.append("textures/" + normalized)
		# A root-relative image, tried inside each root so root priority beats a lower root's textures/.
		relatives.append(normalized)
	for root: String in _roots:
		for relative: String in relatives:
			for extension: String in IMAGE_EXTENSIONS:
				var path := _case_preserved_path(root, relative + extension)
				if not path.is_empty():
					return path
	return ""

func _case_preserved_path(root: String, relative: String) -> String:
	var directory := root
	var parts := relative.split("/", false)
	for part: String in parts:
		var access := DirAccess.open(directory)
		if access == null:
			return ""
		access.list_dir_begin()
		var found := ""
		var entry := access.get_next()
		while not entry.is_empty():
			if entry.to_lower() == part.to_lower():
				found = entry
				break
			entry = access.get_next()
		access.list_dir_end()
		if found.is_empty():
			return ""
		directory = directory.path_join(found)
	return directory if FileAccess.file_exists(directory) else ""

func _surface_for(key: String) -> Dictionary:
	return _shader_data.get(key, {}) as Dictionary

func _load_shader_files(directory: String) -> void:
	if not DirAccess.dir_exists_absolute(directory):
		_report["source_unavailable"].append(directory)
		_report["ok"] = false
		return
	var dir := DirAccess.open(directory)
	if dir == null:
		_report["source_unavailable"].append(directory)
		_report["ok"] = false
		return
	dir.list_dir_begin()
	var filename := dir.get_next()
	while not filename.is_empty():
		if not dir.current_is_dir() and filename.to_lower().ends_with(".shader"):
			var path := directory.path_join(filename)
			# Some scripts are CP-1252 in their comments; the grammar read here is ASCII.
			_parse_shader_text(FileAccess.get_file_as_bytes(path).get_string_from_ascii())
			_report["shader_files"].append(path)
		filename = dir.get_next()
	dir.list_dir_end()
	_report["shader_count"] = _shader_data.size()

func _root_is_available(root: String) -> bool:
	return not root.is_empty() and DirAccess.dir_exists_absolute(root)

func _record_unavailable_root(root: String) -> void:
	# Default roots report their scripts directory; an explicit root reports itself.
	var diagnostic := root.path_join("scripts") if _uses_default_roots else root
	if not (_report["source_unavailable"] as Array).has(diagnostic):
		_report["source_unavailable"].append(diagnostic)
	_report["ok"] = false

func _parse_shader_text(text: String) -> void:
	var active_name := ""
	var depth := 0
	var lightmap_stage := false
	var stage_maps: Array = []
	var stage_blend := false
	var stage_additive := false
	var stage_alpha_func := false
	var stage_depth_write := false
	var stage_environment := false
	var stage_blend_source := ""
	var stage_blend_destination := ""
	var stage_tc_mods: Array = []
	var stage_frames: Array[String] = []
	var stage_frame_rate := 0.0
	var stage_rgb_gen: Dictionary = {}
	var stage_alpha_gen: Dictionary = {}
	var stage_tc_vector: Array = []
	var stage_is_lightmap := false
	var stage_raw_blend_source := ""
	var stage_raw_blend_destination := ""
	var stage_blend_func: Array = []
	var stage_alpha_func_mode := ""
	var stage_depth_func := ""
	var stage_tc_gen := ""
	var stage_clamp := false
	var stage_image := ""
	var active: Dictionary = {}
	for raw_line: String in text.split("\n"):
		var line := raw_line.split("//", true, 1)[0].replace("\t", " ").strip_edges()
		if line.is_empty():
			continue
		if active_name.is_empty() and line != "{" and not line.begins_with("}"):
			active_name = _normalize(line.split(" ", false)[0])
			continue
		if line == "{":
			depth += 1
			lightmap_stage = false
			if depth == 2:
				stage_maps = []
				stage_blend = false
				stage_additive = false
				stage_alpha_func = false
				stage_depth_write = false
				stage_environment = false
				stage_blend_source = ""
				stage_blend_destination = ""
				stage_tc_mods = []
				stage_frames = []
				stage_frame_rate = 0.0
				stage_rgb_gen = {}
				stage_alpha_gen = {}
				stage_tc_vector = []
				stage_is_lightmap = false
				stage_raw_blend_source = ""
				stage_raw_blend_destination = ""
				stage_blend_func = []
				stage_alpha_func_mode = ""
				stage_depth_func = ""
				stage_tc_gen = ""
				stage_clamp = false
				stage_image = ""
			continue
		if line == "}":
			if depth == 2 and stage_is_lightmap and not active.has("lightmap_stage"):
				active["lightmap_stage"] = {"position": (active.get("stages", []) as Array).size(), "blend_source": stage_raw_blend_source, "blend_destination": stage_raw_blend_destination}
			if depth == 2 and (not stage_maps.is_empty() or lightmap_stage):
				var passes: Array = active.get("passes", [])
				var pass_data := {"blend_func": stage_blend_func.duplicate(), "alpha_func_mode": stage_alpha_func_mode, "depth_func": stage_depth_func, "depth_write": stage_depth_write, "tc_gen": stage_tc_gen, "tc_mods": stage_tc_mods.duplicate(true), "clamp": stage_clamp, "rgb_gen": stage_rgb_gen.duplicate(true), "alpha_gen": stage_alpha_gen.duplicate(true)}
				if lightmap_stage:
					pass_data["lightmap"] = true
					pass_data["image"] = stage_image
				else:
					var stage_data := {"maps": stage_maps.duplicate(), "blend": stage_blend, "additive": stage_additive, "alpha_func": stage_alpha_func, "depth_write": stage_depth_write, "environment": stage_environment, "blend_source": stage_blend_source, "blend_destination": stage_blend_destination, "tc_mods": stage_tc_mods.duplicate(true), "frames": stage_frames.duplicate(), "frame_rate": stage_frame_rate, "rgb_gen": stage_rgb_gen.duplicate(true), "alpha_gen": stage_alpha_gen.duplicate(true), "tc_vector": stage_tc_vector.duplicate(true), "after_lightmap": bool(active.get("has_lightmap_stage", false))}
					var stages: Array = active.get("stages", [])
					stages.append(stage_data)
					active["stages"] = stages
					pass_data.merge(stage_data)
				passes.append(pass_data)
				active["passes"] = passes
			depth -= 1
			if depth <= 0 and not active_name.is_empty():
				if bool(active.get("nopicmip", false)):
					for image_name: Variant in active.get("maps", []):
						_nopicmip_images[_normalize(str(image_name))] = true
				_shader_data[active_name] = active
				active_name = ""
				active = {}
				depth = 0
			continue
		if active_name.is_empty():
			continue
		var words := line.split(" ", false)
		var directive := str(words[0]).to_lower()
		if directive == "depthwrite":
			if depth == 2:
				stage_depth_write = true
			continue
		if directive == "nopicmip" and depth == 1:
			active["nopicmip"] = true
			continue
		if directive == "polygonoffset" and depth == 1:
			active["polygon_offset"] = true
			continue
		if words.size() < 2:
			continue
		if directive == "sort" and depth == 1:
			var sort_word := str(words[1]).to_lower()
			active["sort"] = float(SORT_NAMES.get(sort_word, sort_word.to_float()))
			continue
		if directive == "fogparms" and depth == 1:
			var fog_numbers: Array[float] = []
			for index: int in range(1, words.size()):
				var fog_word := str(words[index]).replace("(", "").replace(")", "")
				if fog_word.is_valid_float():
					fog_numbers.append(fog_word.to_float())
			if fog_numbers.size() >= 3:
				active["fog_parms"] = {"color": [fog_numbers[0], fog_numbers[1], fog_numbers[2]], "depth": fog_numbers[3] if fog_numbers.size() > 3 else 0.0}
			continue
		if directive == "blendfunc" and depth == 2:
			stage_raw_blend_source = _blend_source(words)
			stage_raw_blend_destination = _blend_destination(words)
		if directive == "deformvertexes" and depth == 1:
			var deform_values: Array[String] = []
			for index: int in range(2, words.size()):
				deform_values.append(str(words[index]))
			var deforms: Array = active.get("deforms", [])
			deforms.append({"mode": str(words[1]).to_lower(), "values": deform_values})
			active["deforms"] = deforms
		if directive == "surfaceparm":
			var parms: Dictionary = active.get("parms", {})
			parms[str(words[1]).to_lower()] = true
			active["parms"] = parms
		elif directive == "skyparms" and depth == 1:
			active["sky_box"] = str(words[1])
			if words.size() >= 3:
				active["sky_cloud_height"] = str(words[2])
		elif directive == "cull" and depth == 1:
			active["cull"] = _cull_from(str(words[1]))
		elif directive == "depthfunc" and depth == 2:
			stage_depth_func = str(words[1]).to_lower()
		elif directive == "map" or directive == "clampmap":
			var image_name := str(words[1])
			lightmap_stage = image_name.begins_with("$") or _is_baked_lightmap(image_name)
			if depth == 2 and image_name.to_lower() == "$lightmap":
				stage_is_lightmap = true
			if depth == 2 and (image_name.to_lower() == "$lightmap" or _is_baked_lightmap(image_name)):
				active["has_lightmap_stage"] = true
			if depth == 2:
				stage_image = image_name
				stage_clamp = directive == "clampmap"
			if depth == 2 and _is_baked_lightmap(image_name):
				active["external_lightmap"] = image_name
			if not image_name.begins_with("$") and not _is_baked_lightmap(image_name):
				var maps: Array = active.get("maps", [])
				maps.append(image_name)
				active["maps"] = maps
				if depth == 2:
					stage_maps.append(image_name)
		elif directive == "animmap" and words.size() >= 3:
			var animated_maps: Array = active.get("maps", [])
			animated_maps.append(str(words[2]))
			active["maps"] = animated_maps
			if depth == 2:
				stage_maps.append(str(words[2]))
				# `maps` keeps the first frame for single-texture callers.
				stage_frame_rate = str(words[1]).to_float()
				stage_frames.clear()
				for index: int in range(2, words.size()):
					stage_frames.append(str(words[index]))
		elif directive == "rgbgen" and depth == 2:
			stage_rgb_gen = _wave_from(words, 1)
		elif directive == "alphagen" and depth == 2:
			stage_alpha_gen = _wave_from(words, 1)
		elif directive == "qer_editorimage":
			active["editor_image"] = str(words[1])
		elif directive == "alphafunc":
			active["alpha_func"] = true
			if depth == 2:
				stage_alpha_func = true
				stage_alpha_func_mode = str(words[1]).to_lower()
		elif directive == "tcgen" and depth == 2:
			stage_tc_gen = str(words[1]).to_lower()
			stage_environment = str(words[1]).to_lower().begins_with("environment")
			if str(words[1]).to_lower() == "vector":
				stage_tc_vector = _tc_vector_from(words)
		elif directive == "tcmod" and depth == 2:
			var mode := str(words[1]).to_lower()
			var values: Array[String] = []
			for index: int in range(2, words.size()):
				values.append(str(words[index]))
			stage_tc_mods.append({"mode": mode, "values": values})
		elif directive == "blendfunc" and depth == 2 and stage_blend_func.is_empty() and not _blend_source(words).is_empty():
			# Raw factors for every stage, lightmaps included; the flags below stay narrower.
			stage_blend_func = [_blend_source(words), _blend_destination(words)]
		if directive == "blendfunc" and not lightmap_stage and _is_transparent_blend(words):
			active["blend"] = true
			if depth == 2:
				stage_blend = true
				stage_blend_source = _blend_source(words)
				stage_blend_destination = _blend_destination(words)
			if words.size() >= 3 and words[1].to_lower() == "gl_one" and words[2].to_lower() == "gl_one":
				active["additive"] = true
				if depth == 2:
					stage_additive = true
			elif words.size() == 2 and words[1].to_lower() == "add":
				active["additive"] = true
				if depth == 2:
					stage_additive = true

## tr_image.c Upload32 with `r_roundImagesDown`: the power of two at or below, shifted right by
## `r_picmip`. The original never reduces BSP lightmaps, and neither does this.
func _reduce_like_original(image: Image) -> void:
	if picmip <= 0:
		return
	var width := maxi(1, _power_of_two_at_or_below(image.get_width()) >> picmip)
	var height := maxi(1, _power_of_two_at_or_below(image.get_height()) >> picmip)
	if width != image.get_width() or height != image.get_height():
		image.resize(width, height, Image.INTERPOLATE_BILINEAR)


static func _power_of_two_at_or_below(value: int) -> int:
	var result := 1
	while result * 2 <= value:
		result *= 2
	return result


## `tcGen vector ( sx sy sz ) ( tx ty tz )`: UVs are source-space dot products with the two vectors.
func _tc_vector_from(words: PackedStringArray) -> Array:
	var numbers: Array[float] = []
	for index: int in range(2, words.size()):
		var word := str(words[index]).replace("(", "").replace(")", "")
		if word.is_empty():
			continue
		if not word.is_valid_float():
			return []
		numbers.append(word.to_float())
	if numbers.size() != 6:
		return []
	return [[numbers[0], numbers[1], numbers[2]], [numbers[3], numbers[4], numbers[5]]]


## An unrecognised generator is still reported by name, so a caller can decline to composite
## rather than composite it wrongly.
func _wave_from(words: PackedStringArray, start: int) -> Dictionary:
	if words.size() <= start:
		return {}
	var mode := str(words[start]).to_lower()
	if mode == "const":
		# `alphaGen const <a>` and `rgbGen const ( <r> <g> <b> )` (tr_shader.c ParseStage).
		var values: Array[float] = []
		for index: int in range(start + 1, words.size()):
			var word := str(words[index]).replace("(", "").replace(")", "")
			if word.is_valid_float():
				values.append(word.to_float())
		if values.size() >= 3:
			return {"mode": mode, "color": [values[0], values[1], values[2]]}
		if values.size() == 1:
			return {"mode": mode, "value": values[0]}
		return {"mode": mode}
	if mode != "wave" or words.size() < start + 6:
		return {"mode": mode}
	var numbers: Array[float] = []
	for index: int in range(start + 2, start + 6):
		numbers.append(str(words[index]).to_float())
	return {
		"mode": "wave",
		"wave": str(words[start + 1]).to_lower(),
		"base": numbers[0],
		"amplitude": numbers[1],
		"phase": numbers[2],
		"frequency": numbers[3],
	}


static func _cull_from(word: String) -> String:
	var value := word.to_lower()
	if value in ["none", "twosided", "disable"]:
		return "none"
	if value in ["back", "backside", "backsided"]:
		return "back"
	# The original warns about anything else and keeps its front-sided default.
	return "front"


func _normalize(name: String) -> String:
	var value := name.strip_edges().replace("\\", "/").to_lower()
	if value.begins_with("textures/"):
		value = value.trim_prefix("textures/")
	for extension: String in IMAGE_EXTENSIONS:
		if value.ends_with(extension):
			value = value.trim_suffix(extension)
	return value

func _is_baked_lightmap(name: String) -> bool:
	var normalized := _normalize(name)
	if not normalized.begins_with("maps/"):
		return false
	var parts := normalized.split("/", false)
	return parts.size() >= 3 and parts[parts.size() - 1].begins_with("lm_")

func _has_alpha_semantics(surface: Dictionary) -> bool:
	return bool(surface.get("alpha_func", false))

func _has_blend_semantics(surface: Dictionary) -> bool:
	if bool((surface.get("parms", {}) as Dictionary).get("trans", false)):
		return true
	var representative := _representative_stage(surface)
	if not representative.is_empty():
		# Only the first usable diffuse stage is drawn: a later overlay must not turn that
		# opaque base into alpha geometry, which would expose its transparent pixels.
		return bool(representative.get("blend", false))
	return bool(surface.get("blend", false))

func _representative_stage(surface: Dictionary) -> Dictionary:
	var first_diffuse := {}
	for raw_stage: Variant in surface.get("stages", []):
		var stage := raw_stage as Dictionary
		if (stage.get("maps", []) as Array).is_empty():
			continue
		if bool(stage.get("alpha_func", false)) or bool(stage.get("depth_write", false)):
			return stage
		if first_diffuse.is_empty():
			first_diffuse = stage
	for raw_stage: Variant in surface.get("stages", []):
		var stage := raw_stage as Dictionary
		if not (stage.get("maps", []) as Array).is_empty() and not bool(stage.get("environment", false)):
			return stage
	return {}

func _representative_candidates(surface: Dictionary) -> Array:
	var candidates: Array = []
	var representative := _representative_stage(surface)
	if not representative.is_empty():
		candidates.append_array(representative.get("maps", []))
	var editor_image := str(surface.get("editor_image", ""))
	if not editor_image.is_empty() and not candidates.has(editor_image):
		candidates.append(editor_image)
	for candidate: String in surface.get("maps", []):
		if not candidates.has(candidate):
			candidates.append(candidate)
	return candidates

func _is_transparent_blend(words: PackedStringArray) -> bool:
	if words.size() < 3:
		return words.size() == 2 and words[1].to_lower() in ["add", "blend"]
	var source := str(words[1]).to_lower()
	var destination := str(words[2]).to_lower()
	# Q3's common lightmap/modulation and opaque base-stage modes must not turn an
	# otherwise opaque material transparent merely because the shader has stages.
	return not ((source == "gl_dst_color" and destination == "gl_zero") or (source == "gl_one" and destination == "gl_zero"))


func _blend_source(words: PackedStringArray) -> String:
	if words.size() == 2:
		match str(words[1]).to_lower():
			"add": return "gl_one"
			"blend": return "gl_src_alpha"
			"filter": return "gl_dst_color"
		return ""
	return str(words[1]).to_lower() if words.size() >= 3 else ""


func _blend_destination(words: PackedStringArray) -> String:
	if words.size() == 2:
		match str(words[1]).to_lower():
			"add": return "gl_one"
			"blend": return "gl_one_minus_src_alpha"
			"filter": return "gl_zero"
		return ""
	return str(words[2]).to_lower() if words.size() >= 3 else ""

func _record_unresolved(key: String) -> void:
	if not (_report["unresolved"] as Array).has(key):
		_report["unresolved"].append(key)
