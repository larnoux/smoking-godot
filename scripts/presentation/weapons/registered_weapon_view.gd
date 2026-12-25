# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns 1.1, commit 633725a6276cf2ab1be878d37fde0c953e79668a:
# game/bg_pmove.c:2458-2514 (PM_WeaponIdle); cgame/cg_weapons.c:1062-1131 (CG_CalculateWeaponPosition).
# Copyright (C) 1999-2005 Id Software, Inc.; (C) 2000-2003 Iron Claw Interactive;
# (C) 2005-2010 Smokin' Guns. GPL version 2 or later; WITHOUT ANY WARRANTY.
extends Node3D
## Definition-driven private first-person weapon view; combat, inventory, timing and audio stay outside.

const WeaponViewLighting = preload("res://scripts/presentation/weapons/weapon_view_lighting.gd")
const Model = preload("res://scripts/presentation/weapons/registered_weapon_model.gd")
const MolotovFire = preload("res://scripts/presentation/weapons/molotov_fire_view.gd")
const BarrelAimMarker = preload("res://scripts/presentation/weapons/barrel_aim_marker.gd")
const BarrelAimAlignment = preload("res://scripts/presentation/weapons/barrel_aim_alignment.gd")
const IronSightPose = preload("res://scripts/presentation/weapons/iron_sight_pose.gd")
var lighting: Node3D
var _gun_light_share := 1.0
const SightDebugMarkers = preload("res://scripts/presentation/weapons/sight_debug_markers.gd")
const GunTrace = preload("res://scripts/presentation/weapons/gun_trace.gd")
const AimSettings = preload("res://scripts/domain/aim/aim_settings.gd")
const AuthoritativeAimPresenter = preload("res://scripts/presentation/weapons/authoritative_aim_presenter.gd")
const MuzzleFlash = preload("res://scripts/presentation/weapons/muzzle_flash.gd")
const IdleSchedule = preload("res://scripts/presentation/weapons/weapon_idle_schedule.gd")
const WeaponTraits = preload("res://scripts/domain/weapons/weapon_traits.gd")
const ViewBob = preload("res://scripts/domain/view/view_bob.gd")

const REQUIRED_ACTIONS := ["CHANGE", "DROP", "IDLE", "FIRE", "ALT_FIRE", "RELOAD", "SPECIAL", "SPECIAL2"]
const DEFAULT_INDEX := "res://assets/_restricted_derivatives/asset_catalogue/glb/glb-index.json"
const SOURCE_CONVERSION := Basis(Vector3.UP, PI * 0.5)
const SOURCE_SCALE := 1.0 / 32.0
const HIP_NEAR_PLANE := 0.01
## Drawn on the rifle's own `tag_scope` (cg_weapons.c:1763-1774); a model without one has none.
const SCOPE_SOURCE_ID := "pkg:smokinguns/sg_pak0.pk3::models/weapons2/scope/scope.md3"
const SCOPE_TAG := "tag_scope"
const EYE_TAG := "tag_eye"
const IDLE_TIMED_ACTIONS: Array[String] = ["IDLE", "FIRE", "ALT_FIRE"]

@export_file("*.json") var index_path := DEFAULT_INDEX
## Must be assigned before this node enters the tree.
var definition: Dictionary = {}
var uses_original := false
var status := "Not initialized"
var current_action := "IDLE"
var current_frame := 0.0

var asset: Node3D
var _source_camera: Camera3D
var _view_camera: Camera3D
var _viewport: SubViewport
var _holder: Node3D
var _warning: Label
var empty_handed := false
var _clip_elapsed_ms := 0
var _wick: Node3D
var _lit := false
## STAT_WP_MODE: PM_WeaponIdle starts no idle clip while a knife is held to throw.
var _throw_mode := false
var _fuse: Node3D
var _free_aim_offset := Vector2.ZERO
var _barrel_aim_marker: Node3D
var _free_aim_vector_visible := false
var _free_aim_aligned := false
var _free_aim_debug_level := 0
var _trace := GunTrace.new()
var _sight_debug: Node3D
var _iron_sight := IronSightPose.new()
var _hip_position := Vector3(0.0, 0.0, 2.0 * SOURCE_SCALE)
var _last_iron_sight_blend := 0.0
var _authoritative_aim_enabled := false
var _authoritative_pose: Dictionary = {}
var authoritative_aim_error := ""
var _authoritative_instance_id := ""
var _authoritative_actor_id := ""
var _authoritative_life := -1
var _authoritative_tick := -1
var _authoritative_binding_explicit := false
var _source_hand := "single"
var _source_hand_reflected := false
var _model_original_transform := Transform3D.IDENTITY
var _scope_fitted := false
var _scope_slide := 0.0
var _scope_asset: Node3D
var _muzzle: Node3D
## Null for a recipe with no registry row: IDLE follows a clip's end at once, played once.
var _idle_schedule: RefCounted
## Set before entering the tree when another node holds the timer: every clip holds its last frame.
var idle_timer_external := false
## PM_WeaponIdle starts nothing (bg_pmove.c:2464-2467): the last frame played stays.
var _never_idles := false
var _reload_active := false
## 0 while a clip runs, 1 once the sights have walked fully back onto the shot.
var _settle := 0.0
## `cg.landChange*0.25*f` (cg_weapons.c:1093-1100), metres along the world's up; drawn only.
var land_drop_source: Callable
var _land_drop_m := 0.0
var _land_drop_read_frame := -1
## Bob (cg_weapons.c:1075-1090, 1112-1122), drawn only: `angles` Quake degrees, `push` world metres.
var weapon_bob_source: Callable
var _weapon_bob: Dictionary = {}
var _weapon_bob_read_frame := -1
## `_offset_base` is the model's undisplaced pose, in its parent's space.
var _offset_written := false
var _offset_base := Transform3D.IDENTITY
var _offset_transform := Transform3D.IDENTITY


