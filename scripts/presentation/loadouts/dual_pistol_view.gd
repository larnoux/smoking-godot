# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed presentation adaptation: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a.
# References: code/cgame/cg_weapons.c CG_RegisterWeapon and
# CG_AddPlayerWeapon, especially lines 731-742, 1620-1647, 1703-1733,
# and 1780-1786. Original source notices: Copyright (C) 1999-2005 Id
# Software, Inc.; Copyright (C) 2000-2003 Iron Claw Interactive;
# Copyright (C) 2005-2012 Smokin' Guns. Distributed under GPL-2.0-or-later,
# WITHOUT ANY WARRANTY.
extends Node3D
## Observer-only first-person view of two physical pistols. The hands share one idle timer,
## as the original's one `stats[IDLE_TIMER]` (bg_pmove.c:3361-3364).

const RegisteredView = preload("res://scripts/presentation/weapons/registered_weapon_view.gd")
const PairedIdleTimer = preload("res://scripts/presentation/weapons/paired_idle_timer.gd")
const IronSightProfileLoader = preload("res://scripts/adapters/weapons/iron_sight_profile_loader.gd")

const HAND_LEFT := "left"
const HAND_RIGHT := "right"
const HANDS: Array[String] = [HAND_LEFT, HAND_RIGHT]
const WeaponCatalogue = preload("res://scripts/adapters/weapons/weapon_catalogue.gd")
const SOURCE_MODEL_SCALE := 1.0 / 32.0

var left_view: Node3D
var right_view: Node3D
var view_parent: Camera3D
var left_id := ""
var right_id := ""
var left_instance_id := ""
var right_instance_id := ""
var uses_original: bool:
	get:
		return (
			_selection_valid
			and is_instance_valid(left_view)
			and is_instance_valid(right_view)
			and bool(left_view.get("uses_original"))
			and bool(right_view.get("uses_original"))
		)
var status: String:
	get:
		return _status

var _selection_valid := false
var _status := "Dual pistol view is not configured"
var _weapon_visible := true
var _left_recipe: Dictionary = {}
var _right_recipe: Dictionary = {}
var _hand_modes := {HAND_LEFT: "", HAND_RIGHT: ""}
## Includes the wait for the opposite DROP: the source's weaponTime already runs then, so
## neither hand is drawn back to its idle.
var _hand_reloading := {HAND_LEFT: false, HAND_RIGHT: false}
var _snapshot_reloading := {HAND_LEFT: false, HAND_RIGHT: false}
var _idle_timer: RefCounted = PairedIdleTimer.new()
var _accepted_events := 0
var _stale_events := 0
var _invalid_events := 0
var _stale_snapshots := 0
var _free_aim_offset := Vector2.ZERO
var _free_aim_vector_visible := false
var _free_aim_aligned := false
var _free_aim_debug_level := 0
var _iron_sight_requested := false
var _free_aim_active_hand := HAND_RIGHT
var _authoritative_aim_enabled := false
var _gun_light_share := 1.0
var _land_drop_source: Callable
var _weapon_bob_source: Callable
var authoritative_aim_error := ""


func configure(camera: Camera3D) -> void:
	if camera == view_parent:
		return
	_dispose_views()
	_clear_selection()
	view_parent = camera
	_status = "Dual pistol view configured" if view_parent != null else "Dual pistol view requires a Camera3D"


