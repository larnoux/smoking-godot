# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived R_LerpTag adaptation, SG v1.1 revision
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/renderer/tr_model.c:1241-1249.
# Copyright (C) 1999-2005 Id Software, Inc.; 2005-2010 Smokin' Guns.
# GNU GPL version 2 or (at your option) later; WITHOUT ANY WARRANTY, including
# implied MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
## Load one private GLB part. The caller attaches tags and drives time. Follow R_LerpTag
## by interpolating and normalizing each MD3 axis separately.
extends Node3D

const ContentAliases := preload("res://scripts/domain/content/content_aliases.gd")
const ContentCatalogue := preload("res://scripts/adapters/content/content_catalogue.gd")
const ContentImage := preload("res://scripts/adapters/content/content_image.gd")
const ContentServices := preload("res://scripts/adapters/content/content_services.gd")

const DEFAULT_MANIFEST := "res://assets/_restricted_derivatives/asset_catalogue/manifest.json"
const DEFAULT_GLB_INDEX := "res://assets/_restricted_derivatives/asset_catalogue/glb/glb-index.json"
const DERIVATIVE_LANE := "res://assets/_restricted_derivatives/asset_catalogue/"
const TEXTURE_LANE := "res://assets/_restricted_upstream/asset_catalogue/textures/"
const RAW_ANIMATION := "md3_raw_frames"

## Keyed by `source_sha256`, the hash of the source, not of the stored bytes, so it is
## valid for one resolver only.
static var _raw_tag_frames_cache: Dictionary = {}
static var _cache_epoch: int = -1
static var _reported_payloads: Dictionary = {}

@export_file("*.json") var manifest_path := DEFAULT_MANIFEST
@export_file("*.json") var glb_index_path := DEFAULT_GLB_INDEX

var status := "Not loaded"
var entry: Dictionary = {}
var frame_count := 0
var export_fps := 0.0
var sampled_frame := 0.0
var model: Node3D
var animation_player: AnimationPlayer
var _meshes: Array[MeshInstance3D] = []
var _tags: Array[Node3D] = []
var _raw_tag_frames: Array = []
var _active_shape_indices: Array[int] = []


func load_part(source_id: String, skin_name: String = "blue") -> bool:
	clear_part()
	if source_id.is_empty() or source_id.contains(".."):
		status = "Source id is invalid"
		return false
	var manifest := _read_catalogue(manifest_path, "manifest", true)
	if manifest.is_empty():
		return false
	var source_entry := _find_source_entry(manifest, source_id)
	if source_entry.is_empty():
		status = "Source id is absent from the private manifest: " + source_id
		return false
	var index := _read_catalogue(glb_index_path, "GLB index", false)
	if index.is_empty():
		return false
	var export_entry := _find_export_entry(index, source_id)
	if export_entry.is_empty():
		status = "No exported private GLB for: " + source_id
		return false
	var located := ContentCatalogue.glb_for_record(export_entry)
	if located.is_empty():
		status = "Private GLB path is unavailable or outside the restricted derivative lane"
		return false
	var glb_path := str(located["path"])
	var requested_skin: Variant = _select_skin(source_entry, skin_name)
	if requested_skin == null:
		return false
	var raw_fps: Variant = export_entry.get("fps", null)
	var raw_frames: Variant = export_entry.get("frames", null)
	if not (raw_fps is int or raw_fps is float) or not (raw_frames is int or raw_frames is float):
		status = "GLB timing metadata is nonnumeric for: " + source_id
		return false
	var fps: float = float(raw_fps)
	var frame_value: float = float(raw_frames)
	if not is_finite(fps) or fps <= 0.0 or not is_finite(frame_value) or frame_value < 1.0 or frame_value != floorf(frame_value):
		status = "GLB timing metadata is invalid for: " + source_id
		return false
	var frames: int = int(frame_value)
	var document := GLTFDocument.new()
	var state := GLTFState.new()
	if document.append_from_file(glb_path, state, GLTFDocument.IMPORT_FLAG_FORCE_DISABLE_MESH_COMPRESSION) != OK:
		status = "Could not load private GLB: " + source_id
		return false
	# Preserve raw MD3 frame keys. The importer default of 30 Hz corrupts 20 Hz tag poses.
	model = document.generate_scene(state, fps) as Node3D
	if model == null:
		status = "Private GLB did not generate a Node3D scene"
		return false
	add_child(model)
	_cache_presentation_nodes()
	entry = source_entry.duplicate(true)
	frame_count = frames
	export_fps = fps
	if not _load_raw_tag_frames(source_entry):
		_fail_loaded(status)
		return false
	if frames > 1:
		var players := model.find_children("*", "AnimationPlayer", true, false)
		if players.is_empty() or not (players[0] is AnimationPlayer):
			_fail_loaded("Animated GLB is missing AnimationPlayer")
			return false
		animation_player = players[0] as AnimationPlayer
		if not animation_player.has_animation(RAW_ANIMATION):
			_fail_loaded("Animated GLB is missing raw MD3 animation")
			return false
	else:
		animation_player = null
	if requested_skin is Dictionary and not (requested_skin as Dictionary).is_empty() and not _apply_skin(requested_skin):
		_fail_loaded(status)
		return false
	if animation_player != null:
		# Tags come from the MD3 payload and morphs are applied sparsely, so the GLB
		# animation must not advance on its own clock between the caller's samples.
		animation_player.pause()
	status = "Original catalogue part: " + source_id
	sample_frame(0.0)
	return true