func _ready() -> void:
	_source_camera = get_parent() as Camera3D
	_configure_idle_schedule()
	var validation_error := definition_validation_error(definition)
	if not validation_error.is_empty():
		_set_unavailable("Weapon view unavailable: " + validation_error)
		return
	if _source_camera == null:
		_set_unavailable("Weapon view unavailable: parent is not a Camera3D")
		return
	asset = Model.new()
	add_child(asset)
	var source_id := _view_source_id()
	if not asset.load_export(source_id, index_path):
		var load_status := str(asset.status)
		asset.queue_free()
		asset = null
		_set_unavailable("Weapon view unavailable: " + load_status)
		return
	_build_overlay()
	uses_original = true
	status = _loaded_status()
	reset_view()


func show_action(action: String) -> void:
	var resolved := _resolve_action(action)
	if resolved.is_empty():
		_show_unsupported("Unsupported weapon animation: " + action)
		return
	var descriptor := _animation(resolved)
	if int(descriptor.get("num_frames", 0)) == 0:
		_show_unsupported("Unsupported weapon animation: " + resolved)
		return
	if not _fits_loaded_model(descriptor):
		_show_unsupported("Unavailable source frames for animation: " + resolved)
		return
	current_action = resolved
	_clip_elapsed_ms = 0
	current_frame = float(descriptor["first_frame"])
	_reload_active = false
	_arm_idle_schedule(resolved)
	_clear_warning()
	_sample()


func _hold_clip_end(action: String) -> void:
	var descriptor := _animation(action)
	if int(descriptor.get("num_frames", 0)) == 0 or not _fits_loaded_model(descriptor):
		return
	current_action = action
	_clip_elapsed_ms = int(descriptor["duration_ms"])
	current_frame = _frame_for_elapsed(descriptor, _clip_elapsed_ms)
	_reload_active = false
	if _idle_schedule != null:
		_idle_schedule.clear()
	_clear_warning()
	_sample()


## Held until PM_WeaponIdle's timer runs out (bg_pmove.c:2497, 2955); it counts as rest.
func holds_fired_frame() -> bool:
	return _idle_schedule != null and bool(_idle_schedule.holds_fired_frame(current_action, _clip_elapsed_ms))


func idle_add_time_ms() -> int:
	return int(_idle_schedule.fire_add_time_ms()) if _idle_schedule != null else 0


func idle_clip_ms() -> int:
	return int(_idle_schedule.idle_length_ms()) if _idle_schedule != null else 0


func _configure_idle_schedule() -> void:
	var row := WeaponTraits.row_of_recipe(definition)
	var animations: Variant = definition.get("animations", null)
	if row.is_empty() or not (animations is Dictionary):
		return
	var gameplay: Variant = definition.get("gameplay", null)
	var add_time := int((gameplay as Dictionary).get("add_time", 0)) if gameplay is Dictionary else 0
	_never_idles = not bool(row.get("idle_animation", true))
	_idle_schedule = IdleSchedule.new()
	_idle_schedule.configure(animations as Dictionary, add_time, not _never_idles)
	_idle_schedule.reset()


## A shot arms the timer (bg_pmove.c:2955); any clip but IDLE clears it, as a gun change does (bg_pmove.c:2166).
func _arm_idle_schedule(action: String) -> void:
	if _idle_schedule == null:
		return
	match action:
		"FIRE":
			_idle_schedule.shot(false)
		"ALT_FIRE":
			_idle_schedule.shot(true)
		"IDLE":
			_idle_schedule.start_idle()
		_:
			_idle_schedule.clear()


func advance_visual(elapsed_ms: int) -> void:
	# First: the 20 ms of a flash runs whatever clip this view is in, or none.
	if is_instance_valid(_muzzle):
		_muzzle.call("advance", elapsed_ms)
	if is_instance_valid(_wick):
		_wick.advance_visual(elapsed_ms)
	if is_instance_valid(_fuse):
		_fuse.advance_visual(elapsed_ms)
	if int(_animation(current_action).get("num_frames", 0)) == 0:
		return
	if idle_timer_external:
		_play_out_clip(maxi(elapsed_ms, 0))
		return
	if _idle_schedule != null:
		if _reload_active:
			return
		# The lit and throw-mode rules below come before the timer in PM_WeaponIdle.
		if not _throw_mode and not _lit and current_action in IDLE_TIMED_ACTIONS:
			_advance_on_idle_timer(maxi(elapsed_ms, 0))
			return
	var duration := int(_animation(current_action)["duration_ms"])
	_clip_elapsed_ms = mini(_clip_elapsed_ms + maxi(elapsed_ms, 0), duration)
	current_frame = _frame_for_elapsed(_animation(current_action), _clip_elapsed_ms)
	_advance_settle(elapsed_ms)
	_sample()
	if _clip_elapsed_ms >= duration and current_action != "IDLE":
		if current_action == "DROP":
			# PM_Weapon returns at WEAPON_DROPPING before PM_WeaponIdle (bg_pmove.c:2708-2711).
			return
		# PM_WeaponIdle (bg_pmove.c:2475-2497): a lit weapon keeps SPECIAL; a throwing knife starts none.
		if _throw_mode or (_lit and current_action == "SPECIAL"):
			return
		if _never_idles:
			return
		show_action("SPECIAL" if _lit and current_action == "ALT_FIRE" else "IDLE")


func _play_out_clip(elapsed_ms: int) -> void:
	if _reload_active:
		return
	_clip_elapsed_ms = mini(_clip_elapsed_ms + elapsed_ms, int(_animation(current_action)["duration_ms"]))
	current_frame = _frame_for_elapsed(_animation(current_action), _clip_elapsed_ms)
	_advance_settle(elapsed_ms)
	_sample()


## The idle starts mid-step when PM_WeaponIdle's timer runs out (bg_pmove.c:2497-2513).
func _advance_on_idle_timer(elapsed_ms: int) -> void:
	var remaining := elapsed_ms
	while true:
		_clip_elapsed_ms = mini(_clip_elapsed_ms + remaining, int(_animation(current_action)["duration_ms"]))
		remaining = int(_idle_schedule.advance(remaining))
		if remaining < 0:
			break
		# A recipe with no usable IDLE stays where it is, and the timer has stopped.
		show_action("IDLE")
	current_frame = _frame_for_elapsed(_animation(current_action), _clip_elapsed_ms)
	_advance_settle(elapsed_ms)
	_sample()