func select_pair(
		in_left_id: String,
		in_right_id: String,
		left_recipe: Dictionary,
		right_recipe: Dictionary,
		in_left_instance_id: String,
		in_right_instance_id: String
) -> bool:
	_dispose_views()
	_clear_selection()
	var validation_error := _selection_validation_error(
		in_left_id, in_right_id, left_recipe, right_recipe,
		in_left_instance_id, in_right_instance_id
	)
	if not validation_error.is_empty():
		_status = "Dual pistol view unavailable: " + validation_error
		return false

	left_id = _canonical_id(in_left_id)
	right_id = _canonical_id(in_right_id)
	left_instance_id = in_left_instance_id
	right_instance_id = in_right_instance_id
	_left_recipe = _left_hand_definition(left_recipe)
	_right_recipe = right_recipe.duplicate(true)

	left_view = RegisteredView.new()
	left_view.name = "DualPistolLeftView"
	left_view.set("definition", _left_recipe)
	left_view.set("idle_timer_external", true)
	right_view = RegisteredView.new()
	right_view.name = "DualPistolRightView"
	right_view.set("definition", _right_recipe)
	right_view.set("idle_timer_external", true)
	left_view.set("land_drop_source", _land_drop_source)
	right_view.set("land_drop_source", _land_drop_source)
	left_view.set("weapon_bob_source", _weapon_bob_source)
	right_view.set("weapon_bob_source", _weapon_bob_source)
	view_parent.add_child(left_view)
	view_parent.add_child(right_view)
	_apply_source_hand_basis(HAND_LEFT)
	_apply_source_hand_basis(HAND_RIGHT)
	_apply_reflected_hand_culling(HAND_LEFT)
	_apply_iron_sight_records()
	_apply_iron_sight_requested()
	_apply_free_aim_offset()
	_apply_free_aim_vector_visible()
	_apply_free_aim_aligned()
	_apply_free_aim_debug_level()
	set_gun_light_share(_gun_light_share)
	if _authoritative_aim_enabled:
		set_authoritative_aim_enabled(true)
	_selection_valid = true
	_hand_modes[HAND_LEFT] = ""
	_hand_modes[HAND_RIGHT] = ""
	_restart_idle_timer()
	_apply_visibility(HAND_LEFT)
	_apply_visibility(HAND_RIGHT)
	_update_status()
	return uses_original


## Answers the accepting hand, or "" for an invalid or stale event, so a rejected shot
## arms no gun smoke.
func present_event(event: Dictionary) -> String:
	if not _selection_valid:
		_invalid_events += 1
		return ""
	var hand := str(event.get("hand", ""))
	if hand not in HANDS:
		_invalid_events += 1
		return ""
	if str(event.get("instance_id", "")) != _instance_for_hand(hand):
		_stale_events += 1
		return ""
	var event_weapon_id := str(event.get("weapon_id", ""))
	if not event_weapon_id.is_empty() and event_weapon_id != _weapon_for_hand(hand):
		_stale_events += 1
		return ""
	var view := _view_for_hand(hand)
	if not is_instance_valid(view):
		_invalid_events += 1
		return ""
	_accepted_events += 1
	var kind := str(event.get("kind", ""))
	if kind in ["shot", "melee"] and not _authoritative_aim_enabled:
		_free_aim_active_hand = hand
	match kind:
		"hand_lowering":
			_hand_modes[hand] = "lowering"
			_apply_visibility(hand)
			_show_action(hand, str(event.get("animation", "DROP")))
		"hand_lowered":
			_hand_modes[hand] = "lowered"
			_apply_visibility(hand)
		"hand_raising":
			_hand_modes[hand] = "raising"
			_apply_visibility(hand)
			_show_action(hand, str(event.get("animation", "CHANGE")))
		"hand_ready":
			# Its weaponTime has run out; what it shows now is up to the timer. A CHANGE
			# that ends with the timer running holds its last frame until the timer does.
			_hand_modes[hand] = ""
			_apply_visibility(hand)
			_run_idle_pass()
		"reload_started":
			_hand_reloading[hand] = true
			# The reload clock starts before the opposite DROP ends; a suppressed reload's
			# pose waits for reload_animation_started.
			if bool(event.get("animation_suppressed", false)) or bool(event.get("reload_animation_delayed", false)):
				return hand
			_present_reload_phase(hand, str(event.get("phase", "initial")), float(event.get("progress", 0.0)), str(event.get("animation", "")))
		"reload_animation_started":
			_present_reload_phase(hand, "initial", float(event.get("progress", 0.0)), str(event.get("animation", "RELOAD")))
		"reload_inserted":
			var phase := str(event.get("phase", ""))
			if phase == "insert":
				_present_reload_phase(hand, phase, float(event.get("progress", 0.0)), str(event.get("animation", "SPECIAL2")))
			elif not str(event.get("animation", "")).is_empty():
				_show_action(hand, str(event.get("animation", "")))
		"reload_completed", "reload_finished":
			# Idle pass in the same tick (bg_pmove.c:2672-2682, 2779). A snapshot may have
			# ended this reload already; a late event then changes nothing.
			if _end_reload(hand):
				_run_idle_pass()
		"shot", "melee":
			_show_action(hand, str(event.get("animation", "FIRE")))
			# The firing hand's numbers (bg_pmove.c:2941-2955).
			if str(view.get("current_action")) in ["FIRE", "ALT_FIRE"]:
				_idle_timer.shot(int(view.call("idle_add_time_ms")))
			if kind == "shot" and view.has_method("show_muzzle_flash"):
				# CG_FireWeapon: this hand's own flash timer (muzzleFlashTime2 for the second).
				view.call("show_muzzle_flash")
		_:
			var animation := str(event.get("animation", ""))
			if not animation.is_empty():
				_show_action(hand, animation)
	return hand