func sample_frame(frame: float) -> void:
	if not is_finite(frame) or frame_count < 1:
		return
	sampled_frame = clampf(frame, 0.0, float(frame_count - 1))
	if animation_player != null:
		_apply_raw_frame_weights(floori(sampled_frame), ceili(sampled_frame), sampled_frame - floorf(sampled_frame))
	_apply_raw_tag_lerp(floori(sampled_frame), ceili(sampled_frame), sampled_frame - floorf(sampled_frame))


func sample_blend_frames(frame_a: int, frame_b: int, alpha: float) -> void:
	if not is_finite(alpha) or frame_count < 1:
		return
	var source_a := clampi(frame_a, 0, frame_count - 1)
	var source_b := clampi(frame_b, 0, frame_count - 1)
	var blend := clampf(alpha, 0.0, 1.0)
	if animation_player == null or source_a == source_b:
		sample_frame(float(source_a))
		return
	# Only these two keys: no interpolation through unrelated frames at loop/reverse
	# edges, and no seek of every GLB morph track.
	_apply_raw_frame_weights(source_a, source_b, blend)
	_apply_raw_tag_lerp(source_a, source_b, blend)
	sampled_frame = lerpf(float(source_a), float(source_b), blend)


## The blend shapes holding a weight: at most two, the MD3 frame pair the clip is
## between. A mirror of this pose copies these instead of scanning every shape.
func active_blend_shapes() -> Array[int]:
	return _active_shape_indices.duplicate()


func get_tag_node(name: String) -> Node3D:
	if model == null or name.is_empty():
		return null
	for tag: Node3D in _tags:
		if tag.name == name:
			return tag
	return null


func clear_part() -> void:
	animation_player = null
	_meshes.clear()
	_tags.clear()
	_raw_tag_frames.clear()
	_active_shape_indices.clear()
	entry.clear()
	frame_count = 0
	export_fps = 0.0
	sampled_frame = 0.0
	if is_instance_valid(model):
		remove_child(model)
		model.queue_free()
	model = null
	status = "Not loaded"


func _read_catalogue(path: String, label: String, is_manifest: bool) -> Dictionary:
	var unavailable := "Private " + label + " is unavailable or outside the restricted derivative lane"
	if not _is_private_derivative_path(path):
		status = unavailable
		return {}
	var parsed: Variant = null
	# By role, not path alone: the default index named as the manifest (or the reverse)
	# is a file of the caller's own.
	if is_manifest and path == DEFAULT_MANIFEST:
		# `{}` is a manifest the resolver does not carry or one that is no JSON object.
		var carried := ContentCatalogue.manifest()
		if carried.is_empty() and not ContentServices.resolver().has_legacy_path(path, ContentAliases.KIND_MODEL_MANIFEST):
			status = unavailable
			return {}
		parsed = carried
	elif not is_manifest and path == DEFAULT_GLB_INDEX:
		var listed: Variant = ContentCatalogue.index_entries(path)
		if listed is String:
			status = unavailable if listed == ContentCatalogue.INDEX_ABSENT else "Private " + label + " is malformed"
			return {}
		parsed = {"schema_version": 1, "entries": listed}
	else:
		# A catalogue file of the caller's own: development only.
		if ContentServices.resolver().mode() != ContentServices.MODE_DEVELOPMENT or not FileAccess.file_exists(path):
			status = unavailable
			return {}
		parsed = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not (parsed is Dictionary):
		status = "Private " + label + " is malformed"
		return {}
	var catalogue := parsed as Dictionary
	if catalogue.get("schema_version", null) != 1 or not (catalogue.get("entries", null) is Array):
		status = "Private " + label + " is malformed"
		return {}
	return catalogue