## Only a clip at rest settles, and the authoritative pose has no sights to walk back.
func _advance_settle(elapsed_ms: int) -> void:
	if not _authoritative_aim_enabled:
		_settle = GunTrace.advance_settle(_settle, elapsed_ms, _holds_clip_end_at_rest())


func set_reload_phase(active: bool, phase: String, progress: float) -> void:
	if not active:
		_end_reload()
		return
	var resolved := _resolve_reload_phase(phase)
	if resolved.is_empty() or int(_animation(resolved).get("num_frames", 0)) == 0:
		_show_unsupported("Unsupported reload phase: " + phase)
		return
	if not _fits_loaded_model(_animation(resolved)):
		_show_unsupported("Unavailable source frames for reload phase: " + phase)
		return
	current_action = resolved
	_clip_elapsed_ms = roundi(_finite_clamped(progress) * float(_animation(resolved)["duration_ms"]))
	current_frame = _frame_for_elapsed(_animation(resolved), _clip_elapsed_ms)
	_reload_active = true
	if _idle_schedule != null:
		_idle_schedule.clear()
	_clear_warning()
	_sample()


## A reload's end zeroes the idle timer (bg_pmove.c:2675). A shot since then outranks the end.
func _end_reload() -> void:
	if _idle_schedule != null and current_action in ["FIRE", "ALT_FIRE"]:
		return
	set_lit(false)
	if _never_idles:
		_hold_clip_end(current_action)
		return
	show_action("IDLE")


func reset_view() -> void:
	if _idle_schedule != null:
		_idle_schedule.reset()
	set_lit(false)
	show_action("IDLE")


func set_lit(lit: bool) -> void:
	if not (is_instance_valid(_wick) or is_instance_valid(_fuse)):
		return
	_lit = lit
	if is_instance_valid(_wick):
		_wick.set_lit(lit)
	if lit and current_action == "IDLE":
		show_action("SPECIAL")
	elif not lit and current_action == "SPECIAL":
		show_action("IDLE")


## `powerups[PW_SCOPE]` 2, or -1 while it comes off, which the original still draws.
func set_scope_fitted(value: bool) -> void:
	if _scope_fitted == value:
		return
	_scope_fitted = value
	_apply_scope_model()


## 0 to 1 toward the eye. Moves the holder, as the original moves the whole gun, not the model V2 aim poses.
func set_scope_slide(value: float) -> void:
	var clamped := clampf(value, 0.0, 1.0) if is_finite(value) else 0.0
	if is_equal_approx(clamped, _scope_slide):
		return
	_scope_slide = clamped
	_apply_holder_pose()


func _apply_scope_model() -> void:
	if not _scope_fitted or asset == null or not is_instance_valid(asset) or asset.model == null:
		_free_scope_model()
		return
	if is_instance_valid(_scope_asset):
		return
	var tag: Node3D = asset.model.find_child(SCOPE_TAG, true, false) as Node3D
	if tag == null:
		return
	var scope: Node3D = Model.new()
	add_child(scope)
	if not scope.load_export(SCOPE_SOURCE_ID, index_path):
		scope.queue_free()
		return
	# CG_PositionViewWeaponOnTag: the scope rides the rifle's tag, in the tag's own frame.
	scope.model.reparent(tag, false)
	scope.model.transform = Transform3D.IDENTITY
	_scope_asset = scope
	if lighting != null:
		lighting.call("apply_wrap_shading", scope.model)


func _free_scope_model() -> void:
	if not is_instance_valid(_scope_asset):
		_scope_asset = null
		return
	var model_node: Node3D = _scope_asset.model
	_scope_asset.model = null
	if is_instance_valid(model_node):
		if model_node.get_parent() != null:
			model_node.get_parent().remove_child(model_node)
		model_node.queue_free()
	_scope_asset.queue_free()
	_scope_asset = null


func _scope_eye_offset() -> Vector3:
	if _scope_slide <= 0.0 or asset == null or not is_instance_valid(asset) or asset.model == null or not is_instance_valid(_view_camera):
		return Vector3.ZERO
	var eye: Node3D = asset.model.find_child(EYE_TAG, true, false) as Node3D
	if eye == null:
		return Vector3.ZERO
	return (_view_camera.global_position - eye.global_position) * _scope_slide


## From the idle, holds the mode-change clip's last frame (bg_pmove.c:2496-2497).
func set_throw_mode(value: bool) -> void:
	if value == _throw_mode:
		return
	_throw_mode = value
	if value and current_action == "IDLE":
		_hold_clip_end("SPECIAL2")
	elif not value and _clip_elapsed_ms >= int(_animation(current_action).get("duration_ms", 0)):
		show_action("IDLE")


static func definition_validation_error(candidate: Dictionary) -> String:
	if candidate.is_empty():
		return "definition is missing"
	var model: Variant = candidate.get("view_model", null)
	var source_id := str(candidate.get("view_source_id", ""))
	if model is Dictionary:
		source_id = str((model as Dictionary).get("source_id", source_id))
	if source_id.is_empty() or source_id.contains(".."):
		return "view_model.source_id is missing or unsafe"
	var animations: Variant = candidate.get("animations", null)
	if not (animations is Dictionary):
		return "animations is missing"
	for action: String in REQUIRED_ACTIONS:
		var descriptor: Variant = _animation_from(animations as Dictionary, action)
		var error := _animation_validation_error(action, descriptor)
		if not error.is_empty():
			return error
	return ""


static func _animation_from(animations: Dictionary, action: String) -> Variant:
	if animations.has(action):
		return animations[action]
	var lowercase := action.to_lower()
	if animations.has(lowercase):
		return animations[lowercase]
	return null