func present_snapshot(snapshot: Dictionary) -> void:
	if not _selection_valid:
		return
	var observed := snapshot
	if snapshot.get("dual", null) is Dictionary:
		observed = snapshot["dual"] as Dictionary
	if observed.has("valid") and not bool(observed.get("valid", false)):
		return
	var fresh := {
		HAND_LEFT: _snapshot_hand_matches(observed, HAND_LEFT),
		HAND_RIGHT: _snapshot_hand_matches(observed, HAND_RIGHT),
	}
	var lowering_hand := str(observed.get("lowering_hand", ""))
	var raising_hand := str(observed.get("raising_hand", ""))
	var reload_hand := str(observed.get("reload_hand", ""))
	var reload_phase := str(observed.get("reload_phase", ""))
	var reload_progress := float(observed.get("reload_progress", 0.0))

	for hand: String in HANDS:
		if not bool(fresh[hand]):
			continue
		# Only a change counts: a stale snapshot must neither end nor start a reload. Named,
		# then not named, is a reload's end, possibly a host cancel; no idle pass runs here.
		var named := hand == reload_hand
		if named and not bool(_snapshot_reloading[hand]):
			_hand_reloading[hand] = true
		elif bool(_snapshot_reloading[hand]) and not named:
			_end_reload(hand)
		_snapshot_reloading[hand] = named
		if hand == lowering_hand:
			if str(_hand_modes[hand]) != "lowering":
				_hand_modes[hand] = "lowering"
				_apply_visibility(hand)
				_show_action(hand, "DROP")
			continue
		if hand == raising_hand:
			if str(_hand_modes[hand]) != "raising":
				_hand_modes[hand] = "raising"
				_apply_visibility(hand)
				_show_action(hand, "CHANGE")
			continue
		if not reload_hand.is_empty() and bool(fresh.get(reload_hand, false)):
			if hand == reload_hand and reload_phase != "lowering_opposite" and bool(_hand_reloading[hand]):
				_hand_modes[hand] = ""
				_apply_visibility(hand)
				_present_reload_phase(hand, _normalized_reload_phase(reload_phase), reload_progress)
				continue
			if hand == _opposite(reload_hand) and reload_phase != "lowering_opposite":
				_hand_modes[hand] = "lowered"
				_apply_visibility(hand)
				continue
		if not str(_hand_modes[hand]).is_empty():
			# As hand_ready: the next idle pass decides what it shows.
			_hand_modes[hand] = ""
			_apply_visibility(hand)


func advance_visual(elapsed_ms: int) -> void:
	var safe_elapsed := maxi(elapsed_ms, 0)
	var overshoot_ms: int = _idle_timer.advance(safe_elapsed)
	for view: Node3D in [left_view, right_view]:
		if is_instance_valid(view) and view.has_method("advance_visual"):
			view.call("advance_visual", safe_elapsed)
	_run_idle_pass(overshoot_ms)


func reset_view() -> void:
	_hand_modes[HAND_LEFT] = ""
	_hand_modes[HAND_RIGHT] = ""
	_hand_reloading[HAND_LEFT] = false
	_hand_reloading[HAND_RIGHT] = false
	_snapshot_reloading[HAND_LEFT] = false
	_snapshot_reloading[HAND_RIGHT] = false
	for hand: String in HANDS:
		_reset_hand(hand)
		clear_muzzle_flash(hand)
		_apply_visibility(hand)
	_restart_idle_timer()


func muzzle_flash_showing(hand: String) -> bool:
	var view := _view_for_hand(hand)
	return is_instance_valid(view) and view.has_method("muzzle_flash_showing") and bool(view.call("muzzle_flash_showing"))


func muzzle_light_level(hand: String) -> float:
	var view := _view_for_hand(hand)
	return float(view.call("muzzle_light_level")) if is_instance_valid(view) and view.has_method("muzzle_light_level") else 0.0


func clear_muzzle_flash(hand: String) -> void:
	var view := _view_for_hand(hand)
	if is_instance_valid(view) and view.has_method("clear_muzzle_flash"):
		view.call("clear_muzzle_flash")


