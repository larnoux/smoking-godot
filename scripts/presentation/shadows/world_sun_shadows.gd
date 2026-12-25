extends RefCounted
## Attach after the capsule hook and only while the pass owns the shader globals.
## Convert all receivers together and release them before the pass.

const SunShadowShader = preload("res://scripts/presentation/shadows/sun_shadow_shader.gd")
const SunShadowPass = preload("res://scripts/presentation/shadows/sun_shadow_pass.gd")

const SKIP_NOT_SHADER := "not_shader_material"
const SKIP_NO_SHADER := "shader_missing"
const SKIP_NO_LIGHTMAP_READ := "no_lightmap_read"
const SKIP_VARIANT := "already_variant"
const SKIP_NO_GLOBALS := "globals_missing"
const UNBUDGETED := 1 << 62

## Material instance id -> {"material", "page", "base", "variant"}.
var _records: Dictionary = {}
## "<cull>:<base code>" -> the variant Shader made from it.
var _variants: Dictionary = {}
## Page index -> {"entry": the product page, "v2": Texture, "t": {mipmapped: Texture}}.
var _pages: Dictionary = {}
var _t_scale: float = 0.0
var _verdict: String = ""
var _skipped: Dictionary = {}
var _suspended: bool = false
var _emulate_cull: bool = false
var _last_error: String = ""
var _staging: bool = false
var _stage_verdict: String = ""
var _stage_t_scale: float = 0.0
var _stage_bindings: Array[Dictionary] = []
var _stage_entries: Dictionary = {}
var _stage_needs: Dictionary = {}
var _stage_pending: Array[int] = []
var _stage_built: Dictionary = {}
var _stage_total: int = 0
var _stage_error: String = ""


## `stage`, `stage_step` and `commit_staged` in one call. Applying again to a converted material only
## sets its parameters again.
func apply(bindings: Array[Dictionary], product: Dictionary, emulate_cull: bool = false, page_keys: Array = []) -> Dictionary:
	var problem: String = stage(bindings, product, page_keys)
	if not problem.is_empty():
		return _refuse(problem)
	while not stage_step(UNBUDGETED):
		pass
	return commit_staged(emulate_cull)


## Checks everything and lists the pages still to build; changes no material. "" or why not, with
## nothing staged. Drops whatever was staged before.
func stage(bindings: Array[Dictionary], product: Dictionary, page_keys: Array = []) -> String:
	cancel_staged()
	var shape: String = SunShadowShader.check_product(product)
	if not shape.is_empty():
		return _stage_refused("product: " + shape)
	var verdict: String = str(product["verdict"])
	if verdict == SunShadowShader.VERDICT_WEAK_SUN:
		_stage_verdict = verdict
		_staging = true
		return ""
	var pages: Array = product["pages"]
	var by_key: Dictionary = {}
	if not page_keys.is_empty():
		for index: int in pages.size():
			var key: Variant = (pages[index] as Dictionary).get("key")
			if not (key is String):
				return _stage_refused("product page %d has no key" % index)
			if by_key.has(key):
				return _stage_refused("product pages %d and %d share the key %s" % [int(by_key[key]), index, str(key)])
			by_key[key] = index
	var entries: Dictionary = {}
	var needs: Dictionary = {}
	for binding: Dictionary in bindings:
		if not (binding.get("page") is int):
			return _stage_refused("a binding has no page index")
		var page: int = int(binding["page"])
		if not entries.has(page):
			var at: int = page
			if not page_keys.is_empty():
				if page < 0 or page >= page_keys.size():
					return _stage_refused("page %d is outside the %d page keys" % [page, page_keys.size()])
				var key: String = _key_of(page_keys[page])
				if not by_key.has(key):
					return _stage_refused("page %d (key %s) has no product page" % [page, key])
				at = int(by_key[key])
			elif page < 0 or page >= pages.size():
				return _stage_refused("page %d is outside the product's %d pages" % [page, pages.size()])
			var entry: Dictionary = pages[at]
			var problem: String = SunShadowShader.check_entry(entry)
			if not problem.is_empty():
				return _stage_refused("page %d: %s" % [page, problem])
			entries[page] = entry
			needs[page] = {}
		var entry_now: Dictionary = entries[page]
		var material := binding.get("material") as ShaderMaterial
		if material == null:
			continue
		var lightmap := material.get_shader_parameter("lightmap_texture") as Texture2D
		if lightmap != null and (lightmap.get_width() != int(entry_now["w"]) or lightmap.get_height() != int(entry_now["h"])):
			return _stage_refused("page %d is %dx%d but a material bound to it reads a %dx%d lightmap" % [
				page, int(entry_now["w"]), int(entry_now["h"]), lightmap.get_width(), lightmap.get_height()])
		if material.shader != null:
			(needs[page] as Dictionary)[SunShadowShader.lightmap_mipmapped(material.shader.code)] = true
	for page: int in entries:
		var entry: Dictionary = entries[page]
		var wanted: Dictionary = needs[page]
		if _pages.has(page) and is_same((_pages[page] as Dictionary)["entry"], entry):
			var held: Dictionary = (_pages[page] as Dictionary)["t"]
			var missing := false
			for mipmaps: bool in wanted:
				if not held.has(mipmaps):
					missing = true
			if not missing:
				continue
		_stage_pending.append(page)
	_stage_verdict = verdict
	_stage_t_scale = float(product["t_scale"])
	_stage_bindings.assign(bindings)
	_stage_entries = entries
	_stage_needs = needs
	_stage_total = _stage_pending.size()
	_staging = true
	return ""