static func _animation_validation_error(action: String, value: Variant) -> String:
	if not (value is Dictionary):
		return "animation " + action + " is missing"
	var animation := value as Dictionary
	for key: String in ["first_frame", "num_frames", "frame_lerp_ms", "initial_lerp_ms", "duration_ms"]:
		if not (animation.get(key, null) is int or animation.get(key, null) is float):
			return "animation " + action + " has invalid " + key
	for key: String in ["reversed", "flipflop"]:
		if not (animation.get(key, null) is bool):
			return "animation " + action + " has invalid " + key
	var first_frame := float(animation["first_frame"])
	var num_frames := float(animation["num_frames"])
	var frame_lerp := float(animation["frame_lerp_ms"])
	var initial_lerp := float(animation["initial_lerp_ms"])
	var duration := float(animation["duration_ms"])
	if not is_finite(first_frame) or not is_finite(num_frames) or not is_finite(frame_lerp) or not is_finite(initial_lerp) or not is_finite(duration):
		return "animation " + action + " has non-finite timing"
	if num_frames < 0.0 or num_frames != floorf(num_frames) or first_frame < 0.0:
		return "animation " + action + " has invalid frame range"
	if num_frames == 0.0:
		if duration != 0.0:
			return "animation " + action + " zero clip has nonzero duration"
		return ""
	if frame_lerp <= 0.0 or initial_lerp < 0.0 or duration < 0.0:
		return "animation " + action + " has invalid timing"
	# BG_AnimLength: a flipflop counts its initial interpolation once.
	var expected_duration := (num_frames - 1.0) * frame_lerp + initial_lerp
	if bool(animation["flipflop"]):
		expected_duration = expected_duration * 2.0 - initial_lerp
	if duration != expected_duration:
		return "animation " + action + " duration does not match BG_AnimLength"
	return ""


func _build_overlay() -> void:
	_viewport = SubViewport.new()
	_viewport.name = "RegisteredWeaponViewport"
	_viewport.world_3d = World3D.new()
	_viewport.transparent_bg = true
	_viewport.msaa_3d = Viewport.MSAA_4X
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(_viewport)
	_view_camera = Camera3D.new()
	_view_camera.current = true
	_view_camera.near = HIP_NEAR_PLANE
	_view_camera.far = 20.0
	_viewport.add_child(_view_camera)
	_holder = Node3D.new()
	_holder.name = "SourceViewTransform"
	_viewport.add_child(_holder)
	_apply_holder_pose()
	asset.reparent(_holder, false)
	_model_original_transform = asset.model.transform
	_barrel_aim_marker = BarrelAimMarker.new()
	add_child(_barrel_aim_marker)
	if not _barrel_aim_marker.configure(asset.model):
		_barrel_aim_marker.queue_free()
		_barrel_aim_marker = null
	else:
		_barrel_aim_marker.set_vector_visible(_free_aim_vector_visible)
	_trace.configure(_holder, _view_camera, _source_camera)
	_sight_debug = SightDebugMarkers.new()
	_sight_debug.name = "SightDebugMarkers"
	_holder.add_child(_sight_debug)
	_sight_debug.call("set_record", _iron_sight.record)
	_sight_debug.call("set_level", _free_aim_debug_level)
	_anchor_sight_debug()
	if _view_source_id().contains("/molotov/"):
		# v_molotov has morph-animated flame surfaces and no tags.
		var meshes: Array[Node] = asset.model.find_children("*", "MeshInstance3D", true, false)
		if meshes.size() == 1 and (meshes[0] as MeshInstance3D).mesh.get_surface_count() == 7:
			_wick = MolotovFire.new()
			_wick.name = "MolotovWick"
			_viewport.add_child(_wick)
			_wick.configure("wick")
			# Pinned MD3 surface order: matchfire=0, bottle_fire=4.
			var flame_indices: Array[int] = [0, 4]
			_wick.bind_authored_surfaces(meshes[0], flame_indices)
			_wick.set_lit(false)
	elif _view_source_id().contains("/dyn/v_dynamite"):
		# Surfaces 0 and 1 are always drawn, collapsed by the frames while unused: not gated on set_lit.
		var meshes: Array[Node] = asset.model.find_children("*", "MeshInstance3D", true, false)
		if meshes.size() == 1 and (meshes[0] as MeshInstance3D).mesh.get_surface_count() == 6:
			_fuse = MolotovFire.new()
			_fuse.name = "DynamiteFuse"
			_viewport.add_child(_fuse)
			_fuse.configure("wick")
			_fuse.bind_authored_animations(meshes[0], {0: MolotovFire.ANIMATION_SPARKS, 1: MolotovFire.ANIMATION_MATCHFIRE}, false)
	lighting = WeaponViewLighting.new()
	lighting.name = "WeaponViewLighting"
	lighting.configure(_viewport, self)
	lighting.call("set_share", _gun_light_share)
	var overlay := _add_overlay()
	var display := TextureRect.new()
	display.name = "RegisteredWeaponImage"
	display.texture = _viewport.get_texture()
	display.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	display.stretch_mode = TextureRect.STRETCH_SCALE
	display.mouse_filter = Control.MOUSE_FILTER_IGNORE
	display.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.add_child(display)
	_warning = Label.new()
	_warning.name = "WeaponAnimationWarning"
	_warning.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_warning.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_warning.add_theme_color_override("font_color", Color(1.0, 0.72, 0.28))
	_warning.add_theme_font_size_override("font_size", 18)
	_warning.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_warning.size = Vector2(520.0, 70.0)
	_warning.position -= _warning.size * 0.5
	_warning.visible = false
	overlay.add_child(_warning)
	_build_muzzle_flash()
	_sync_projection()
	_apply_scope_model()