func _find_source_entry(manifest: Dictionary, source_id: String) -> Dictionary:
	for candidate: Variant in manifest.get("entries", []):
		if candidate is Dictionary and str(candidate.get("id", "")) == source_id and candidate.get("status") == "imported":
			return candidate as Dictionary
	return {}


func _find_export_entry(index: Dictionary, source_id: String) -> Dictionary:
	for candidate: Variant in index.get("entries", []):
		if candidate is Dictionary and str(candidate.get("source_id", "")) == source_id and candidate.get("status") == "exported":
			return candidate as Dictionary
	return {}


func _select_skin(source_entry: Dictionary, skin_name: String) -> Variant:
	var skins: Variant = source_entry.get("skins", [])
	if not (skins is Array):
		status = "Manifest skin metadata is malformed"
		return null
	if skins.is_empty():
		if skin_name == "blue" or skin_name.is_empty():
			return {}
		status = "Requested skin is unavailable for this embedded-material part: " + skin_name
		return null
	var part_name := str(source_entry.get("source_path", "")).get_file().get_basename()
	var wanted := part_name + "_" + skin_name + ".skin"
	for candidate: Variant in skins:
		if candidate is Dictionary and str(candidate.get("source_path", "")).get_file() == wanted:
			var textures: Variant = candidate.get("surface_textures", null)
			if textures is Dictionary and not textures.is_empty():
				return candidate
			status = "Requested skin has incomplete surface texture metadata: " + wanted
			return null
	status = "Requested skin is unavailable: " + wanted
	return null


func _apply_skin(skin: Dictionary) -> bool:
	var textures: Dictionary = skin.get("surface_textures", {})
	for surface: Variant in entry.get("surface_names", []):
		var surface_name := str(surface)
		var texture_path := str(textures.get(surface_name, ""))
		if not _is_private_texture_path(texture_path):
			status = "Skin has no safe texture for source surface: " + surface_name
			return false
		var mesh := _mesh_for_source_surface(surface_name)
		if mesh == null:
			status = "GLB has no exact mesh node for source surface: " + surface_name + "; " + status
			return false
		var image := ContentImage.load_image(texture_path)
		if image == null:
			status = "Could not load skin texture for source surface: " + surface_name
			return false
		var material := StandardMaterial3D.new()
		var embedded := mesh.get_active_material(0)
		if embedded is StandardMaterial3D:
			material = (embedded as StandardMaterial3D).duplicate() as StandardMaterial3D
		material.albedo_texture = ImageTexture.create_from_image(image)
		mesh.set_surface_override_material(0, material)
		mesh.set_meta("source_surface", surface_name)
		mesh.set_meta("skin_texture_path", texture_path)
	return true


func _mesh_for_source_surface(surface_name: String) -> MeshInstance3D:
	for mesh: MeshInstance3D in _meshes:
		# GLTFDocument names the Node3D after the source texture but preserves the
		# MD3 surface identity as the imported mesh resource name.
		if mesh.name == surface_name or (mesh.mesh != null and mesh.mesh.resource_name == surface_name):
			return mesh
	# Character parts are one MD3 surface per GLB and Godot renames the resource, so a
	# single surface is matched by count.
	var source_surfaces: Variant = entry.get("surface_names", [])
	if source_surfaces is Array and source_surfaces.size() == 1 and str(source_surfaces[0]) == surface_name and _meshes.size() == 1 and _meshes[0].mesh != null and _meshes[0].mesh.get_surface_count() == 1:
		return _meshes[0]
	status = "GLB source surface identity is ambiguous"
	return null


func _is_private_derivative_path(path: String) -> bool:
	return path.begins_with(DERIVATIVE_LANE) and not path.contains("..")


