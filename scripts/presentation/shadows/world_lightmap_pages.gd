extends RefCounted
## Validate every replacement before swapping lightmap_texture. Both shadow variants
## read that parameter. Detach when the world closes because the material cache
## shares these instances with later loads of the same map.

const PARAM := &"lightmap_texture"
const SKIP_NOT_SHADER := "not_shader_material"
const SKIP_NO_LIGHTMAP_READ := "no_lightmap_read"

## Material instance id -> {"material", "page", "original", "texture"}.
var _records: Dictionary = {}
var _skipped: Dictionary = {}
var _last_error: String = ""


## `bindings` is the gather's "materials" ({material, page}); `pages` are {index, w, h, texture}.
## With an error nothing has changed. Applying over this hook's own pages keeps the first originals.
func apply(bindings: Array[Dictionary], pages: Array[Dictionary]) -> Dictionary:
	var textures: Dictionary = {}
	for page: Dictionary in pages:
		if not (page.get("index") is int):
			return _refuse("a page has no index")
		var index: int = int(page["index"])
		var texture := page.get("texture") as Texture2D
		if texture == null:
			return _refuse("page %d has no texture" % index)
		if texture.get_width() != int(page.get("w", -1)) or texture.get_height() != int(page.get("h", -1)):
			return _refuse("page %d is %sx%s but its texture is %dx%d" % [index, str(page.get("w")), str(page.get("h")),
				texture.get_width(), texture.get_height()])
		if textures.has(index):
			return _refuse("page %d is given twice" % index)
		textures[index] = texture
	for binding: Dictionary in bindings:
		if not (binding.get("page") is int):
			return _refuse("a binding has no page index")
		var page_index: int = int(binding["page"])
		if not textures.has(page_index):
			return _refuse("no page %d among the %d given" % [page_index, textures.size()])
		var material := binding.get("material") as ShaderMaterial
		if material == null:
			continue
		var held := material.get_shader_parameter(PARAM) as Texture2D
		var wanted: Texture2D = textures[page_index]
		if held != null and (held.get_width() != wanted.get_width() or held.get_height() != wanted.get_height()):
			return _refuse("page %d is %dx%d but a material bound to it reads a %dx%d lightmap" % [page_index,
				wanted.get_width(), wanted.get_height(), held.get_width(), held.get_height()])
	_last_error = ""
	var applied := 0
	var skipped: Dictionary = {}
	for binding: Dictionary in bindings:
		var material := binding.get("material") as ShaderMaterial
		if material == null:
			_count(skipped, SKIP_NOT_SHADER)
			continue
		if material.shader == null or not material.shader.code.contains(String(PARAM)):
			_count(skipped, SKIP_NO_LIGHTMAP_READ)
			continue
		var page_index: int = int(binding["page"])
		var texture: Texture2D = textures[page_index]
		var id: int = material.get_instance_id()
		var held: Variant = material.get_shader_parameter(PARAM)
		if _records.has(id) and is_same(held, (_records[id] as Dictionary)["texture"]):
			# Ours already: the original stays the one recorded at the first apply.
			var record: Dictionary = _records[id]
			record["page"] = page_index
			record["texture"] = texture
		else:
			_records[id] = {"material": material, "page": page_index, "original": held, "texture": texture}
		material.set_shader_parameter(PARAM, texture)
		applied += 1
	for reason: String in skipped:
		_count(_skipped, reason, int(skipped[reason]))
	return {"applied": applied, "skipped": skipped, "error": ""}


## Only where a material still holds this hook's texture, so somebody else's later change is not
## undone. Returns how many were put back.
func detach() -> int:
	var restored := 0
	for id: int in _records:
		var record: Dictionary = _records[id]
		var material: ShaderMaterial = record["material"]
		if is_instance_valid(material) and is_same(material.get_shader_parameter(PARAM), record["texture"]):
			material.set_shader_parameter(PARAM, record["original"])
			restored += 1
	_records.clear()
	_skipped.clear()
	_last_error = ""
	return restored


func is_applied() -> bool:
	return _active_count() > 0


## "active" counts the recorded materials still holding this hook's texture.
func status() -> Dictionary:
	return {"converted": _records.size(), "active": _active_count(), "skipped": _skipped.duplicate(), "last_error": _last_error}


func _active_count() -> int:
	var active := 0
	for id: int in _records:
		var record: Dictionary = _records[id]
		var material: ShaderMaterial = record["material"]
		if is_instance_valid(material) and is_same(material.get_shader_parameter(PARAM), record["texture"]):
			active += 1
	return active


func _refuse(reason: String) -> Dictionary:
	_last_error = reason
	return {"applied": 0, "skipped": {}, "error": reason}


func _count(into: Dictionary, reason: String, amount: int = 1) -> void:
	into[reason] = int(into.get(reason, 0)) + amount
