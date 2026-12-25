extends RefCounted
## What the sun builders read from a loaded map's geometry tree: the lightmap pages with their
## lightmapped triangles, the lightmapped materials and the occluder faces. It reads the
## RenderingServer: main thread only, except the pure `geometry_digest`, `page_key`, `reach_for`.

const REACH := 500.0
## Copies of map_blend_stages.gd's lines, a presentation file an adapter may not import.
const BLEND_SIGNATURE := "ALBEDO=mix(base,overlay,"
const BLEND_FRONT_GUARD := "\tif (!FRONT_FACING) { discard; }"
const BLEND_BACK_GUARD := "\tif (FRONT_FACING) { discard; }"
## Set by map_layered_stages.gd on a solid-looking `surfaceparm trans` material (the river): the
## lightmaps were compiled with light passing through it.
const NO_OCCLUDER_META := &"sg_no_sun_occluder"


static func _mesh_instances(node: Node, into: Array[MeshInstance3D]) -> void:
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		into.append(node as MeshInstance3D)
	for child: Node in node.get_children():
		_mesh_instances(child, into)


static func _is_entity_mesh(mesh: MeshInstance3D, geometry: Node3D) -> bool:
	var node: Node = mesh.get_parent()
	while node != null and node != geometry:
		if node is CollisionObject3D or node.get("source_fields") != null:
			return true
		node = node.get_parent()
	return false


## "front", "back", "both", or "" for no occluder.
static func _occluder_sides(material: Material) -> String:
	if material == null:
		return "front"
	var standard := material as BaseMaterial3D
	if standard != null:
		if standard.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
			return ""
		if standard.cull_mode == BaseMaterial3D.CULL_DISABLED:
			return "both"
		return "back" if standard.cull_mode == BaseMaterial3D.CULL_FRONT else "front"
	var shader_material := material as ShaderMaterial
	if shader_material == null or shader_material.shader == null or shader_material.has_meta(NO_OCCLUDER_META):
		return ""
	var code: String = shader_material.shader.code
	var body := code.find("void fragment")
	var fragment := code.substr(body) if body >= 0 else code
	# A terrain blend's FRONT_FACING discard still occludes from both sides; only its own guard is
	# dropped, so any other discard (a layered stage's guard, an alpha test) reads as not opaque.
	if fragment.contains(BLEND_SIGNATURE):
		fragment = fragment.replace(BLEND_FRONT_GUARD, "").replace(BLEND_BACK_GUARD, "")
	if fragment.contains("discard") or fragment.contains("ALPHA"):
		return ""
	var header := code.substr(0, code.find(";", code.find("render_mode")) + 1)
	if header.contains("blend_add") or header.contains("blend_mul") or header.contains("blend_sub"):
		return ""
	if header.contains("cull_disabled"):
		return "both"
	return "back" if header.contains("cull_front") else "front"


## Identical pages share a key, so a page is told apart by its index AND its key.
static func page_key(width: int, height: int, data: PackedByteArray) -> String:
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	hashing.update(("%dx%d:" % [width, height]).to_utf8_buffer())
	hashing.update(data)
	return hashing.finish().hex_encode()