func _process(delta: float) -> void:
	if uses_original:
		if not _authoritative_aim_enabled:
			_iron_sight.advance(delta)
		_sync_projection()
		if not _authoritative_aim_enabled and not is_equal_approx(_iron_sight.blend, _last_iron_sight_blend):
			# The held aimed frame differs from the idle's, so resample while the blend moves.
			_last_iron_sight_blend = _iron_sight.blend
			_sample()
		if _free_aim_vector_visible and is_instance_valid(_barrel_aim_marker): _barrel_aim_marker.refresh()
		_sync_authoritative_marker()
		if _free_aim_debug_level >= AimSettings.DEBUG_SIGHTS and is_instance_valid(_sight_debug): _sight_debug.call("refresh")
	_apply_drawn_offsets()


func _land_drop_now() -> float:
	var frame := Engine.get_process_frames()
	if frame != _land_drop_read_frame:
		_land_drop_read_frame = frame
		_land_drop_m = float(land_drop_source.call()) if land_drop_source.is_valid() else 0.0
	return _land_drop_m


func _weapon_bob_now() -> Dictionary:
	var frame := Engine.get_process_frames()
	if frame != _weapon_bob_read_frame:
		_weapon_bob_read_frame = frame
		var answer: Variant = weapon_bob_source.call() if weapon_bob_source.is_valid() else {}
		_weapon_bob = answer as Dictionary if answer is Dictionary else {}
	return _weapon_bob


## After whichever pose path placed the model, as `CG_CalculateWeaponPosition` (cg_weapons.c:1072-1129).
func _apply_drawn_offsets() -> void:
	if asset == null or not is_instance_valid(asset):
		return
	var model := asset.get("model") as Node3D
	if not is_instance_valid(model) or not is_instance_valid(_source_camera) or not is_instance_valid(_view_camera):
		return
	if _offset_written and model.transform != _offset_transform:
		_offset_written = false
	var drop := _land_drop_now()
	var bob := _weapon_bob_now()
	var angles: Vector3 = bob.get("angles", Vector3.ZERO) if bob.get("angles") is Vector3 else Vector3.ZERO
	var push: Vector3 = bob.get("push", Vector3.ZERO) if bob.get("push") is Vector3 else Vector3.ZERO
	# The simulation carries the raised portion; fade only the cosmetic hip term.
	if _authoritative_aim_enabled and _authoritative_pose.get("sway_applied", false):
		var hip_share := 1.0 - float(_authoritative_pose.ads_blend)
		angles *= hip_share
		push *= hip_share
	var pose: Array = _pitch_pose()
	angles.x += float(pose[0])
	var ahead: Vector3 = pose[1] as Vector3
	if drop == 0.0 and angles == Vector3.ZERO and push == Vector3.ZERO and ahead == Vector3.ZERO:
		if _offset_written:
			model.transform = _offset_base
			_offset_written = false
		return
	var parent := model.get_parent_node_3d()
	if parent == null or not model.is_inside_tree() or not _source_camera.is_inside_tree() or not _view_camera.is_inside_tree():
		return
	if not _offset_written:
		_offset_base = model.transform
	var in_view: Vector3 = _source_camera.global_basis.inverse() * (Vector3.UP * drop + push)
	var in_private: Vector3 = _view_camera.global_basis * in_view
	var ahead_private: Vector3 = _view_camera.global_basis * ahead
	if angles == Vector3.ZERO:
		model.transform = Transform3D(_offset_base.basis, _offset_base.origin + parent.global_basis.inverse() * (in_private + ahead_private))
	else:
		var turn: Basis = _bob_turn_in_private(angles)
		var pivot: Vector3 = _bob_pivot_in_private()
		var offset := Transform3D(turn, pivot + in_private + ahead_private - turn * pivot)
		var parent_global: Transform3D = parent.global_transform
		model.transform = parent_global.affine_inverse() * offset * parent_global * _offset_base
	_offset_transform = model.transform
	_offset_written = true


## YXZ, as `AngleVectors`: Quake pitch and roll +d are -d here, yaw +d is +d.
func _bob_turn_in_private(angles: Vector3) -> Basis:
	var view: Basis = _source_camera.global_basis.orthonormalized()
	var euler: Vector3 = view.get_euler()
	var bobbed := Basis.from_euler(Vector3(
		euler.x - deg_to_rad(angles.x), euler.y + deg_to_rad(angles.y), euler.z - deg_to_rad(angles.z)))
	var private: Basis = _view_camera.global_basis.orthonormalized()
	return private * (view.inverse() * bobbed) * private.inverse()


## Not the eye: the hand 2 units back along the unbobbed forward (cg_weapons.c:1727-1729).
func _bob_pivot_in_private() -> Vector3:
	return _view_camera.global_transform * _hip_position


## `[PITCH in Quake degrees, metres along the unbobbed -Z]`; none where the drawn gun is the aim.
func _pitch_pose() -> Array:
	if _drawn_gun_is_aim():
		return [0.0, Vector3.ZERO]
	var share: float = ViewBob.gun_pitch_pose_share(_iron_sight.blend)
	var view_pitch: float = -rad_to_deg(_source_camera.global_basis.orthonormalized().get_euler().x)
	var forward_m: float = ViewBob.gun_pitch_pose_forward_units(view_pitch) * SOURCE_SCALE * share
	return [ViewBob.gun_pitch_pose_angle(view_pitch) * share, Vector3(0.0, 0.0, -forward_m)]


## Nothing may turn the gun off the shot when the V2 pose carries it (free and dynamic aim on a
## firearm) or the host aligns it to the free-aim shot (a knife or a thrown item).
func _drawn_gun_is_aim() -> bool:
	return _authoritative_aim_enabled or _free_aim_aligned


func _overlay_pixel_size() -> Vector2i:
	return GunTrace.overlay_pixel_size(get_viewport())


