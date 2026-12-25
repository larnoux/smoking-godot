# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed weapon-change and scope presentation: Smokin' Guns 1.1 GPL-2.0-or-later commit
# 633725a6276cf2ab1be878d37fde0c953e79668a, code/game/bg_pmove.c (PM_BeginWeaponChange,
# PM_AnimLength), code/game/bg_misc.c (the weapon animation table), code/game/g_client.c
# (ClientSpawn), code/cgame/cg_draw.c (cg.scopetime) and code/cgame/cg_weapons.c (the carried
# Gatling on a gun).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2010 Smokin' Guns
extends RefCounted
## The match presenter's first-person gun for its owner.
const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const ArsenalWeaponView = preload("res://scripts/presentation/loadouts/arsenal_weapon_view.gd")
const ScopeOverlay = preload("res://scripts/presentation/weapons/scope_overlay.gd")
const ScopeOptics = preload("res://scripts/domain/weapons/scope_optics.gd")
const GlbSceneCache = preload("res://scripts/presentation/weapons/glb_scene_cache.gd")
const WeaponCatalogue = preload("res://scripts/adapters/weapons/weapon_catalogue.gd")
const WeaponSwitchAnimation = preload("res://scripts/domain/weapons/weapon_switch_animation.gd")
const MatchAudio = preload("res://scripts/presentation/match/match_audio.gd")

## WP_GATLING's WP_ANIM_DROP and WP_ANIM_CHANGE: 26 frames at 20 ms (bg_misc.c:1233-1250).
const GATLING_DROP_MS: int = 520
const GATLING_PACK_RAISE_MS: int = 2750 - 520
## Runs out only when a refusal was lost: raising the wrong gun early is worse than empty hands.
const SWITCH_ANSWER_WAIT_MS: int = 1500

var weapon_view: Node3D = null
var _sight_blur := false
var _gun_bob := true
var _weapon_lighting: Dictionary = {}
var scope_overlay: CanvasLayer = null
var _scope_transition := ""
var _scope_transition_ms := 0
var drawn_poses: Dictionary = {}
var _weapons_warmed: bool = false
var presented_selection: String = ""
var weapon_switch_animation: bool = true
var _switch := WeaponSwitchAnimation.new()
## The old gun for the whole of a drop, so not the replica's `selected_weapon` during a change.
var _drawn_weapon: String = ""
## Only a change of it, not a repetition, retargets a running animation.
var _authoritative_weapon: String = ""
var _pending_switch_clip: String = ""
var _switch_disagreement_ms: int = 0
var gatling_firing: bool = false
var _owner_raise_shown: bool = false
var was_reloading: bool = false
var event_reload_phase: String = ""
## "life:hand:instance" -> newest pose tick applied, so an older pose never replaces a newer one.
var _last_aim_pose_ticks: Dictionary = {}
var _views: Dictionary
var _counters: Dictionary
var _audio: MatchAudio
var _read_owner_id: Callable
var _read_owner_actor: Callable
var _read_configured: Callable
var _add_overlay: Callable
var _tell_gunsmoke: Callable
var _gun_light_share: Callable
var _eye_under_water: Callable
var _note_owner_read: Callable
var _source: Object = null
var _world_parent: Node3D = null
var _weapon_recipes: Array[Dictionary] = []
var _aim_projection: bool = false
var _draws_world_guns: bool = false


func _init(views: Dictionary, counters: Dictionary, audio: MatchAudio, read_owner_id: Callable,
		read_owner_actor: Callable, read_configured: Callable, add_overlay: Callable, tell_gunsmoke: Callable,
		gun_light_share: Callable, eye_under_water: Callable, note_owner_read: Callable) -> void:
	_views = views
	_counters = counters
	_audio = audio
	_read_owner_id = read_owner_id
	_read_owner_actor = read_owner_actor
	_read_configured = read_configured
	_add_overlay = add_overlay
	_tell_gunsmoke = tell_gunsmoke
	_gun_light_share = gun_light_share
	_eye_under_water = eye_under_water
	_note_owner_read = note_owner_read


func attach(source: Object, world_parent: Node3D, weapon_recipes: Array[Dictionary], aim_projection: bool,
		draws_world_guns: bool) -> void:
	_source = source
	_world_parent = world_parent
	_weapon_recipes = weapon_recipes
	_aim_projection = aim_projection
	_draws_world_guns = draws_world_guns