## At least one page per call, so a budget of 0 means one page; changes no material. True when nothing
## is left to make, a failed page included (then `commit_staged` refuses).
func stage_step(budget_usec: int) -> bool:
	if not _staging:
		return true
	var started: int = Time.get_ticks_usec()
	while not _stage_pending.is_empty():
		var page: int = _stage_pending[0]
		var built: Dictionary = _build_page(_stage_entries[page] as Dictionary, _stage_needs[page] as Dictionary)
		if not str(built.get("error", "")).is_empty():
			_stage_error = "page %d: %s" % [page, str(built["error"])]
			_stage_pending.clear()
			_stage_built.clear()
			return true
		_stage_built[page] = built
		_stage_pending.remove_at(0)
		if Time.get_ticks_usec() - started >= budget_usec:
			break
	return _stage_pending.is_empty()


## [pages built, pages to build].
func staged_progress() -> Array:
	return [_stage_built.size(), _stage_total]


func is_staging() -> bool:
	return _staging


## Nothing had changed on any material, so nothing changes back.
func cancel_staged() -> void:
	_staging = false
	_stage_verdict = ""
	_stage_t_scale = 0.0
	_stage_bindings.clear()
	_stage_entries = {}
	_stage_needs = {}
	_stage_pending.clear()
	_stage_built.clear()
	_stage_total = 0
	_stage_error = ""