## The MAIN-world point this hand's drawn muzzle covers on screen, or null. The left tag
## is read after the reflection, so it is the left barrel.
func muzzle_world_position(hand: String) -> Variant:
	var view := _view_for_hand(hand)
	if is_instance_valid(view) and view.has_method("muzzle_world_position"):
		return view.call("muzzle_world_position")
	return null


func hand_drawn(hand: String) -> bool:
	var view := _view_for_hand(hand)
	return is_instance_valid(view) and view.visible and visible


func set_weapon_visible(value: bool) -> void:
	_weapon_visible = value
	visible = value
	_apply_visibility(HAND_LEFT)
	_apply_visibility(HAND_RIGHT)


func set_free_aim_offset(offset: Vector2) -> void:
	_free_aim_offset = Vector2(offset.x if is_finite(offset.x) else 0.0, offset.y if is_finite(offset.y) else 0.0)
	_apply_free_aim_offset()


## A shot or melee event picks its hand; until one arrives the right hand is active.
func set_free_aim_active_hand(hand: String) -> void:
	if hand in HANDS:
		_free_aim_active_hand = hand
		_apply_iron_sight_requested()


func get_free_aim_barrel_screen() -> Dictionary:
	var selected := _view_for_hand(_free_aim_active_hand)
	if is_instance_valid(selected) and selected.has_method("get_free_aim_barrel_screen"):
		var result := selected.call("get_free_aim_barrel_screen") as Dictionary
		result["hand"] = _free_aim_active_hand
		return result
	return {"valid": false, "muzzle": Vector2.ZERO, "forward": Vector2.ZERO, "muzzle_depth": 0.0, "forward_depth": 0.0, "hand": _free_aim_active_hand}


func set_free_aim_aligned(value: bool) -> void:
	_free_aim_aligned = value
	_apply_free_aim_aligned()


func set_free_aim_vector_visible(value: bool) -> void:
	_free_aim_vector_visible = value
	_apply_free_aim_vector_visible()


func diagnostics() -> Dictionary:
	return {
		"configured": view_parent != null,
		"selected": _selection_valid,
		"uses_original": uses_original,
		"status": status,
		"weapon_visible": _weapon_visible,
		"accepted_events": _accepted_events,
		"stale_events": _stale_events,
		"invalid_events": _invalid_events,
		"stale_snapshots": _stale_snapshots,
		"free_aim_active_hand": _free_aim_active_hand,
		"idle_timer_ms": int(_idle_timer.remaining_ms()),
		"left": _hand_diagnostics(HAND_LEFT),
		"right": _hand_diagnostics(HAND_RIGHT),
	}


func _exit_tree() -> void:
	_dispose_views()


func _selection_validation_error(
		in_left_id: String,
		in_right_id: String,
		left_recipe: Dictionary,
		right_recipe: Dictionary,
		in_left_instance_id: String,
		in_right_instance_id: String
) -> String:
	if view_parent == null or not is_instance_valid(view_parent):
		return "configure(camera) must be called first"
	if _canonical_id(in_left_id).is_empty() or _canonical_id(in_right_id).is_empty():
		return "both selected weapons must be supported pistols"
	if in_left_instance_id.is_empty() or in_right_instance_id.is_empty() or in_left_instance_id == in_right_instance_id:
		return "two distinct nonempty physical instance IDs are required"
	if str(left_recipe.get("id", "")) != _canonical_id(in_left_id):
		return "left recipe does not match the selected pistol"
	if str(right_recipe.get("id", "")) != _canonical_id(in_right_id):
		return "right recipe does not match the selected pistol"
	if str(left_recipe.get("gameplay", {}).get("type", "")) != "WPS_PISTOL" or str(right_recipe.get("gameplay", {}).get("type", "")) != "WPS_PISTOL":
		return "both recipes must describe pistols"
	var left_error := RegisteredView.definition_validation_error(_left_hand_definition(left_recipe))
	if not left_error.is_empty():
		return "left " + left_error
	var right_error := RegisteredView.definition_validation_error(right_recipe)
	if not right_error.is_empty():
		return "right " + right_error
	return ""