func _sync_projection() -> void:
	var size := _overlay_pixel_size()
	if size.x <= 0 or size.y <= 0:
		return
	if _viewport.size != size:
		_viewport.size = size
	_view_camera.fov = _source_camera.fov
	_view_camera.keep_aspect = _source_camera.keep_aspect
	# Aiming drags geometry authored behind the eye across the screen; the near plane cuts it.
	_view_camera.near = float(_authoritative_pose["near_clip_m"]) if _authoritative_aim_enabled and not _authoritative_pose.is_empty() else _iron_sight.near_plane(HIP_NEAR_PLANE, SOURCE_SCALE)
	var horizontal_fov := _source_camera.fov
	if _source_camera.keep_aspect == Camera3D.KEEP_HEIGHT:
		horizontal_fov = rad_to_deg(2.0 * atan(tan(deg_to_rad(_source_camera.fov) * 0.5) * float(size.x) / float(size.y)))
	_hip_position = Vector3(0.0, -0.2 * maxf(horizontal_fov - 90.0, 0.0) * SOURCE_SCALE, 2.0 * SOURCE_SCALE)
	if not _authoritative_aim_enabled:
		_apply_holder_pose()


## In the private camera's pixels; the host builds the world ray. No shot query here.
func get_free_aim_barrel_screen() -> Dictionary:
	if _authoritative_aim_enabled:
		return AuthoritativeAimPresenter.bore_screen_path(_authoritative_pose, _view_camera, _source_camera) if not _authoritative_pose.is_empty() else GunTrace.invalid_path()
	if not uses_original:
		return GunTrace.invalid_path()
	var bullet := _trace.bullet_path(_iron_sight.sight_axis(), _iron_sight.bullet_origin(),
		_aim_action() == "IDLE", _settle if _holds_clip_end_at_rest() else 1.0)
	if bool(bullet.get("valid", false)):
		return bullet
	if not is_instance_valid(_barrel_aim_marker):
		return GunTrace.invalid_path()
	_barrel_aim_marker.call("refresh")
	var muzzle_node := _barrel_aim_marker.get("muzzle") as Node3D
	var forward_node := _barrel_aim_marker.get("forward") as Node3D
	if not is_instance_valid(muzzle_node) or not is_instance_valid(forward_node):
		return GunTrace.invalid_path()
	return _trace.screen_points(muzzle_node.global_position, forward_node.global_position)


## V2: in free aim the aim vector poses the model, so the drawn barrel is the shot; Vanilla does not.
func set_free_aim_aligned(value: bool) -> void:
	if _free_aim_aligned == value:
		return
	_free_aim_aligned = value
	_apply_holder_pose()


func set_free_aim_vector_visible(value: bool) -> void:
	_free_aim_vector_visible = value
	if is_instance_valid(_barrel_aim_marker):
		_barrel_aim_marker.set_vector_visible(value)
	_sync_authoritative_marker()


func _sync_authoritative_marker() -> void:
	if not _authoritative_aim_enabled or not is_instance_valid(_barrel_aim_marker):
		return
	var marker := _barrel_aim_marker.get("_line") as MeshInstance3D
	if not is_instance_valid(marker):
		return
	marker.visible = _free_aim_vector_visible and not _authoritative_pose.is_empty()
	if marker.visible:
		AuthoritativeAimPresenter.place_bore_marker(marker, _view_camera, _authoritative_pose)

## 0 off, 1 the shot ray, 2 adds the sight line and points, 3 the muzzle tag axis.
func set_free_aim_debug_level(value: int) -> void:
	_free_aim_debug_level = AimSettings.clamp_debug_level(value)
	if is_instance_valid(_sight_debug):
		_sight_debug.call("set_level", _free_aim_debug_level)



## {} with no definition or row: a duellist spawns with WP_NONE (g_client.c) and still advances.
func _animation(action: String) -> Dictionary:
	var animations: Variant = definition.get("animations", null)
	if not animations is Dictionary:
		return {}
	var clip: Variant = _animation_from(animations as Dictionary, action)
	return clip as Dictionary if clip is Dictionary else {}


func _view_source_id() -> String:
	var model: Variant = definition.get("view_model", null)
	if model is Dictionary and not str((model as Dictionary).get("source_id", "")).is_empty():
		return str((model as Dictionary).get("source_id", ""))
	return str(definition.get("view_source_id", ""))


func _resolve_action(action: String) -> String:
	var requested := action.strip_edges().to_upper()
	if REQUIRED_ACTIONS.has(requested):
		return requested
	var aliases := {"EQUIP": "CHANGE", "PRIMARY": "FIRE", "ALTERNATE": "ALT_FIRE"}
	return str(aliases.get(requested, ""))


func _resolve_reload_phase(phase: String) -> String:
	var requested := phase.strip_edges().to_upper()
	if REQUIRED_ACTIONS.has(requested):
		return requested
	# An unstaged reload is the one clip, WP_ANIM_RELOAD (bg_pmove.c:2304-2315).
	var aliases := {"": "RELOAD", "INITIAL": "RELOAD", "INSERT": "SPECIAL2"}
	return str(aliases.get(requested, ""))


func _frame_for_elapsed(animation: Dictionary, elapsed_ms: int) -> float:
	var first := float(animation["first_frame"])
	var count := int(animation["num_frames"])
	var frame_lerp := float(animation["frame_lerp_ms"])
	var after_initial := maxf(float(maxi(elapsed_ms, 0) - int(animation["initial_lerp_ms"])), 0.0)
	var span := float(count - 1)
	var offset := minf(after_initial / frame_lerp, span * (2.0 if bool(animation["flipflop"]) else 1.0))
	if bool(animation["flipflop"]) and offset > span:
		offset = span * 2.0 - offset
	if bool(animation["reversed"]):
		offset = span - offset
	return first + offset


func _sample() -> void:
	if _authoritative_aim_enabled and not _authoritative_pose.is_empty():
		AuthoritativeAimPresenter.present_action(asset, _view_camera, _authoritative_pose, current_frame, _aim_action())
		# The solve put the model on the bore; the drawn frame's drop and bob go back on top.
		_apply_drawn_offsets()
		return
	if uses_original and asset != null:
		asset.sample_frame(_displayed_frame())
	# Re-posed on sample so the barrel is on the shot when a fire clip starts and the host reads it.
	if _free_aim_aligned:
		_apply_holder_pose()


