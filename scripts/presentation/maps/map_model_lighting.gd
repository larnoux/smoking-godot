extends Node
## Lights the models that stand in a lightmapped map from the map's light grid, as the
## original lights every entity that is not part of the world. A model in `GROUP` has each
## lit material swapped for an unshaded copy lit by the grid's
## `ambient + directed * max(0, N.L)` per vertex (RB_CalcDiffuseColor), sampled at the
## model's lighting origin: the root's position raised by `META_LIGHT_HEIGHT` metres (a
## player is lit at its origin, 24 units above the feet).
## A model whose lighting origin has not moved is not sampled or written again.

const ByteOutput = preload("res://scripts/presentation/maps/map_byte_output.gd")
const MapLightGrid = preload("res://scripts/adapters/maps/map_light_grid.gd")
const Tags = preload("res://scripts/presentation/maps/map_model_lighting_tags.gd")

const GROUP: StringName = Tags.GROUP
const META_LIGHT_HEIGHT: StringName = Tags.META_LIGHT_HEIGHT
const META_SOURCE: StringName = Tags.META_SOURCE

## Null gives every model the original's no-world lighting. Assigning it forgets every
## answer the cache holds.
var grid: RefCounted = null:
	set(value):
		grid = value
		_epoch += 1

## Off, every visible model is sampled and written every frame: the control a
## differential test and a capture set.
var cache_enabled: bool = true

## root instance id -> {"root": Node3D, "materials": Array[ShaderMaterial], "dirty": bool,
## "origin": the lighting origin last sampled, "light": the answer, "epoch": the grid epoch it
## was taken in (-1: none), "written": how many of `materials` hold it, "shared": whether
## another model also carries one of its materials}
var _models: Dictionary = {}
## Grid-lit material instance id -> the instance id of the model it was made for.
var _owners: Dictionary = {}
## An answer from an earlier epoch is not reused.
var _epoch: int = 0
var _updated: int = 0
static var _shaders: Dictionary = {}


func _ready() -> void:
	get_tree().node_added.connect(_on_node_added)
	for node: Node in get_tree().get_nodes_in_group(GROUP):
		_track(node)


func _exit_tree() -> void:
	if get_tree().node_added.is_connected(_on_node_added):
		get_tree().node_added.disconnect(_on_node_added)


func model_count() -> int:
	return _models.size()


## How many models the last frame wrote.
func models_updated() -> int:
	return _updated


## A mesh added anywhere under a lit model marks it for another pass: models load
## their parts after the view joins the group, and weapons change hands.
func _on_node_added(node: Node) -> void:
	if not (node is MeshInstance3D):
		return
	var at: Node = node
	while at != null:
		if at.is_in_group(GROUP):
			var entry: Dictionary = _track(at)
			if not entry.is_empty():
				entry.dirty = true
			return
		at = at.get_parent()


func _track(node: Node) -> Dictionary:
	if not (node is Node3D):
		return {}
	var id: int = node.get_instance_id()
	if not _models.has(id):
		_models[id] = {
			"root": node, "materials": [] as Array[ShaderMaterial], "dirty": true,
			"origin": Vector3.ZERO, "light": {}, "epoch": -1, "written": 0, "shared": false,
		}
	return _models[id]


## Drops a model and the material owners it leaves behind.
func _forget(id: int) -> void:
	var entry: Dictionary = _models[id]
	for material: ShaderMaterial in entry.materials:
		_owners.erase(material.get_instance_id())
	_models.erase(id)