func _left_hand_definition(recipe: Dictionary) -> Dictionary:
	var definition := recipe.duplicate(true)
	var raw_model: Variant = definition.get("view_model", {})
	var model: Dictionary = (raw_model as Dictionary).duplicate(true) if raw_model is Dictionary else {}
	var source_id := str(model.get("source_id", definition.get("view_source_id", "")))
	if source_id.ends_with(".md3") and not source_id.ends_with("_l.md3"):
		source_id = source_id.trim_suffix(".md3") + "_l.md3"
	model["source_id"] = source_id
	if model.has("path"):
		var path := str(model.get("path", ""))
		if path.ends_with(".md3") and not path.ends_with("_l.md3"):
			model["path"] = path.trim_suffix(".md3") + "_l.md3"
	definition["view_model"] = model
	definition["view_source_id"] = source_id
	return definition


func _apply_source_hand_basis(hand: String) -> void:
	var view := _view_for_hand(hand)
	if is_instance_valid(view):
		# Set on the registered view, which recomposes its holder after every ADS, lead
		# and recoil update, so the reflection survives.
		view.call("set_source_hand", hand, _instance_for_hand(hand))


func _apply_reflected_hand_culling(hand: String) -> void:
	if hand != HAND_LEFT:
		return
	var view := _view_for_hand(hand)
	if not is_instance_valid(view):
		return
	var asset: Variant = view.get("asset")
	if not (asset is Node3D):
		return
	var model: Variant = (asset as Node3D).get("model")
	if not (model is Node3D):
		return
	# The source negates one axis for the first pistol, which reverses triangle winding:
	# cull front faces on per-surface material copies of the left view.
	for node: Node in (model as Node3D).find_children("*", "MeshInstance3D", true, false):
		var mesh_instance := node as MeshInstance3D
		# The muzzle flash has its own cull-disabled additive material.
		if mesh_instance.mesh == null or mesh_instance.find_parent("MuzzleFlash") != null:
			continue
		for surface: int in mesh_instance.mesh.get_surface_count():
			var source_material := mesh_instance.get_active_material(surface)
			if not (source_material is BaseMaterial3D):
				continue
			var reflected_material := (source_material as BaseMaterial3D).duplicate(false) as BaseMaterial3D
			reflected_material.cull_mode = BaseMaterial3D.CULL_FRONT
			mesh_instance.set_surface_override_material(surface, reflected_material)


func _present_reload_phase(hand: String, phase: String, progress: float, animation: String = "") -> void:
	var view := _view_for_hand(hand)
	if not is_instance_valid(view):
		return
	_hand_reloading[hand] = true
	var requested := animation
	if requested.is_empty():
		requested = "SPECIAL2" if phase == "insert" else "RELOAD"
	if view.has_method("set_reload_phase"):
		view.call("set_reload_phase", true, requested, clampf(progress if is_finite(progress) else 0.0, 0.0, 1.0))
	else:
		_show_action(hand, requested)


func _show_action(hand: String, animation: String) -> void:
	var view := _view_for_hand(hand)
	if is_instance_valid(view) and view.has_method("show_action") and not animation.is_empty():
		view.call("show_action", animation)


func _reset_hand(hand: String) -> void:
	var view := _view_for_hand(hand)
	if is_instance_valid(view) and view.has_method("reset_view"):
		view.call("reset_view")


## Zeroes the timer (bg_pmove.c:2675). Answers whether the reload was still running, so
## one reload ends once whether an event or a snapshot reports it.
func _end_reload(hand: String) -> bool:
	if not bool(_hand_reloading[hand]):
		return false
	_hand_reloading[hand] = false
	_idle_timer.zero()
	return true


## PM_WeaponIdle per hand, LEFT then RIGHT (bg_pmove.c:3361-3364); only the second hand
## re-arms (:2511-2512). The rule set is in the design document.
func _run_idle_pass(overshoot_ms: int = 0) -> void:
	if _hand_ready(HAND_LEFT) and _idle_timer.expired():
		_start_idle(HAND_LEFT, overshoot_ms)
	if _hand_ready(HAND_RIGHT) and _idle_timer.expired():
		if not _idle_timer.skips_second_hand():
			_start_idle(HAND_RIGHT, overshoot_ms)
		_idle_timer.rearm(_right_idle_ms(), overshoot_ms)


func _hand_ready(hand: String) -> bool:
	return str(_hand_modes[hand]).is_empty() and not bool(_hand_reloading[hand])


func _start_idle(hand: String, overshoot_ms: int) -> void:
	_show_action(hand, "IDLE")
	var view := _view_for_hand(hand)
	if overshoot_ms > 0 and is_instance_valid(view):
		view.call("advance_visual", overshoot_ms)