## Aimed, the idle shows the frame the alignment was measured on: revolver idles walk the sights off.
func _displayed_frame() -> float:
	_iron_sight.current_action = _aim_action()
	if _iron_sight.holds_idle_frame():
		return _iron_sight.held_frame(current_frame)
	return current_frame


## A held played-out clip is IDLE, so the sights return to the frame the alignment was measured on.
func _aim_action() -> String:
	return "IDLE" if _holds_clip_end_at_rest() else current_action


## A pistol pair's played-out CHANGE is rest while their timer runs (bg_pmove.c:2436-2447, 2497).
func _holds_clip_end_at_rest() -> bool:
	if holds_fired_frame():
		return true
	var holds_any_clip := _never_idles or (idle_timer_external and current_action == "CHANGE")
	if not holds_any_clip or _reload_active or current_action in ["IDLE", "DROP"]:
		return false
	return _clip_elapsed_ms >= int(_animation(current_action).get("duration_ms", 0))


func _set_unavailable(message: String) -> void:
	uses_original = false
	status = message
	current_action = "IDLE"
	current_frame = _idle_first_frame()
	_clip_elapsed_ms = 0
	if empty_handed:
		return
	var warning := Label.new()
	warning.name = "WeaponUnavailableWarning"
	warning.text = message
	warning.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	warning.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	warning.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_add_overlay().add_child(warning)


func _add_overlay() -> CanvasLayer:
	var overlay := CanvasLayer.new()
	overlay.name = "RegisteredWeaponOverlay"
	overlay.layer = 0
	add_child(overlay)
	return overlay


func _show_unsupported(message: String) -> void:
	status = message
	if _warning != null:
		_warning.text = message
		_warning.visible = true


func _loaded_status() -> String:
	return "Original registered weapon GLB: " + _view_source_id()


func _clear_warning() -> void:
	if uses_original:
		status = _loaded_status()
	if _warning != null:
		_warning.visible = false


func _fits_loaded_model(clip: Dictionary) -> bool:
	return not uses_original or int(clip.first_frame) + int(clip.num_frames) <= int(asset.frame_count)


func _idle_first_frame() -> float:
	if definition.has("animations") and definition["animations"] is Dictionary:
		var idle: Variant = _animation_from(definition["animations"] as Dictionary, "IDLE")
		if idle is Dictionary:
			var first_frame: Variant = (idle as Dictionary).get("first_frame", null)
			if first_frame is int or first_frame is float:
				return float(first_frame)
	return 0.0


func _finite_clamped(progress: float) -> float:
	if not is_finite(progress):
		return 0.0
	return clampf(progress, 0.0, 1.0)


func set_free_aim_offset(offset: Vector2) -> void:
	_free_aim_offset = Vector2(offset.x if is_finite(offset.x) else 0.0, offset.y if is_finite(offset.y) else 0.0)
	_apply_holder_pose()


## An empty or invalid record leaves the weapon at the hip.
func set_iron_sight_record(record: Dictionary) -> void:
	_iron_sight.set_record(record)
	if is_instance_valid(_sight_debug):
		_sight_debug.call("set_record", _iron_sight.record)
		_anchor_sight_debug()
	_apply_holder_pose()
	_sample()


func set_iron_sight_requested(value: bool) -> void:
	_iron_sight.requested = value


func iron_sight_blend() -> float:
	return float(_authoritative_pose.get("ads_blend", 0.0)) if _authoritative_aim_enabled and not _authoritative_pose.is_empty() else _iron_sight.blend


func iron_sight_available() -> bool:
	return _iron_sight.is_available()


func iron_sight_status() -> String:
	return "aligned" if _iron_sight.is_available() else _iron_sight.unavailable_reason


func iron_sight_fov_scale() -> float:
	return float(_authoritative_pose["fov_scale"]) if _authoritative_aim_enabled and not _authoritative_pose.is_empty() else _iron_sight.fov_scale()


## Diagnostic, in the private camera's space; `Vector3.INF` until the original model is loaded.
func iron_sight_view_point(model_point: Vector3) -> Vector3:
	if not uses_original or not is_instance_valid(_holder) or not is_instance_valid(_view_camera):
		return Vector3.INF
	if _authoritative_aim_enabled and not _authoritative_pose.is_empty():
		return _view_camera.to_local(asset.model.global_transform * model_point)
	return _view_camera.to_local(_holder.global_transform * model_point)


func _hip_transform() -> Transform3D:
	var gun_pose := Basis.IDENTITY
	if _free_aim_offset != Vector2.ZERO:
		gun_pose = Basis.from_euler(Vector3(_free_aim_offset.y, _free_aim_offset.x, 0.0))
	var authored := gun_pose * SOURCE_CONVERSION
	if _free_aim_aligned and is_instance_valid(_barrel_aim_marker):
		# The record's sight line is the axis; the authored muzzle tag is the fallback.
		authored = BarrelAimAlignment.aligned_basis(
			_holder,
			_barrel_aim_marker.call("barrel_tag") as Node3D,
			authored,
			_free_aim_offset,
			_posing_axis())
	return Transform3D(authored.scaled(Vector3.ONE * SOURCE_SCALE), _hip_position)


## At rest the drawn sights are kept on the shot; during a clip they move freely. The held fired
## frame is rest, else the gun reads as crooked; the settle eases the recovery so it is not a jump.
func _posing_axis() -> Vector3:
	return _trace.posing_axis(_iron_sight.sight_axis(), _aim_action() == "IDLE", _settle if _holds_clip_end_at_rest() else 1.0)


## On the muzzle tag, so the gizmos ride the frame animation rather than float.
func _anchor_sight_debug() -> void:
	if not is_instance_valid(_sight_debug) or asset == null:
		return
	var tag: Node3D = _barrel_aim_marker.call("barrel_tag") as Node3D if is_instance_valid(_barrel_aim_marker) else null
	var pose := _trace.anchor(asset, tag, _sight_debug, _iron_sight.held_frame(asset.sampled_frame), _iron_sight.is_available())
	_sight_debug.call("configure", tag, pose)
	_apply_holder_pose()