func _process(_delta: float) -> void:
	FrameProfiler.begin(&"maps/model_lighting")
	for node: Node in get_tree().get_nodes_in_group(GROUP):
		_track(node)
	FrameProfiler.count(&"lit models", _models.size())
	var use_cache: bool = cache_enabled and (grid == null or grid is MapLightGrid)
	var updated: int = 0
	for id: int in _models.keys():
		var entry: Dictionary = _models[id]
		# Casting a freed object raises, so test the raw reference first.
		if not is_instance_valid(entry.root):
			_forget(id)
			continue
		var root: Node3D = entry.root as Node3D
		if not root.is_in_group(GROUP):
			_forget(id)
			continue
		# A model out of the tree but not freed keeps its group and visibility, but asking
		# for its global transform raises "!is_inside_tree()". It stays tracked in case it
		# returns.
		if not root.is_inside_tree():
			continue
		if not root.is_visible_in_tree():
			continue
		if entry.dirty:
			entry.dirty = false
			_convert(root, entry)
		var materials: Array[ShaderMaterial] = entry.materials
		var count: int = materials.size()
		if count == 0:
			continue
		var origin: Vector3 = root.global_position + Vector3.UP * float(root.get_meta(META_LIGHT_HEIGHT, 0.0))
		var first: int = 0
		var light: Dictionary
		if use_cache and not entry.shared and entry.epoch == _epoch and origin == entry.origin:
			# Only a material added since the last write needs the kept answer.
			first = entry.written
			if first >= count:
				continue
			light = entry.light
		else:
			light = grid.call("sample", origin) if grid != null else {
				"ambient": Color(182.0 / 255.0, 182.0 / 255.0, 182.0 / 255.0),
				"directed": Color(150.0 / 255.0, 150.0 / 255.0, 150.0 / 255.0),
				"direction": Vector3(1.0, 1.0, 1.0).normalized(),
			}
			if use_cache:
				entry.origin = origin
				entry.light = light
				entry.epoch = _epoch
			else:
				# A later frame with the cache on must sample before it trusts anything.
				entry.epoch = -1
		for index: int in range(first, count):
			var material: ShaderMaterial = materials[index]
			material.set_shader_parameter("grid_ambient", light.ambient)
			material.set_shader_parameter("grid_directed", light.directed)
			material.set_shader_parameter("grid_direction", light.direction)
		entry.written = count
		updated += 1
	_updated = updated
	FrameProfiler.count(&"lit models updated", updated)
	FrameProfiler.end(&"maps/model_lighting")


func _convert(root: Node3D, entry: Dictionary) -> void:
	var meshes: Array[Node] = root.find_children("*", "MeshInstance3D", true, false)
	if root is MeshInstance3D:
		meshes.append(root)
	for node: Node in meshes:
		var mesh_instance := node as MeshInstance3D
		if mesh_instance.mesh == null:
			continue
		if mesh_instance.material_override != null:
			var replacement: Material = _lit_copy(mesh_instance.material_override, entry)
			if replacement != null:
				mesh_instance.material_override = replacement
			continue
		for surface: int in mesh_instance.mesh.get_surface_count():
			var replacement: Material = _lit_copy(mesh_instance.get_active_material(surface), entry)
			if replacement != null:
				mesh_instance.set_surface_override_material(surface, replacement)


## A grid-lit copy of `source`, or null when it is already one, or is not an
## ordinary lit, mixed material (unshaded effects, additive flashes and custom
## shaders keep their own look).
func _lit_copy(source: Material, entry: Dictionary) -> Material:
	var materials: Array[ShaderMaterial] = entry.materials
	if source is ShaderMaterial and source.has_meta(META_SOURCE):
		if not materials.has(source):
			# Another model may write this material too, so neither may be skipped.
			materials.append(source as ShaderMaterial)
			entry.shared = true
			var maker: int = int(_owners.get(source.get_instance_id(), 0))
			if maker != 0 and _models.has(maker):
				(_models[maker] as Dictionary).shared = true
		return null
	if not (source is BaseMaterial3D):
		return null
	var base := source as BaseMaterial3D
	if base.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED or base.blend_mode != BaseMaterial3D.BLEND_MODE_MIX or base.billboard_mode != BaseMaterial3D.BILLBOARD_DISABLED:
		return null
	var copy := ShaderMaterial.new()
	copy.shader = _shader_for(base)
	copy.render_priority = base.render_priority
	if base.albedo_texture != null:
		copy.set_shader_parameter("albedo_texture", base.albedo_texture)
	copy.set_shader_parameter("albedo_color", base.albedo_color)
	copy.set_shader_parameter("alpha_scissor_threshold", base.alpha_scissor_threshold)
	copy.set_shader_parameter("uv1_scale", base.uv1_scale)
	copy.set_shader_parameter("uv1_offset", base.uv1_offset)
	copy.set_meta(META_SOURCE, base)
	materials.append(copy)
	_owners[copy.get_instance_id()] = (entry.root as Node3D).get_instance_id()
	return copy