func _owner_id() -> String:
	return _read_owner_id.call()


func _owner_actor() -> Node3D:
	return _read_owner_actor.call()


func select_first_family() -> void:
	var inventory: Dictionary = _owner_inventory()
	if inventory.is_empty():
		return
	if bool(inventory.get("dual_wield", false)):
		presented_selection = ""
		return
	_audio.select_owner_weapon(str(inventory.get("selected_weapon", "remington")))
	presented_selection = str(inventory.get("selected_instance_id", ""))
	if presented_selection.is_empty():
		presented_selection = str(inventory.get("selected_weapon", ""))


func build(light_grid: Variant) -> void:
	var owner_actor: Node3D = _owner_actor()
	if _owner_id().is_empty() or not is_instance_valid(owner_actor) or not owner_actor.has_method("get_camera"):
		return
	var camera: Camera3D = owner_actor.call("get_camera") as Camera3D
	if camera == null:
		return
	if _views.has(_owner_id()):
		(_views[_owner_id()] as Node3D).visible = false
	if not _weapons_warmed:
		_weapons_warmed = true
		GlbSceneCache.warm_in_background(ArsenalWeaponView.view_sources(_weapon_recipes))
	var gun: ArsenalWeaponView = ArsenalWeaponView.new()
	weapon_view = gun
	gun.name = "ArsenalWeaponView"
	camera.set_meta(&"weapon_lighting_modes", _weapon_lighting)
	camera.add_child(gun)
	# The gun's own viewport cannot see the map's light; see weapon_view_lighting.gd.
	if light_grid is RefCounted:
		camera.set_meta(&"map_light_grid_source", light_grid)
	gun.configure(camera, _world_parent)
	if owner_actor.has_method("view_weapon_land_offset"): gun.set_land_drop_source(Callable(owner_actor, "view_weapon_land_offset"))
	_tell_weapon_view_gun_bob()
	gun.set_gun_light_share(_gun_light_share.call())
	_tell_weapon_view_sight_blur()
	_tell_gunsmoke.call()
	scope_overlay = ScopeOverlay.new()
	scope_overlay.name = "ScopeOverlay"
	_add_overlay.call(scope_overlay)
	sync_owner_weapon()


func release() -> void:
	var owner_actor: Node3D = _owner_actor()
	if is_instance_valid(owner_actor):
		if owner_actor.has_method("set_scope_zoom"):
			owner_actor.call("set_scope_zoom", false)
		if owner_actor.has_method("set_boxed_world_barrel_provider"):
			owner_actor.call("set_boxed_world_barrel_provider", null)
	if is_instance_valid(weapon_view):
		if weapon_view.get_parent() != null:
			weapon_view.get_parent().remove_meta(&"weapon_lighting_modes")
			weapon_view.get_parent().remove_child(weapon_view)
		weapon_view.queue_free()
	weapon_view = null
	if is_instance_valid(scope_overlay):
		if scope_overlay.get_parent() != null:
			scope_overlay.get_parent().remove_child(scope_overlay)
		scope_overlay.queue_free()
	scope_overlay = null


func advance(elapsed: int) -> void:
	var owner_actor: Node3D = _owner_actor()
	if is_instance_valid(weapon_view):
		if is_instance_valid(owner_actor) and owner_actor.has_method("get_boxed_aim_offset"):
			weapon_view.set_free_aim_offset(owner_actor.call("get_boxed_aim_offset"))
		# Before the advance, so this frame's trail puff sees it (cg_weapons.c:1906-1909).
		if weapon_view.has_method("set_eye_under_water"):
			weapon_view.set_eye_under_water(_eye_under_water.call())
		weapon_view.advance_visual(elapsed)
		sync_owner_weapon(elapsed)
		if _draws_world_guns:
			# A mounted shot resolves from the gunner's eye, never the drawn gun: no barrel provider.
			if is_instance_valid(owner_actor) and owner_actor.has_method("set_boxed_world_barrel_provider"):
				owner_actor.call("set_boxed_world_barrel_provider", null)
		elif is_instance_valid(owner_actor) and owner_actor.has_method("get_aim") and owner_actor.has_method("set_boxed_world_barrel_provider"):
			var mounted: Node3D = weapon_view.sync_free_aim_gatling(owner_actor.call("get_aim"), owner_actor.call("is_boxed_aim_enabled")) as Node3D
			owner_actor.call("set_boxed_world_barrel_provider", mounted)