## `want_faces` false skips reading every mesh's arrays: a cache lookup needs only the digest,
## which counts occluder triangles. `gather(g, true)` is exactly `gather(g, false)` then
## `add_faces`. "materials" holds one entry per distinct material, its `page` indexing "pages".
static func gather(geometry: Node3D, want_faces: bool = true) -> Dictionary:
	var t0 := Time.get_ticks_usec()
	var meshes: Array[MeshInstance3D] = []
	_mesh_instances(geometry, meshes)
	var out_pages: Array[Dictionary] = []
	var out_materials: Array[Dictionary] = []
	var seen_materials: Dictionary = {}
	var by_texture: Dictionary = {}
	var surfaces := 0
	var lit_surfaces := 0
	var missing_uv2 := 0
	var image_us := 0
	var arrays_us := 0
	var shader_codes: Dictionary = {}
	for mesh: MeshInstance3D in meshes:
		for surface: int in mesh.mesh.get_surface_count():
			surfaces += 1
			var material: Material = mesh.get_active_material(surface)
			var shader_material := material as ShaderMaterial
			if shader_material == null or shader_material.shader == null:
				continue
			var code: String = shader_material.shader.code
			var texture := shader_material.get_shader_parameter("lightmap_texture") as Texture2D
			if texture == null or not code.contains("lightmap_texture"):
				continue
			lit_surfaces += 1
			shader_codes[code.md5_text().substr(0, 8)] = true
			var page_index: int
			if by_texture.has(texture.get_instance_id()):
				page_index = by_texture[texture.get_instance_id()]
			else:
				var image_started := Time.get_ticks_usec()
				var image: Image = texture.get_image()
				if image.is_compressed():
					image.decompress()
				image.clear_mipmaps()
				image.convert(Image.FORMAT_RGB8)
				page_index = out_pages.size()
				by_texture[texture.get_instance_id()] = page_index
				out_pages.append({"w": image.get_width(), "h": image.get_height(),
					"light": image.get_data(), "key": page_key(image.get_width(), image.get_height(), image.get_data()),
					"uv": PackedVector2Array(), "pos": PackedVector3Array(), "nrm": PackedVector3Array(),
					"texture_class": texture.get_class()})
				image_us += Time.get_ticks_usec() - image_started
			if not seen_materials.has(shader_material.get_instance_id()):
				seen_materials[shader_material.get_instance_id()] = true
				out_materials.append({"material": shader_material, "page": page_index})
			var arrays_started := Time.get_ticks_usec()
			var arrays: Array = mesh.mesh.surface_get_arrays(surface)
			arrays_us += Time.get_ticks_usec() - arrays_started
			if arrays[Mesh.ARRAY_TEX_UV2] == null or arrays[Mesh.ARRAY_NORMAL] == null:
				missing_uv2 += 1
				continue
			var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
			var uv2: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV2]
			var indices := PackedInt32Array()
			if arrays[Mesh.ARRAY_INDEX] != null:
				indices = arrays[Mesh.ARRAY_INDEX]
			else:
				for index: int in vertices.size():
					indices.append(index)
			var page: Dictionary = out_pages[page_index]
			var page_uv: PackedVector2Array = page["uv"]
			var page_pos: PackedVector3Array = page["pos"]
			var page_nrm: PackedVector3Array = page["nrm"]
			var transform: Transform3D = mesh.global_transform
			var normal_basis: Basis = transform.basis.inverse().transposed()
			for index: int in indices:
				page_uv.append(uv2[index])
				page_pos.append(transform * vertices[index])
				page_nrm.append((normal_basis * normals[index]).normalized())
			page["uv"] = page_uv
			page["pos"] = page_pos
			page["nrm"] = page_nrm
	var t1 := Time.get_ticks_usec()
	# Occluders counted only: what the eye sees as solid, entity meshes excluded.
	var skipped_entity := 0
	var skipped_material := 0
	var double_sided := 0
	var occluder_triangles := 0
	for mesh: MeshInstance3D in meshes:
		if _is_entity_mesh(mesh, geometry):
			skipped_entity += 1
			continue
		for surface: int in mesh.mesh.get_surface_count():
			var sides := _occluder_sides(mesh.get_active_material(surface))
			if sides.is_empty():
				skipped_material += 1
				continue
			if sides == "both":
				double_sided += 1
			var corner_count := 0
			var array_mesh := mesh.mesh as ArrayMesh
			if array_mesh != null:
				var index_count: int = array_mesh.surface_get_array_index_len(surface)
				corner_count = index_count if index_count > 0 else array_mesh.surface_get_array_len(surface)
			else:
				# A primitive mesh (a box, a quad) has no such query: read its arrays.
				var counted: Array = mesh.mesh.surface_get_arrays(surface)
				corner_count = (counted[Mesh.ARRAY_INDEX] as PackedInt32Array).size() if counted[Mesh.ARRAY_INDEX] != null else (counted[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
			occluder_triangles += (corner_count / 3) * (2 if sides == "both" else 1)
	var t2 := Time.get_ticks_usec()
	var triangles := 0
	var page_sizes: Dictionary = {}
	for page: Dictionary in out_pages:
		triangles += (page["uv"] as PackedVector2Array).size() / 3
		var size_key := "%dx%d" % [int(page["w"]), int(page["h"])]
		page_sizes[size_key] = int(page_sizes.get(size_key, 0)) + 1
	var stats := {
		"mesh_instances": meshes.size(), "surfaces": surfaces, "lightmapped_surfaces": lit_surfaces,
		"pages": out_pages.size(), "lightmapped_triangles": triangles, "missing_uv2": missing_uv2,
		"occluder_triangles": occluder_triangles, "skipped_entity_meshes": skipped_entity,
		"skipped_not_opaque": skipped_material, "two_sided": double_sided, "page_sizes": page_sizes,
		"lightmapped_shader_sources": shader_codes.size(),
		"pages_us": t1 - t0, "faces_us": t2 - t1, "image_read_us": image_us, "surface_arrays_us": arrays_us,
		"total_us": t2 - t0,
	}
	var gathered := {"pages": out_pages, "materials": out_materials, "faces": PackedVector3Array(), "stats": stats}
	if want_faces:
		add_faces(geometry, gathered)
	return gathered


## The second half of `gather(geometry, true)`, after a cache miss.
static func add_faces(geometry: Node3D, gathered: Dictionary) -> void:
	var t1 := Time.get_ticks_usec()
	var meshes: Array[MeshInstance3D] = []
	_mesh_instances(geometry, meshes)
	var out_faces := PackedVector3Array()
	var arrays_us := 0
	for mesh: MeshInstance3D in meshes:
		if _is_entity_mesh(mesh, geometry):
			continue
		var transform: Transform3D = mesh.global_transform
		for surface: int in mesh.mesh.get_surface_count():
			var sides := _occluder_sides(mesh.get_active_material(surface))
			if sides.is_empty():
				continue
			var arrays_started := Time.get_ticks_usec()
			var arrays: Array = mesh.mesh.surface_get_arrays(surface)
			arrays_us += Time.get_ticks_usec() - arrays_started
			var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var indices := PackedInt32Array()
			if arrays[Mesh.ARRAY_INDEX] != null:
				indices = arrays[Mesh.ARRAY_INDEX]
			else:
				for index: int in vertices.size():
					indices.append(index)
			for start: int in range(0, indices.size() - 2, 3):
				var a: Vector3 = transform * vertices[indices[start]]
				var b: Vector3 = transform * vertices[indices[start + 1]]
				var c: Vector3 = transform * vertices[indices[start + 2]]
				if sides != "back":
					out_faces.append(a)
					out_faces.append(b)
					out_faces.append(c)
				if sides != "front":
					out_faces.append(a)
					out_faces.append(c)
					out_faces.append(b)
	var elapsed := Time.get_ticks_usec() - t1
	var stats: Dictionary = gathered["stats"]
	stats["faces_us"] = int(stats["faces_us"]) + elapsed
	stats["surface_arrays_us"] = int(stats["surface_arrays_us"]) + arrays_us
	stats["total_us"] = int(stats["total_us"]) + elapsed
	gathered["faces"] = out_faces


## Hashes the lightmapped positions and UVs, so a moved wall or a re-unwrapped chart changes it.
## Occluder positions exist only after `add_faces`; their triangle count stands for them.
static func geometry_digest(gathered: Dictionary) -> String:
	var text := ""
	var page_list: Array = gathered["pages"]
	text += "pages=%d\n" % page_list.size()
	for item: Variant in page_list:
		var page: Dictionary = item
		text += "%s %d %d\n" % [str(page["key"]), (page["uv"] as PackedVector2Array).size(), (page["pos"] as PackedVector3Array).size()]
	text += "occluders=%d" % int((gathered["stats"] as Dictionary)["occluder_triangles"])
	var hashing := HashingContext.new()
	hashing.start(HashingContext.HASH_SHA256)
	hashing.update(text.to_utf8_buffer())
	for item: Variant in page_list:
		var page: Dictionary = item
		var position_bytes: PackedByteArray = (page["pos"] as PackedVector3Array).to_byte_array()
		if position_bytes.size() > 0:
			hashing.update(position_bytes)
		var uv_bytes: PackedByteArray = (page["uv"] as PackedVector2Array).to_byte_array()
		if uv_bytes.size() > 0:
			hashing.update(uv_bytes)
	return hashing.finish().hex_encode()


## The world diagonal and half again, never under REACH.
static func reach_for(world_bounds: AABB) -> float:
	if world_bounds.has_volume():
		return maxf(REACH, world_bounds.size.length() * 1.5)
	return REACH