## In an installed store `ContentImage` reports a missing texture once, by name.
func _is_private_texture_path(path: String) -> bool:
	return path.begins_with(TEXTURE_LANE) and not path.contains("..") and ContentImage.first_existing(PackedStringArray([path]), true) == path


## Across a resolver swap the cache could hand back tags the new resolver does not carry.
static func _follow_resolver() -> void:
	var epoch := ContentCatalogue.epoch()
	if epoch == _cache_epoch:
		return
	_raw_tag_frames_cache.clear()
	_reported_payloads.clear()
	_cache_epoch = epoch


## Once per payload and resolver, installed store only: a verified store missing a payload
## is a broken install, while a checkout without assets is ordinary.
func _report_payload(runtime_path: String, what: String) -> void:
	if ContentServices.mode() != ContentServices.MODE_INSTALLED:
		return
	var alias := ContentAliases.asset_id_for_legacy_path(runtime_path)
	var asset_id := String(alias["value"]) if bool(alias["ok"]) else runtime_path
	if _reported_payloads.has(asset_id):
		return
	_reported_payloads[asset_id] = true
	var reason := ContentServices.resolver().refusal_for(runtime_path)
	push_error("CHARACTER_PART %s (%s) %s: %s" % [asset_id, ContentAliases.KIND_MODEL_PAYLOAD, what, reason if not reason.is_empty() else "no reason kept"])


func _fail_loaded(message: String) -> void:
	clear_part()
	status = message


func _cache_presentation_nodes() -> void:
	_meshes.clear()
	_tags.clear()
	_active_shape_indices.clear()
	for candidate: Node in model.find_children("*", "MeshInstance3D", true, false):
		var mesh := candidate as MeshInstance3D
		_meshes.append(mesh)
		# Autostart may have evaluated already; later samples clear only prior keys.
		for shape_index in mesh.get_blend_shape_count():
			mesh.set_blend_shape_value(shape_index, 0.0)
	for candidate: Node in model.find_children("tag_*", "Node3D", true, false):
		_tags.append(candidate as Node3D)


func _apply_raw_frame_weights(frame_a: int, frame_b: int, alpha: float) -> void:
	for shape_index: int in _active_shape_indices:
		for mesh: MeshInstance3D in _meshes:
			if shape_index < mesh.get_blend_shape_count():
				mesh.set_blend_shape_value(shape_index, 0.0)
	_active_shape_indices.clear()
	var weights: Dictionary = {}
	_add_raw_frame_weight(weights, frame_a, 1.0 - alpha)
	_add_raw_frame_weight(weights, frame_b, alpha)
	for shape_value: Variant in weights:
		var shape_index := int(shape_value)
		var weight := float(weights[shape_value])
		if weight <= 0.0:
			continue
		for mesh: MeshInstance3D in _meshes:
			if shape_index < mesh.get_blend_shape_count():
				mesh.set_blend_shape_value(shape_index, weight)
		_active_shape_indices.append(shape_index)


func _add_raw_frame_weight(weights: Dictionary, frame: int, weight: float) -> void:
	if frame <= 0 or weight <= 0.0:
		return
	var shape_index := frame - 1
	weights[shape_index] = float(weights.get(shape_index, 0.0)) + weight