## The carried Gatling shows only for the lowering as a build starts (WP_ANIM_DROP) and the raise as a
## pack ends (WP_ANIM_CHANGE from 2,230 ms, g_sg_utils.c:394-402; cg_weapons.c:1552-1575).
func present_mount(gun: Dictionary) -> void:
	if not is_instance_valid(weapon_view) or not weapon_view.has_method("set_gatling_mount_view"):
		return
	var phase: String = str(gun.get("phase", ""))
	var phase_ms: int = int(gun.get("phase_ms", 0))
	var raising: bool = phase == "packing" and phase_ms >= GATLING_PACK_RAISE_MS
	if raising and not _owner_raise_shown:
		weapon_view.show_gatling_action("CHANGE")
	_owner_raise_shown = raising
	var carried: bool = (phase == "building" and phase_ms < GATLING_DROP_MS) or raising
	weapon_view.set_gatling_mount_view(not gun.is_empty(), carried)


## Lowers on the press, as `PM_BeginWeaponChange` does (`bg_pmove.c:3150`, `cg_predict.c:1175`).
func begin_owner_weapon_switch(weapon: String = "") -> bool:
	if not weapon_switch_animation or not _read_configured.call() or _drawn_weapon.is_empty():
		return false
	if weapon == _drawn_weapon and not _switch.running():
		return false
	if _switch.running() and (weapon.is_empty() or weapon == _switch.target_weapon):
		return false
	_start_switch(_drawn_weapon, weapon)
	_counters.weapon_switches_predicted = int(_counters.weapon_switches_predicted) + 1
	return true


func cancel_owner_weapon_switch() -> void:
	if not weapon_switch_animation or _authoritative_weapon.is_empty() or _drawn_weapon.is_empty():
		return
	if _switch.running():
		_retarget_switch(_authoritative_weapon)
		return
	if _drawn_weapon != _authoritative_weapon:
		_counters.weapon_switch_corrections = int(_counters.weapon_switch_corrections) + 1
		_start_switch(_drawn_weapon, _authoritative_weapon)


func _advance_weapon_switch(authoritative: String, alive: bool, elapsed: int) -> String:
	var authority_moved: bool = authoritative != _authoritative_weapon
	_authoritative_weapon = authoritative
	if not weapon_switch_animation or not alive or _drawn_weapon.is_empty():
		_switch.clear()
		_pending_switch_clip = ""
		_switch_disagreement_ms = 0
		# `ClientSpawn`: READY at WP_ANIM_IDLE (`g_client.c:2317-2333`).
		_drawn_weapon = authoritative if alive else ""
		return authoritative
	if authority_moved:
		if _switch.running():
			_retarget_switch(authoritative)
		elif authoritative != _drawn_weapon:
			_start_switch(_drawn_weapon, authoritative)
	if not _switch.running():
		# Adopting the authority before a guessed change's answer would snap the old gun back.
		if _drawn_weapon == authoritative:
			_switch_disagreement_ms = 0
			return _drawn_weapon
		_switch_disagreement_ms += maxi(0, elapsed)
		if _switch_disagreement_ms < SWITCH_ANSWER_WAIT_MS:
			return _drawn_weapon
		_counters.weapon_switch_corrections = int(_counters.weapon_switch_corrections) + 1
		_switch_disagreement_ms = 0
		_start_switch(_drawn_weapon, authoritative)
		return _drawn_weapon
	_switch_disagreement_ms = 0
	if _switch.phase == WeaponSwitchAnimation.PHASE_LOWERED and _switch.waited_ms >= SWITCH_ANSWER_WAIT_MS:
		_apply_switch_event(_switch.aim_at(authoritative, _clip_ms(authoritative, "CHANGE")))
	_apply_switch_event(_switch.advance(maxi(0, elapsed)))
	_drawn_weapon = _switch.drawn_weapon
	return _drawn_weapon


func _start_switch(from_weapon: String, to_weapon: String) -> void:
	_apply_switch_event(_switch.begin(from_weapon, _clip_ms(from_weapon, "DROP")))
	if _switch.running():
		_counters.weapon_switches = int(_counters.weapon_switches) + 1
		if _switch.phase == WeaponSwitchAnimation.PHASE_LOWERING and is_instance_valid(weapon_view) and weapon_view.has_method("show_switch_action"):
			weapon_view.show_switch_action("DROP")
	if not to_weapon.is_empty():
		_apply_switch_event(_switch.aim_at(to_weapon, _clip_ms(to_weapon, "CHANGE")))


