class_name MolotovMaterials
extends RefCounted
## The Molotov bottle shader stage (sg_pak0/scripts/weapons.shader, `bottle_shader`
## and `bottle_shader2`), applied after load: the GLB exporter leaves these unresolved.

const SOURCE_PREFIX := "pkg:smokinguns/sg_pak0.pk3::models/weapons2/molotov/"
const BOTTLE_TEXTURE_PATH := "res://assets/_restricted_upstream/sg_pak0/models/weapons2/molotov/bottle.tga"
const BOTTLE_ALPHA_MODE := "one_minus_src_alpha"
const ContentImage = preload("res://scripts/adapters/content/content_image.gd")


static func applies_to(source_id: String) -> bool:
	return source_id.begins_with(SOURCE_PREFIX) and source_id.ends_with(".md3")


static func apply_to(root: Node, source_id: String, texture_path: String = BOTTLE_TEXTURE_PATH) -> int:
	if root == null or not applies_to(source_id):
		return 0
	var bottle_texture := _load_bottle_texture(texture_path)
	if bottle_texture == null:
		return 0
	var corrected := 0
	for node: Node in _mesh_nodes(root):
		var instance := node as MeshInstance3D
		if instance == null or instance.mesh == null:
			continue
		for surface_index: int in instance.mesh.get_surface_count():
			if not _is_bottle_surface(instance, surface_index, source_id):
				continue
			instance.set_surface_override_material(surface_index, _bottle_material(_uses_two_sided_bottle(source_id), bottle_texture))
			corrected += 1
	return corrected


static func _mesh_nodes(root: Node) -> Array[Node]:
	var nodes: Array[Node] = []
	if root is MeshInstance3D:
		nodes.append(root)
	nodes.append_array(root.find_children("*", "MeshInstance3D", true, false))
	return nodes


static func _is_bottle_surface(instance: MeshInstance3D, surface_index: int, source_id: String) -> bool:
	var surface_name: String = instance.mesh.surface_get_name(surface_index).to_lower()
	if not _is_unnamed_surface(surface_name, surface_index):
		return surface_name == "bottle" or (surface_name.begins_with("bottle_") and surface_name != "bottle_fire")
	if _bottle_surface_indices(source_id).has(surface_index):
		return true
	# GLTF keeps some surface names on the MeshInstance, not the surface. One-surface
	# meshes only, so a view model's arms or match surfaces are never overwritten.
	return instance.mesh.get_surface_count() == 1 and instance.name.to_lower().contains("bottle")


# GLTFDocument leaves a material-less primitive's surface blank or, in an unnamed mesh, "mesh_<slot + 1>".
static func _is_unnamed_surface(surface_name: String, surface_index: int) -> bool:
	return surface_name.is_empty() or surface_name == "mesh_%d" % (surface_index + 1)


# Indices of the catalogue manifest's shader-only source surfaces.
static func _bottle_surface_indices(source_id: String) -> PackedInt32Array:
	match source_id.get_file():
		"e_molotov.md3", "e_molotov_missile.md3":
			return PackedInt32Array([1])
		"gib1.md3", "gib2.md3", "gib3.md3":
			return PackedInt32Array([0])
		"gib4.md3":
			return PackedInt32Array([1])
		"v_molotov.md3":
			return PackedInt32Array([2])
	return PackedInt32Array()


static func _uses_two_sided_bottle(source_id: String) -> bool:
	return source_id.get_file().begins_with("gib")


static func _bottle_material(two_sided: bool, bottle_texture: Texture2D) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = _bottle_shader(two_sided)
	material.set_shader_parameter("bottle_texture", bottle_texture)
	material.set_meta("sg_alpha_blend", BOTTLE_ALPHA_MODE)
	material.set_meta("sg_two_sided", two_sided)
	return material


static func _bottle_shader(two_sided: bool) -> Shader:
	var shader := Shader.new()
	var cull_mode := "cull_disabled" if two_sided else "cull_back"
	shader.code = """shader_type spatial;
render_mode blend_mix, depth_prepass_alpha, %s;
uniform sampler2D bottle_texture : source_color;
void fragment() {
	vec4 bottle = texture(bottle_texture, UV);
	ALBEDO = bottle.rgb;
	// GL_ONE_MINUS_SRC_ALPHA, GL_SRC_ALPHA from the original bottle stage.
	ALPHA = 1.0 - bottle.a;
	ROUGHNESS = 0.65;
}
""" % cull_mode
	return shader


## Cached by the content resolver and only ever read. Main thread, as the model load is.
static func _load_bottle_texture(texture_path: String) -> Texture2D:
	return ContentImage.load_texture(texture_path)
