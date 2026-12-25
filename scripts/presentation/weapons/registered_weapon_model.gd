extends Node3D
## Loads and samples one restricted catalogue GLB by its stable source id.

const DEFAULT_INDEX := "res://assets/_restricted_derivatives/asset_catalogue/glb/glb-index.json"
const GLB_LANE := "res://assets/_restricted_derivatives/asset_catalogue/glb/"
const RAW_ANIMATION := "md3_raw_frames"
const MolotovMaterials = preload("res://scripts/presentation/weapons/molotov_materials.gd")
const GlbSceneCache = preload("res://scripts/presentation/weapons/glb_scene_cache.gd")
const ContentCatalogue = preload("res://scripts/adapters/content/content_catalogue.gd")

var status := "Not loaded"
var source_id := ""
var frame_count := 0
var export_fps := 0.0
var sampled_frame := 0.0
var model: Node3D
var animation_player: AnimationPlayer
var export_path := ""


func load_export(requested_source_id: String, index_path: String = DEFAULT_INDEX) -> bool:
	clear_model()
	if requested_source_id.is_empty() or requested_source_id.contains(".."):
		status = "Source id is invalid"
		return false
	if not ContentCatalogue.index_present(index_path):
		status = "Private GLB export index is absent"
		return false
	var entries: Variant = GlbSceneCache.index_entries(index_path)
	if entries is String:
		status = "Private GLB export index is invalid" if entries == "index_invalid" else "Private GLB export entries are invalid"
		return false
	var record := _export_record(entries as Array, requested_source_id)
	if record.is_empty():
		status = "No exported private GLB for: " + requested_source_id
		return false
	var path := str(record.get("path", ""))
	# The resolver finds the GLB (the lane in development, the store when installed).
	var glb := ContentCatalogue.glb_for_record(record)
	if glb.is_empty():
		status = "Private GLB is absent or unavailable for: " + requested_source_id
		return false
	var metadata := _timing_metadata(record)
	if metadata.is_empty():
		status = "GLB timing/frame metadata is incompatible for: " + requested_source_id
		return false
	if not _adopt(str(glb["path"]), str(glb["asset_id"]), metadata, requested_source_id):
		return false
	export_path = path
	status = "Original catalogue GLB: " + source_id
	sample_frame(0.0)
	return true


func _adopt(glb_path: String, asset_id: String, metadata: Dictionary, requested_source_id: String) -> bool:
	var built: Variant = GlbSceneCache.instantiate(glb_path, metadata["fps"], asset_id)
	if built is String:
		status = "Could not load private GLB: " + requested_source_id if built == "load_failed" else "Private GLB did not generate a Node3D scene"
		return false
	model = built as Node3D
	add_child(model)
	MolotovMaterials.apply_to(model, requested_source_id)
	var frames: int = metadata["frames"]
	if frames > 1:
		var players := model.find_children("*", "AnimationPlayer", true, false)
		if players.is_empty() or not (players[0] is AnimationPlayer):
			_fail_loaded("Animated GLB is missing AnimationPlayer")
			return false
		animation_player = players[0] as AnimationPlayer
		if not animation_player.has_animation(RAW_ANIMATION):
			_fail_loaded("Animated GLB is missing raw MD3 animation")
			return false
	for instance: Node in model.find_children("*", "MeshInstance3D", true, false):
		(instance as MeshInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	source_id = requested_source_id
	export_fps = metadata["fps"]
	frame_count = frames
	return true


func sample_frame(frame: float) -> void:
	if not is_finite(frame) or frame_count < 1:
		return
	sampled_frame = clampf(frame, 0.0, float(frame_count - 1))
	if animation_player == null:
		return
	animation_player.play(RAW_ANIMATION)
	animation_player.seek(sampled_frame / export_fps, true)
	animation_player.pause()


func clear_model() -> void:
	animation_player = null
	source_id = ""
	frame_count = 0
	export_fps = 0.0
	sampled_frame = 0.0
	export_path = ""
	if is_instance_valid(model):
		remove_child(model)
		model.queue_free()
	model = null
	status = "Not loaded"


func _export_record(entries: Array, requested_source_id: String) -> Dictionary:
	for entry: Variant in entries:
		if entry is Dictionary and str((entry as Dictionary).get("source_id", "")) == requested_source_id:
			return entry as Dictionary
	return {}


func _timing_metadata(record: Dictionary) -> Dictionary:
	var raw_fps: Variant = record.get("fps", null)
	var raw_frames: Variant = record.get("frames", null)
	if not (raw_fps is int or raw_fps is float) or not (raw_frames is int or raw_frames is float):
		return {}
	var fps := float(raw_fps)
	var frames_float := float(raw_frames)
	if not is_finite(fps) or fps <= 0.0 or not is_finite(frames_float) or frames_float < 1.0 or frames_float != floorf(frames_float):
		return {}
	return {"fps": fps, "frames": int(frames_float)}


func _fail_loaded(message: String) -> void:
	clear_model()
	status = message