func _retarget_switch(weapon: String) -> void:
	if weapon.is_empty() or weapon == _switch.target_weapon:
		return
	if _switch.phase == WeaponSwitchAnimation.PHASE_RAISING:
		if weapon == _switch.drawn_weapon:
			return
		_counters.weapon_switch_corrections = int(_counters.weapon_switch_corrections) + 1
		_start_switch(_switch.drawn_weapon, weapon)
		return
	_apply_switch_event(_switch.aim_at(weapon, _clip_ms(weapon, "CHANGE")))


func _apply_switch_event(event: String) -> void:
	if event == WeaponSwitchAnimation.EVENT_RAISED:
		_pending_switch_clip = "CHANGE"


## Milliseconds, from `PM_AnimLength`'s table (`bg_pmove.c:117-130`, `bg_misc.c:42` onwards).
func _clip_ms(weapon: String, action: String) -> int:
	var animations: Variant = _recipe_for(weapon).get("animations", {})
	if not (animations is Dictionary):
		return 0
	var clip: Variant = (animations as Dictionary).get(action, {})
	if not (clip is Dictionary):
		return 0
	return maxi(0, int((clip as Dictionary).get("duration_ms", 0)))


func owner_weapon_switch_state() -> Dictionary:
	return {
		"phase": _switch.phase,
		"drawn_weapon": _drawn_weapon,
		"target_weapon": _switch.target_weapon,
		"remaining_ms": _switch.remaining_ms,
		"progress": _switch.progress(),
	}


func sync_owner_weapon(elapsed: int = 0) -> void:
	if _owner_id().is_empty() or _source == null:
		return
	var replica: ParticipantReplica = _source.call("replica_of", _owner_id(), true)
	_note_owner_read.call(replica)
	var inventory: Dictionary = replica.inventory
	if inventory.is_empty():
		return
	var authoritative: String = str(inventory.get("selected_weapon", "remington"))
	var selected_instance: String = str(inventory.get("selected_instance_id", ""))
	var dual: Dictionary = inventory.get("dual", {}) if inventory.get("dual", {}) is Dictionary else {}
	var selected: String = authoritative if bool(inventory.get("dual_wield", false)) \
		else _advance_weapon_switch(authoritative, bool(inventory.get("alive", true)), elapsed)
	# During a drop the replica's instance and pose belong to a gun not yet on screen.
	var drawn_is_authoritative: bool = selected == authoritative
	if not drawn_is_authoritative:
		selected_instance = ""
	var selection_key: String = selected_instance if not selected_instance.is_empty() else selected
	if bool(inventory.get("dual_wield", false)):
		_switch.clear()
		_drawn_weapon = ""
		was_reloading = false
		var left: Dictionary = dual.get("left", {}) if dual.get("left", {}) is Dictionary else {}
		var right: Dictionary = dual.get("right", {}) if dual.get("right", {}) is Dictionary else {}
		if left.is_empty() or right.is_empty():
			return
		var key: String = "dual:%s:%s" % [str(left.get("instance_id", "")), str(right.get("instance_id", ""))]
		if key != presented_selection:
			_last_aim_pose_ticks.clear()
		if is_instance_valid(weapon_view):
			weapon_view.select_pistol_pair(left, right, _recipe_for(str(left.get("id", ""))), _recipe_for(str(right.get("id", ""))))
			weapon_view.present_dual_snapshot(dual)
			_apply_owner_poses(replica, {
				"left": {"instance_id": str(left.get("instance_id", "")), "weapon_id": canonical_weapon_id(str(left.get("id", "")))},
				"right": {"instance_id": str(right.get("instance_id", "")), "weapon_id": canonical_weapon_id(str(right.get("id", "")))},
			})
		if key != presented_selection:
			_audio.select_owner_pair(str(left.get("id", "")), str(right.get("id", "")), str(left.get("instance_id", "")), str(right.get("instance_id", "")))
		presented_selection = key
		return
	if selection_key != presented_selection:
		_last_aim_pose_ticks.clear()
	if is_instance_valid(weapon_view):
		if selection_key != presented_selection:
			was_reloading = false
		weapon_view.select_weapon(selected, _recipe_for(selected))
		if not _pending_switch_clip.is_empty():
			if weapon_view.has_method("show_switch_action"):
				weapon_view.show_switch_action(_pending_switch_clip)
			_pending_switch_clip = ""
		if drawn_is_authoritative:
			_apply_owner_poses(replica, {"single": {"instance_id": selected_instance, "weapon_id": canonical_weapon_id(selected)}})
		var phase: String = replica.reload_phase if not replica.reload_phase.is_empty() else event_reload_phase
		# An inactive reload update resets the view: once when a reload ends, never over a switch clip.
		if (replica.reloading or was_reloading) and drawn_is_authoritative and not _switch.running():
			weapon_view.set_reload_progress(replica.reloading, replica.reload_progress, phase)
		was_reloading = replica.reloading
		if selected == "gatling" and not _draws_world_guns:
			# Zero is a legal place to stand a gatling, so the position cannot say whether there is one.
			if replica.gatling_placed:
				weapon_view.set_gatling_placement(replica.gatling_origin, replica.gatling_yaw)
			weapon_view.present_gatling_state(replica.gatling_deployed, gatling_firing, replica.reloading, replica.reload_progress)
			gatling_firing = false
	if selection_key != presented_selection:
		_audio.clear_owner_pair()
		_audio.select_owner_weapon(canonical_weapon_id(selected))
	presented_selection = selection_key
	_audio.sync_held_fuse(inventory, selected)
	_sync_scope(inventory, elapsed)