func _restart_idle_timer() -> void:
	_idle_timer.reset()
	_idle_timer.rearm(_right_idle_ms())


func _right_idle_ms() -> int:
	return int(right_view.call("idle_clip_ms")) if is_instance_valid(right_view) else 0


func _snapshot_hand_matches(snapshot: Dictionary, hand: String) -> bool:
	var hand_snapshot: Variant = snapshot.get(hand, null)
	if not (hand_snapshot is Dictionary):
		_stale_snapshots += 1
		return false
	if str((hand_snapshot as Dictionary).get("instance_id", "")) != _instance_for_hand(hand):
		_stale_snapshots += 1
		return false
	var snapshot_weapon_id := str((hand_snapshot as Dictionary).get("weapon_id", ""))
	if not snapshot_weapon_id.is_empty() and snapshot_weapon_id != _weapon_for_hand(hand):
		_stale_snapshots += 1
		return false
	return true


func _apply_visibility(hand: String) -> void:
	var view := _view_for_hand(hand)
	if not is_instance_valid(view):
		return
	var hand_visible := _weapon_visible and str(_hand_modes.get(hand, "")) != "lowered"
	view.visible = hand_visible
	var overlay := view.get_node_or_null("RegisteredWeaponOverlay") as CanvasLayer
	if overlay != null:
		overlay.visible = hand_visible


func _hand_diagnostics(hand: String) -> Dictionary:
	var view := _view_for_hand(hand)
	var result := {
		"hand": hand,
		"weapon_id": left_id if hand == HAND_LEFT else right_id,
		"instance_id": _instance_for_hand(hand),
		"mode": str(_hand_modes.get(hand, "")),
		"view_valid": is_instance_valid(view),
		"visible": false,
		"overlay_visible": false,
		"uses_original": false,
		"status": "Unavailable",
		"source_id": "",
		"current_action": "",
		"current_frame": 0.0,
		"holder_determinant": 0.0,
		"source_side_axis": Vector3.ZERO,
		"mesh_count": 0,
		"nonempty_mesh_count": 0,
		"surface_count": 0,
		"material_count": 0,
		"front_culled_material_count": 0,
		"back_culled_material_count": 0,
		"material_instance_ids": [],
		"frame_count": 0,
		"asset_instance_id": 0,
		"model_instance_id": 0,
	}
	if not is_instance_valid(view):
		return result
	result["visible"] = view.visible
	result["uses_original"] = bool(view.get("uses_original"))
	result["status"] = str(view.get("status"))
	result["current_action"] = str(view.get("current_action"))
	result["current_frame"] = float(view.get("current_frame"))
	var overlay := view.get_node_or_null("RegisteredWeaponOverlay") as CanvasLayer
	result["overlay_visible"] = overlay != null and overlay.visible
	var holder: Variant = view.get("_holder")
	if holder is Node3D:
		var holder_basis := (holder as Node3D).transform.basis
		result["holder_determinant"] = holder_basis.determinant()
		result["source_side_axis"] = (holder_basis * Vector3(0.0, 0.0, -1.0)).normalized()
	var asset: Variant = view.get("asset")
	if asset is Node3D:
		var source_asset := asset as Node3D
		result["asset_instance_id"] = source_asset.get_instance_id()
		result["source_id"] = str(source_asset.get("source_id"))
		result["frame_count"] = int(source_asset.get("frame_count"))
		var model: Variant = source_asset.get("model")
		if model is Node3D:
			result["model_instance_id"] = (model as Node3D).get_instance_id()
			# The gun's own surfaces only: the muzzle flash on its tag is not counted.
			var meshes: Array[Node] = []
			for candidate: Node in (model as Node3D).find_children("*", "MeshInstance3D", true, false):
				if candidate.find_parent("MuzzleFlash") == null:
					meshes.append(candidate)
			result["mesh_count"] = meshes.size()
			var nonempty := 0
			var surfaces := 0
			var materials := 0
			var front_culled := 0
			var back_culled := 0
			var material_instance_ids: Array[int] = []
			for node: Node in meshes:
				var mesh_instance := node as MeshInstance3D
				if mesh_instance.mesh != null:
					surfaces += mesh_instance.mesh.get_surface_count()
					if mesh_instance.get_aabb().size.length_squared() > 0.0:
						nonempty += 1
					for surface: int in mesh_instance.mesh.get_surface_count():
						var material := mesh_instance.get_active_material(surface)
						if material == null:
							continue
						materials += 1
						material_instance_ids.append(material.get_instance_id())
						if material is BaseMaterial3D:
							if (material as BaseMaterial3D).cull_mode == BaseMaterial3D.CULL_FRONT:
								front_culled += 1
							elif (material as BaseMaterial3D).cull_mode == BaseMaterial3D.CULL_BACK:
								back_culled += 1
			result["nonempty_mesh_count"] = nonempty
			result["surface_count"] = surfaces
			result["material_count"] = materials
			result["front_culled_material_count"] = front_culled
			result["back_culled_material_count"] = back_culled
			result["material_instance_ids"] = material_instance_ids
	return result