## Refuses, changing nothing, unless every staged page is built. A staged "weak_sun" product gives back
## everything this hook held and converts nothing.
func commit_staged(emulate_cull: bool = false) -> Dictionary:
	if not _staging:
		return _refuse("nothing is staged")
	if not _stage_error.is_empty():
		var failure: String = _stage_error
		cancel_staged()
		return _refuse(failure)
	if not _stage_pending.is_empty():
		return _refuse("%d staged pages are not built yet" % _stage_pending.size())
	var verdict: String = _stage_verdict
	if verdict == SunShadowShader.VERDICT_WEAK_SUN:
		cancel_staged()
		release()
		_verdict = verdict
		return {"applied": 0, "skipped": {}, "error": "", "verdict": verdict}
	var bindings: Array[Dictionary] = []
	bindings.assign(_stage_bindings)
	var built: Dictionary = _stage_built.duplicate()
	var entries: Dictionary = _stage_entries
	var t_scale: float = _stage_t_scale
	cancel_staged()
	_last_error = ""
	_verdict = verdict
	_t_scale = t_scale
	for page: int in built:
		var fresh: Dictionary = built[page]
		if _pages.has(page) and is_same((_pages[page] as Dictionary)["entry"], fresh["entry"]):
			# More T variants for a page already held: keep what it had.
			var held: Dictionary = (_pages[page] as Dictionary)["t"]
			var added: Dictionary = fresh["t"]
			for mipmaps: bool in added:
				held[mipmaps] = added[mipmaps]
		else:
			_pages[page] = fresh
	for page: int in entries:
		if not _pages.has(page):
			_pages[page] = {"entry": entries[page], "v2": null, "t": {}}
	# A different cull setting remakes the converted materials' variants; an apply while
	# suspended resumes first.
	if emulate_cull != _emulate_cull:
		suspend()
		_emulate_cull = emulate_cull
	if _suspended:
		resume()
	var skipped: Dictionary = {}
	var applied := 0
	for binding: Dictionary in bindings:
		var material := binding.get("material") as ShaderMaterial
		if material == null:
			_count(skipped, SKIP_NOT_SHADER)
			continue
		var page: int = int(binding["page"])
		var id: int = material.get_instance_id()
		if _records.has(id):
			var record: Dictionary = _records[id]
			if record["variant"] != null and material.shader == record["variant"]:
				record["page"] = page
				_set_parameters(material, page, record["base"] as Shader)
				applied += 1
				continue
			_records.erase(id)
		var reason: String = _convert(material, page)
		if reason.is_empty():
			applied += 1
		else:
			_count(skipped, reason)
	for reason: String in skipped:
		_count(_skipped, reason, int(skipped[reason]))
	return {"applied": applied, "skipped": skipped, "error": "", "verdict": verdict}


## Keeps the records and the textures for `resume`.
func suspend() -> void:
	if _suspended:
		return
	_suspended = true
	for id: int in _records:
		var record: Dictionary = _records[id]
		var material: ShaderMaterial = record["material"]
		if record["variant"] != null and material.shader == record["variant"]:
			material.shader = record["base"] as Shader
		record["variant"] = null


## Remakes the variants from what each material draws with now. While no pass holds the globals it
## converts nothing and stays suspended.
func resume() -> int:
	if not _suspended:
		return _active_count()
	if not SunShadowPass.globals_registered():
		return 0
	_suspended = false
	var applied := 0
	for id: int in _records:
		var record: Dictionary = _records[id]
		var material: ShaderMaterial = record["material"]
		var current: Shader = material.shader
		record["base"] = current
		record["variant"] = null
		if current == null:
			continue
		var variant: Shader = _variant_for(current.code)
		if variant == null:
			continue
		record["variant"] = variant
		material.shader = variant
		_set_parameters(material, int(record["page"]), current)
		applied += 1
	return applied


## Base shaders go back only where the variant is still drawn; the three parameters are cleared on all.
func release() -> void:
	cancel_staged()
	for id: int in _records:
		var record: Dictionary = _records[id]
		var material: ShaderMaterial = record["material"]
		if record["variant"] != null and material.shader == record["variant"]:
			material.shader = record["base"] as Shader
		_clear_parameters(material)
	_records.clear()
	_variants.clear()
	_pages.clear()
	_skipped.clear()
	_suspended = false
	_last_error = ""
	_verdict = ""
	_t_scale = 0.0


## world_sun_edges.gd's name for `release`.
func detach() -> void:
	release()


func is_applied() -> bool:
	return _active_count() > 0


func status() -> Dictionary:
	var texture_bytes := 0
	for page: int in _pages:
		var entry: Dictionary = (_pages[page] as Dictionary)["entry"]
		for field: String in ["t", "v2"]:
			texture_bytes += (entry[field] as PackedByteArray).size()
	return {
		"verdict": _verdict,
		"converted": _records.size(),
		"active": _active_count(),
		"suspended": _suspended,
		"emulate_cull": _emulate_cull,
		"shader_variants": _variants.size(),
		"pages": _pages.size(),
		"t_scale": _t_scale,
		"texture_bytes": texture_bytes,
		"skipped": _skipped.duplicate(),
		"last_error": _last_error,
		"staging": _staging,
		"staged_pages": staged_progress(),
		"globals_registered": SunShadowPass.globals_registered(),
	}