## The snapshot says which change runs, not for how long: the clock restarts here with the change,
## as `cg.scopetime` does (cg_draw.c:4376-4387).
func _sync_scope(inventory: Dictionary, elapsed: int) -> void:
	var transition: String = str(inventory.get("scope_transition", ""))
	if transition != _scope_transition:
		_scope_transition = transition
		_scope_transition_ms = 0
	else:
		_scope_transition_ms += maxi(0, elapsed)
	var fitted: bool = bool(inventory.get("scope_fitted", false))
	var scoped: bool = bool(inventory.get("scoped", false))
	if is_instance_valid(weapon_view) and weapon_view.has_method("set_scope_state"):
		weapon_view.set_scope_state(fitted, scoped, ScopeOptics.slide_factor(transition, _scope_transition_ms))
	if is_instance_valid(scope_overlay):
		scope_overlay.call("set_scoped", scoped)
	var owner_actor: Node3D = _owner_actor()
	if is_instance_valid(owner_actor) and owner_actor.has_method("set_scope_zoom"):
		owner_actor.call("set_scope_zoom", scoped)


## The view shows the same simulation-owned pose that resolved the shot. Each hand's pose is checked
## on its own, so one stale hand does not blank the other.
func _apply_owner_poses(replica: ParticipantReplica, expected: Dictionary) -> void:
	var poses: Array = replica.aim_poses
	if poses.is_empty():
		_set_authoritative_aim(false)
		return
	_set_authoritative_aim(true)
	var applied: int = 0
	var seen: Dictionary = {}
	var owner_actor: Node3D = _owner_actor()
	for value: Variant in poses:
		if not value is Dictionary:
			_counters.aim_poses_rejected = int(_counters.aim_poses_rejected) + 1
			continue
		var pose: Dictionary = value
		var hand: String = str(pose.get("hand", ""))
		var instance_id: String = str(pose.get("instance_id", ""))
		var binding: Dictionary = expected.get(hand, {}) if expected.get(hand, {}) is Dictionary else {}
		var tick: int = int(pose.get("tick", -1))
		var key: String = "%d:%s:%s" % [replica.life, hand, instance_id]
		if seen.has(hand) or binding.is_empty() or not bool(pose.get("ok", false)) \
				or str(pose.get("actor_id", "")) != replica.id or int(pose.get("life", -1)) != replica.life \
				or instance_id != str(binding.get("instance_id", "")) or str(pose.get("weapon_id", "")) != str(binding.get("weapon_id", "")) \
				or tick < int(_last_aim_pose_ticks.get(key, -1)):
			_counters.aim_poses_rejected = int(_counters.aim_poses_rejected) + 1
			continue
		seen[hand] = true
		if not bool(weapon_view.set_authoritative_aim_binding(replica.id, replica.life, instance_id, hand)):
			_counters.aim_poses_rejected = int(_counters.aim_poses_rejected) + 1
			continue
		if _aim_projection and (hand == "single" or hand == "right") and is_instance_valid(owner_actor) and owner_actor.has_method("set_authoritative_aim_pose"):
			if not bool(owner_actor.call("set_authoritative_aim_pose", pose)):
				_counters.aim_poses_rejected = int(_counters.aim_poses_rejected) + 1
				continue
		if not bool(weapon_view.apply_authoritative_aim_pose(pose)):
			_counters.aim_poses_rejected = int(_counters.aim_poses_rejected) + 1
			push_warning("MatchPresenter: the V2 view rejected an authoritative pose")
			continue
		_last_aim_pose_ticks[key] = tick
		drawn_poses[hand] = pose
		_counters.aim_poses_applied = int(_counters.aim_poses_applied) + 1
		applied += 1
	if applied == 0:
		_set_authoritative_aim(false)