func _load_raw_tag_frames(source_entry: Dictionary) -> bool:
	var runtime: Variant = source_entry.get("runtime", null)
	if not (runtime is Dictionary):
		status = "Manifest runtime tag metadata is malformed"
		return false
	var runtime_path := str((runtime as Dictionary).get("path", ""))
	var cache_key := str((runtime as Dictionary).get("source_sha256", ""))
	if cache_key.is_empty() or not _is_private_derivative_path(runtime_path):
		status = "Private MD3 tag payload is unavailable or unsafe"
		return false
	_follow_resolver()
	if _raw_tag_frames_cache.has(cache_key):
		_raw_tag_frames = (_raw_tag_frames_cache[cache_key] as Array).duplicate(true)
		return _validate_tag_nodes_present()
	var resolver := ContentServices.resolver()
	var location := resolver.resolve_legacy_path(runtime_path, ContentAliases.KIND_MODEL_PAYLOAD)
	if location == null:
		_report_payload(runtime_path, "is not in the installed content")
		status = "Private MD3 tag payload is unavailable or unsafe"
		return false
	var payload_bytes := resolver.read_bytes(location)
	if payload_bytes.is_empty():
		_report_payload(runtime_path, "is carried but cannot be read")
	var parsed: Variant = JSON.parse_string(payload_bytes.get_string_from_utf8())
	if not (parsed is Dictionary):
		status = "Private MD3 tag payload is malformed"
		return false
	var payload := parsed as Dictionary
	var frames: Variant = payload.get("tags", null)
	if payload.get("schema_version", null) != 1 or payload.get("format", "") != "md3-json-v1" or not (frames is Array) or frames.size() != frame_count:
		status = "Private MD3 tag payload has incompatible metadata"
		return false
	var parsed_frames: Array = []
	var expected_names: Dictionary = {}
	for frame_value: Variant in frames:
		if not (frame_value is Array):
			status = "Private MD3 tag frame is malformed"
			return false
		var parsed_tags: Dictionary = {}
		for tag_value: Variant in frame_value:
			if not (tag_value is Dictionary):
				status = "Private MD3 tag entry is malformed"
				return false
			var tag_data := tag_value as Dictionary
			var tag_name := str(tag_data.get("name", ""))
			var origin: Variant = _read_finite_vector(tag_data.get("origin", null))
			var axes_value: Variant = tag_data.get("basis_vectors", null)
			if tag_name.is_empty() or parsed_tags.has(tag_name) or origin == null or not (axes_value is Array) or axes_value.size() != 3:
				status = "Private MD3 tag entry has invalid name, origin, or axes"
				return false
			var axes: Array[Vector3] = []
			for axis_value: Variant in axes_value:
				var axis: Variant = _read_finite_vector(axis_value)
				if axis == null or (axis as Vector3).length_squared() <= 0.000000000001:
					status = "Private MD3 tag axis is invalid"
					return false
				axes.append(axis as Vector3)
			parsed_tags[tag_name] = {"origin": origin as Vector3, "axes": axes}
		if parsed_frames.is_empty():
			expected_names = parsed_tags.duplicate()
		elif parsed_tags.size() != expected_names.size():
			status = "Private MD3 tag names differ between frames"
			return false
		else:
			for tag_name: String in expected_names:
				if not parsed_tags.has(tag_name):
					status = "Private MD3 tag names differ between frames"
					return false
		parsed_frames.append(parsed_tags)
	_raw_tag_frames_cache[cache_key] = parsed_frames.duplicate(true)
	_raw_tag_frames = parsed_frames
	return _validate_tag_nodes_present()


func _validate_tag_nodes_present() -> bool:
	for tag: Node3D in _tags:
		if _raw_tag_frames.is_empty() or not (_raw_tag_frames[0] as Dictionary).has(str(tag.name)):
			status = "Private MD3 tag payload does not contain native tag: " + str(tag.name)
			return false
	return true


func _apply_raw_tag_lerp(frame_a: int, frame_b: int, alpha: float) -> void:
	if _raw_tag_frames.is_empty():
		return
	var first := clampi(frame_a, 0, _raw_tag_frames.size() - 1)
	var second := clampi(frame_b, 0, _raw_tag_frames.size() - 1)
	var blend := clampf(alpha, 0.0, 1.0)
	var tags_a := _raw_tag_frames[first] as Dictionary
	var tags_b := _raw_tag_frames[second] as Dictionary
	for tag: Node3D in _tags:
		var raw_a := tags_a[str(tag.name)] as Dictionary
		var raw_b := tags_b[str(tag.name)] as Dictionary
		var axes_a := raw_a["axes"] as Array[Vector3]
		var axes_b := raw_b["axes"] as Array[Vector3]
		var basis := Basis(
			(axes_a[0].lerp(axes_b[0], blend)).normalized(),
			(axes_a[1].lerp(axes_b[1], blend)).normalized(),
			(axes_a[2].lerp(axes_b[2], blend)).normalized()
		)
		tag.transform = Transform3D(basis, (raw_a["origin"] as Vector3).lerp(raw_b["origin"] as Vector3, blend))


func _read_finite_vector(value: Variant) -> Variant:
	if not (value is Array) or value.size() != 3:
		return null
	for component: Variant in value:
		if not (component is int or component is float) or not is_finite(float(component)):
			return null
	return Vector3(float(value[0]), float(value[1]), float(value[2]))