## world_sun_edges.gd's name for `status`.
func diagnostics() -> Dictionary:
	return status()


func _build_page(entry: Dictionary, needs: Dictionary) -> Dictionary:
	var wanted: Array[bool] = []
	for mipmaps: bool in needs:
		wanted.append(mipmaps)
	if wanted.is_empty():
		wanted.append(false)
	var out: Dictionary = {"entry": entry, "v2": null, "t": {}, "error": ""}
	for mipmaps: bool in wanted:
		var textures: Dictionary = SunShadowShader.build_textures(entry, mipmaps)
		if not bool(textures["ok"]):
			out["error"] = str(textures["error"])
			return out
		(out["t"] as Dictionary)[mipmaps] = textures["t"]
		if out["v2"] == null:
			out["v2"] = textures["v2"]
	return out


func _convert(material: ShaderMaterial, page: int) -> String:
	var base: Shader = material.shader
	if base == null:
		return SKIP_NO_SHADER
	if SunShadowShader.is_variant(base.code):
		return SKIP_VARIANT
	if not SunShadowPass.globals_registered():
		return SKIP_NO_GLOBALS
	var variant: Shader = _variant_for(base.code)
	if variant == null:
		return SKIP_NO_LIGHTMAP_READ
	_records[material.get_instance_id()] = {"material": material, "page": page, "base": base, "variant": variant}
	material.shader = variant
	_set_parameters(material, page, base)
	return ""


func _variant_for(code: String) -> Shader:
	var key: String = ("emulate:" if _emulate_cull else "keep:") + code
	if _variants.has(key):
		return _variants[key] as Shader
	var text: String = SunShadowShader.receiver_code(code, _emulate_cull)
	if text.is_empty():
		return null
	var variant := Shader.new()
	variant.code = text
	_variants[key] = variant
	return variant


## A T variant not built at stage (the material's shader changed since) is made here.
func _set_parameters(material: ShaderMaterial, page: int, base: Shader) -> void:
	var held: Dictionary = _pages[page]
	var mipmaps: bool = base != null and SunShadowShader.lightmap_mipmapped(base.code)
	var t_variants: Dictionary = held["t"]
	if not t_variants.has(mipmaps) or held["v2"] == null:
		var made: Dictionary = SunShadowShader.build_textures(held["entry"] as Dictionary, mipmaps)
		if bool(made["ok"]):
			t_variants[mipmaps] = made["t"]
			if held["v2"] == null:
				held["v2"] = made["v2"]
	material.set_shader_parameter(SunShadowShader.PARAM_T, t_variants.get(mipmaps))
	material.set_shader_parameter(SunShadowShader.PARAM_V2, held["v2"])
	material.set_shader_parameter(SunShadowShader.PARAM_T_SCALE, _t_scale)


func _clear_parameters(material: ShaderMaterial) -> void:
	for name: StringName in [SunShadowShader.PARAM_T, SunShadowShader.PARAM_V2, SunShadowShader.PARAM_T_SCALE]:
		material.set_shader_parameter(name, null)


func _active_count() -> int:
	var active := 0
	for id: int in _records:
		var record: Dictionary = _records[id]
		var material: ShaderMaterial = record["material"]
		if record["variant"] != null and material.shader == record["variant"]:
			active += 1
	return active


static func _key_of(value: Variant) -> String:
	if value is Dictionary:
		return str((value as Dictionary).get("key", ""))
	return str(value)


func _refuse(reason: String) -> Dictionary:
	_last_error = reason
	return {"applied": 0, "skipped": {}, "error": reason, "verdict": ""}


func _stage_refused(reason: String) -> String:
	cancel_staged()
	_last_error = reason
	return reason


func _count(into: Dictionary, reason: String, amount: int = 1) -> void:
	into[reason] = int(into.get(reason, 0)) + amount