func _set_authoritative_aim(enabled: bool) -> void:
	if not enabled:
		drawn_poses.clear()
	weapon_view.set_authoritative_aim_enabled(enabled)
	var owner_actor: Node3D = _owner_actor()
	if _aim_projection and is_instance_valid(owner_actor) and owner_actor.has_method("set_authoritative_aim_enabled"):
		owner_actor.call("set_authoritative_aim_enabled", enabled)


func _owner_inventory() -> Dictionary:
	if _owner_id().is_empty():
		return {}
	var replica: ParticipantReplica = _source.call("replica_of", _owner_id(), true)
	return replica.inventory


func _recipe_for(id: String) -> Dictionary:
	var canonical: String = canonical_weapon_id(id)
	for recipe: Dictionary in _weapon_recipes:
		if str(recipe.get("id", "")) == canonical:
			return recipe
	return {}


static func canonical_weapon_id(id: String) -> String:
	var canonical := WeaponCatalogue.canonical(id)
	return id if canonical.is_empty() else canonical


func set_weapon_visible(value: bool, owner_body_visible: bool, spectating: bool) -> void:
	if not is_instance_valid(weapon_view):
		return
	weapon_view.reset_view()
	# Here, not at the call sites, so nothing that brings the weapon back arms a spectator.
	weapon_view.set_weapon_visible(value and not owner_body_visible and not spectating)


func reset_aim_generation() -> void:
	presented_selection = ""
	_last_aim_pose_ticks.clear()
	_switch.clear()
	_pending_switch_clip = ""
	_switch_disagreement_ms = 0
	_drawn_weapon = ""
	if is_instance_valid(weapon_view):
		weapon_view.reset_authoritative_aim_generation()
	var owner_actor: Node3D = _owner_actor()
	if _aim_projection and is_instance_valid(owner_actor) and owner_actor.has_method("set_authoritative_aim_enabled"):
		owner_actor.call("set_authoritative_aim_enabled", false)


## A departure from the original, which has no iron sights.
func set_sight_blur(enabled: bool) -> void:
	_sight_blur = enabled
	_tell_weapon_view_sight_blur()


func sight_blur() -> bool:
	return _sight_blur


func _tell_weapon_view_sight_blur() -> void:
	if is_instance_valid(weapon_view) and weapon_view.has_method("set_sight_blur_enabled"):
		weapon_view.set_sight_blur_enabled(_sight_blur)


func set_weapon_lighting(mode: String) -> void:
	_weapon_lighting["vanilla"] = mode


## `CG_CalculateWeaponPosition`'s bob and sway. Drawn only: the shot, the bores and the aim never see it.
func set_gun_bob(enabled: bool) -> void:
	_gun_bob = enabled
	_tell_weapon_view_gun_bob()


func gun_bob() -> bool:
	return _gun_bob


func _gun_bob_source() -> Callable:
	var owner_actor: Node3D = _owner_actor()
	if not _gun_bob or not is_instance_valid(owner_actor) or not owner_actor.has_method("attached_view"):
		return Callable()
	var owner_view: Object = owner_actor.call("attached_view")
	if owner_view == null or not owner_view.has_method("weapon_bob"):
		return Callable()
	return Callable(owner_view, "weapon_bob")


func _tell_weapon_view_gun_bob() -> void:
	if is_instance_valid(weapon_view) and weapon_view.has_method("set_weapon_bob_source"):
		weapon_view.set_weapon_bob_source(_gun_bob_source())