func _update_status() -> void:
	if uses_original:
		_status = "Original dual pistol GLBs: %s + %s" % [
			str(_hand_diagnostics(HAND_LEFT).source_id),
			str(_hand_diagnostics(HAND_RIGHT).source_id),
		]
	else:
		_status = "Dual pistol source view unavailable: left=%s; right=%s" % [
			str(left_view.get("status")) if is_instance_valid(left_view) else "missing",
			str(right_view.get("status")) if is_instance_valid(right_view) else "missing",
		]


func _dispose_views() -> void:
	for view: Node3D in [left_view, right_view]:
		if is_instance_valid(view):
			view.visible = false
			var overlay := view.get_node_or_null("RegisteredWeaponOverlay") as CanvasLayer
			if overlay != null:
				overlay.visible = false
			view.queue_free()
	left_view = null
	right_view = null


func _clear_selection() -> void:
	_selection_valid = false
	left_id = ""
	right_id = ""
	left_instance_id = ""
	right_instance_id = ""
	_left_recipe = {}
	_right_recipe = {}
	_hand_modes[HAND_LEFT] = ""
	_hand_modes[HAND_RIGHT] = ""
	_hand_reloading[HAND_LEFT] = false
	_hand_reloading[HAND_RIGHT] = false
	_snapshot_reloading[HAND_LEFT] = false
	_snapshot_reloading[HAND_RIGHT] = false
	_idle_timer.reset()
	_free_aim_active_hand = HAND_RIGHT


## Only the aimed hand's pistol comes up; the other keeps its hip pose.
func set_iron_sight_requested(value: bool) -> void:
	_iron_sight_requested = value
	_apply_iron_sight_requested()


func iron_sight_blend() -> float:
	var selected := _view_for_hand(_free_aim_active_hand)
	if is_instance_valid(selected) and selected.has_method("iron_sight_blend"):
		return float(selected.call("iron_sight_blend"))
	return 0.0


func iron_sight_available() -> bool:
	var selected := _view_for_hand(_free_aim_active_hand)
	return is_instance_valid(selected) and selected.has_method("iron_sight_available") and bool(selected.call("iron_sight_available"))


func iron_sight_fov_scale() -> float:
	var selected := _view_for_hand(_free_aim_active_hand)
	if is_instance_valid(selected) and selected.has_method("iron_sight_fov_scale"):
		return float(selected.call("iron_sight_fov_scale"))
	return 1.0


func _apply_iron_sight_requested() -> void:
	for hand: String in HANDS:
		var pistol_view := _view_for_hand(hand)
		if is_instance_valid(pistol_view) and pistol_view.has_method("set_iron_sight_requested"):
			pistol_view.call("set_iron_sight_requested", _iron_sight_requested and hand == _free_aim_active_hand)


func set_authoritative_aim_enabled(enabled: bool) -> void:
	_authoritative_aim_enabled = enabled
	authoritative_aim_error = ""
	for pistol_view: Node3D in [left_view, right_view]:
		if is_instance_valid(pistol_view):
			pistol_view.call("set_authoritative_aim_enabled", enabled)


func set_authoritative_aim_binding(actor_id: String, life: int, instance_id: String, hand: String = "single") -> bool:
	if not _selection_valid or hand not in HANDS or instance_id != _instance_for_hand(hand):
		authoritative_aim_error = "authoritative hand or physical instance binding mismatch"
		return false
	var pistol_view := _view_for_hand(hand)
	if not is_instance_valid(pistol_view):
		authoritative_aim_error = "bound pistol view is unavailable"
		return false
	var accepted: bool = pistol_view.call("set_authoritative_aim_binding", actor_id, life, instance_id, hand)
	authoritative_aim_error = "" if accepted else str(pistol_view.get("authoritative_aim_error"))
	return accepted