static func _shader_for(base: BaseMaterial3D) -> Shader:
	var cull := "cull_back"
	match base.cull_mode:
		BaseMaterial3D.CULL_FRONT:
			cull = "cull_front"
		BaseMaterial3D.CULL_DISABLED:
			cull = "cull_disabled"
	var filter := "filter_linear_mipmap"
	match base.texture_filter:
		BaseMaterial3D.TEXTURE_FILTER_NEAREST:
			filter = "filter_nearest"
		BaseMaterial3D.TEXTURE_FILTER_LINEAR:
			filter = "filter_linear"
		BaseMaterial3D.TEXTURE_FILTER_NEAREST_WITH_MIPMAPS:
			filter = "filter_nearest_mipmap"
		BaseMaterial3D.TEXTURE_FILTER_NEAREST_WITH_MIPMAPS_ANISOTROPIC:
			filter = "filter_nearest_mipmap_anisotropic"
		BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC:
			filter = "filter_linear_mipmap_anisotropic"
	var alpha := ""
	var extra_mode := ""
	match base.transparency:
		BaseMaterial3D.TRANSPARENCY_ALPHA:
			alpha = "\tALPHA = texel.a;\n"
		BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR, BaseMaterial3D.TRANSPARENCY_ALPHA_HASH:
			alpha = "\tALPHA = texel.a;\n\tALPHA_SCISSOR_THRESHOLD = alpha_scissor_threshold;\n"
		BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS:
			alpha = "\tALPHA = texel.a;\n"
			extra_mode = ", depth_prepass_alpha"
	var vertex_color := ""
	if base.vertex_color_use_as_albedo:
		vertex_color = " * COLOR" if not base.vertex_color_is_srgb else " * vec4(pow(COLOR.rgb, vec3(2.2)), COLOR.a)"
	# The same byte-exact output as the map, or models are crushed dark against it.
	var key := "%s|%s|%s|%s|%s|%s" % [cull, filter, alpha, extra_mode, vertex_color, ByteOutput.enabled]
	if _shaders.has(key):
		return _shaders[key]
	var shader := Shader.new()
	shader.code = """shader_type spatial;
render_mode unshaded, %s%s;
%s
uniform sampler2D albedo_texture : source_color, hint_default_white, %s, repeat_enable;
uniform vec4 albedo_color : source_color = vec4(1.0);
uniform float alpha_scissor_threshold = 0.5;
uniform vec3 uv1_scale = vec3(1.0);
uniform vec3 uv1_offset = vec3(0.0);
uniform vec3 grid_ambient = vec3(1.0);
uniform vec3 grid_directed = vec3(0.0);
uniform vec3 grid_direction = vec3(0.0, 1.0, 0.0);

varying vec3 grid_light;

void vertex() {
	UV = UV * uv1_scale.xy + uv1_offset.xy;
	vec3 world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	float incoming = dot(world_normal, grid_direction);
	grid_light = incoming <= 0.0 ? grid_ambient : min(grid_ambient + incoming * grid_directed, vec3(1.0));
}

void fragment() {
	vec4 texel = texture(albedo_texture, UV) * albedo_color%s;
	ALBEDO = texel.rgb * grid_light;
	%s
%s}
""" % [cull, extra_mode, ByteOutput.declarations(), filter, vertex_color, ByteOutput.fragment_tail(), alpha]
	_shaders[key] = shader
	return shader