func _apply_holder_pose() -> void:
	if is_instance_valid(_holder) and not _authoritative_aim_enabled:
		# The same box lead the host adds to the shot axis, or the sights align off the shot.
		var lead := _free_aim_offset if _free_aim_aligned else Vector2.ZERO
		var holder_pose: Transform3D = _iron_sight.holder_transform(_hip_transform(), lead)
		if _source_hand_reflected:
			holder_pose.basis = holder_pose.basis * Basis.from_scale(Vector3(1.0, 1.0, -1.0))
		_holder.transform = holder_pose
		# Measured from the pose just written, so added after it, not folded in.
		var offset := _scope_eye_offset()
		if offset != Vector3.ZERO:
			_holder.position += offset


## `_apply_holder_pose` reflects the left hand and writes the holder last; other edits are lost.
func set_source_hand(hand: String, instance_id: String = "") -> void:
	if hand not in ["single", "left", "right"]:
		return
	_source_hand = hand
	_source_hand_reflected = hand == "left"
	_authoritative_instance_id = instance_id
	_apply_holder_pose()


func set_authoritative_aim_binding(actor_id: String, life: int, instance_id: String, hand: String = "single") -> bool:
	if actor_id.is_empty() or life < 0 or instance_id.is_empty() or hand != _source_hand:
		authoritative_aim_error = "invalid authoritative actor, life, instance or hand binding"
		return false
	if _authoritative_binding_explicit and _authoritative_actor_id == actor_id and _authoritative_life == life and _authoritative_instance_id == instance_id:
		return true
	_authoritative_actor_id = actor_id
	_authoritative_life = life
	_authoritative_instance_id = instance_id
	_authoritative_binding_explicit = true
	_authoritative_tick = -1
	_authoritative_pose.clear()
	if uses_original and is_instance_valid(asset.model):
		asset.model.transform = _model_original_transform
	authoritative_aim_error = ""
	return true


func set_authoritative_aim_enabled(enabled: bool) -> void:
	if _authoritative_aim_enabled == enabled:
		return
	_authoritative_aim_enabled = enabled
	_authoritative_pose.clear()
	authoritative_aim_error = ""
	if not enabled:
		if uses_original and is_instance_valid(asset.model):
			asset.model.transform = _model_original_transform
		_apply_holder_pose()
		_sample()


func apply_authoritative_aim_pose(pose: Dictionary) -> bool:
	if not _authoritative_aim_enabled or not uses_original or not is_instance_valid(asset):
		authoritative_aim_error = "authoritative view is disabled or unavailable"
		return false
	var weapon_id := str(definition.get("id", ""))
	var error: String = AuthoritativeAimPresenter.validation_error(pose, weapon_id, _source_hand, _authoritative_instance_id)
	if not error.is_empty():
		authoritative_aim_error = error
		return false
	if _authoritative_binding_explicit and (str(pose.get("actor_id", "")) != _authoritative_actor_id or int(pose.get("life", -1)) != _authoritative_life):
		authoritative_aim_error = "pose actor or life binding mismatch"
		return false
	if int(pose.get("tick", -1)) < _authoritative_tick:
		authoritative_aim_error = "pose tick precedes the bound view state"
		return false
	if _authoritative_instance_id.is_empty():
		_authoritative_instance_id = str(pose["instance_id"])
	_authoritative_pose = pose.duplicate(true)
	_authoritative_tick = int(pose["tick"])
	authoritative_aim_error = ""
	_sample()
	_sync_projection()
	_sync_authoritative_marker()
	return true
## `graphics.gun_ambient_light`, 0 to 1, against the map's light the original takes; any time.
func set_gun_light_share(wanted: float) -> void:
	_gun_light_share = wanted
	if is_instance_valid(lighting):
		lighting.call("set_share", wanted)


## The tag is in the holder's 1/32 scale, so the flash, in source units, needs no transform.
func _build_muzzle_flash() -> void:
	var weapon_id := str(definition.get("id", ""))
	if weapon_id == "wp_gatling" or not MuzzleFlash.has_flash(weapon_id):
		return
	var tag := _flash_tag()
	if tag == null:
		return
	_muzzle = MuzzleFlash.new()
	_muzzle.name = "MuzzleFlash"
	_muzzle.set("overlay", true)
	tag.add_child(_muzzle)
	if not _muzzle.call("configure", weapon_id):
		tag.remove_child(_muzzle)
		_muzzle.queue_free()
		_muzzle = null


func _flash_tag() -> Node3D:
	if asset == null or not is_instance_valid(asset) or not is_instance_valid(asset.model):
		return null
	return asset.model.find_child("tag_flash", true, false) as Node3D


## CG_FireWeapon's muzzleFlashTime: the flash and its light for 20 ms.
func show_muzzle_flash() -> void:
	if is_instance_valid(_muzzle):
		_muzzle.call("fire")


func muzzle_flash_showing() -> bool:
	return is_instance_valid(_muzzle) and bool(_muzzle.call("is_showing"))


## 0..1, followed by the wrapper's world light; it outlives the flash model.
func muzzle_light_level() -> float:
	return float(_muzzle.call("light_level")) if is_instance_valid(_muzzle) else 0.0


func clear_muzzle_flash() -> void:
	if not is_instance_valid(_muzzle) or not bool(_muzzle.call("is_active")):
		return
	_muzzle.call("stop")


## The MAIN-world point the drawn muzzle covers: both cameras share fov and aspect.
func muzzle_world_position() -> Variant:
	var tag := _flash_tag()
	if not uses_original or tag == null or not is_instance_valid(_view_camera) or not is_instance_valid(_source_camera):
		return null
	if not _view_camera.is_inside_tree() or not _source_camera.is_inside_tree():
		return null
	var world: Vector3 = _source_camera.to_global(_view_camera.to_local(tag.global_position))
	return world if world.is_finite() else null