func apply_authoritative_aim_pose(pose: Dictionary) -> bool:
	if not _authoritative_aim_enabled or not _selection_valid:
		authoritative_aim_error = "authoritative dual view is disabled or unselected"
		return false
	var hand := str(pose.get("hand", ""))
	if hand not in HANDS or str(pose.get("weapon_id", "")) != _weapon_for_hand(hand) or str(pose.get("instance_id", "")) != _instance_for_hand(hand):
		authoritative_aim_error = "pose hand, weapon or instance identity mismatch"
		return false
	var pistol_view := _view_for_hand(hand)
	if not is_instance_valid(pistol_view):
		authoritative_aim_error = "pose hand view is unavailable"
		return false
	var accepted: bool = pistol_view.call("apply_authoritative_aim_pose", pose)
	authoritative_aim_error = "" if accepted else str(pistol_view.get("authoritative_aim_error"))
	return accepted


func _apply_iron_sight_records() -> void:
	for pair: Array in [[left_view, left_id], [right_view, right_id]]:
		var pistol_view := pair[0] as Node3D
		if is_instance_valid(pistol_view) and pistol_view.has_method("set_iron_sight_record"):
			pistol_view.call("set_iron_sight_record", IronSightProfileLoader.shared_record_for(str(pair[1])))


func _apply_free_aim_offset() -> void:
	for pistol_view: Node3D in [left_view, right_view]:
		if is_instance_valid(pistol_view) and pistol_view.has_method("set_free_aim_offset"):
			pistol_view.call("set_free_aim_offset", _free_aim_offset)


func set_free_aim_debug_level(value: int) -> void:
	_free_aim_debug_level = value
	_apply_free_aim_debug_level()


func _apply_free_aim_debug_level() -> void:
	for pistol_view: Node3D in [left_view, right_view]:
		if is_instance_valid(pistol_view) and pistol_view.has_method("set_free_aim_debug_level"):
			pistol_view.call("set_free_aim_debug_level", _free_aim_debug_level)


func _apply_free_aim_aligned() -> void:
	for pistol_view: Node3D in [left_view, right_view]:
		if is_instance_valid(pistol_view) and pistol_view.has_method("set_free_aim_aligned"):
			pistol_view.call("set_free_aim_aligned", _free_aim_aligned)


func _apply_free_aim_vector_visible() -> void:
	for pistol_view: Node3D in [left_view, right_view]:
		if is_instance_valid(pistol_view) and pistol_view.has_method("set_free_aim_vector_visible"):
			pistol_view.call("set_free_aim_vector_visible", _free_aim_vector_visible)


func _view_for_hand(hand: String) -> Node3D:
	return left_view if hand == HAND_LEFT else right_view if hand == HAND_RIGHT else null


func _instance_for_hand(hand: String) -> String:
	return left_instance_id if hand == HAND_LEFT else right_instance_id if hand == HAND_RIGHT else ""


func _weapon_for_hand(hand: String) -> String:
	return left_id if hand == HAND_LEFT else right_id if hand == HAND_RIGHT else ""


## Source id of an `akimbo` pistol named by either id, in any case; "" for anything else.
func _canonical_id(id: String) -> String:
	var entry: Variant = WeaponCatalogue.entry_for(id.strip_edges().to_lower())
	return str(entry.id) if entry != null and bool(entry.akimbo) else ""


func _normalized_reload_phase(phase: String) -> String:
	return "insert" if phase == "insert" else "initial"


func _opposite(hand: String) -> String:
	return HAND_RIGHT if hand == HAND_LEFT else HAND_LEFT

func set_gun_light_share(wanted: float) -> void:
	_gun_light_share = wanted
	for hand_view: Node3D in [left_view, right_view]:
		if is_instance_valid(hand_view) and hand_view.has_method("set_gun_light_share"):
			hand_view.call("set_gun_light_share", wanted)


func set_land_drop_source(source: Callable) -> void:
	_land_drop_source = source
	for hand_view: Node3D in [left_view, right_view]:
		if is_instance_valid(hand_view):
			hand_view.set("land_drop_source", source)


## One bob for both hands: `CG_AddViewWeapon` places one hand entity with
## `CG_CalculateWeaponPosition` (cg_weapons.c:2132).
func set_weapon_bob_source(source: Callable) -> void:
	_weapon_bob_source = source
	for hand_view: Node3D in [left_view, right_view]:
		if is_instance_valid(hand_view):
			hand_view.set("weapon_bob_source", source)
