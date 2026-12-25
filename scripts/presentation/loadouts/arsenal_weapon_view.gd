extends Node3D
## First-person view selector; owns no gameplay state.

const RegisteredView = preload("res://scripts/presentation/weapons/registered_weapon_view.gd")
const GatlingAssemblyView = preload("res://scripts/presentation/weapons/gatling_assembly_view.gd")
const DualPistolView = preload("res://scripts/presentation/loadouts/dual_pistol_view.gd")
const GunSmoke = preload("res://scripts/presentation/weapons/gun_smoke.gd")
const MuzzleFlash = preload("res://scripts/presentation/weapons/muzzle_flash.gd")
const IronSightProfileLoader = preload("res://scripts/adapters/weapons/iron_sight_profile_loader.gd")
const NearFieldBlur = preload("res://scripts/presentation/weapons/near_field_blur.gd")

var view: Node3D
var selected_weapon := ""
var _selected_source_weapon_id := ""
var view_parent: Camera3D
var gatling_world_parent: Node3D
var gatling_assembly: Node3D
## `scope_mode_changed` sets this a moment early; `set_scope_state` corrects it the same frame.
var scope_enabled := false
var _scope_fitted := false
var _scope_slide := 0.0
var _gatling_placement_valid := false
var _gatling_origin := Vector3.ZERO
var _gatling_yaw := 0.0
var _gatling_firing := false
var _gatling_reloading := false
var _gatling_reload_progress := 0.0
var _gatling_deployed := false
var _reload_visual_action := ""
var _free_aim_offset := Vector2.ZERO
var _free_aim_vector_visible := false
var _free_aim_aligned := false
var _free_aim_debug_level := 0
var _iron_sight_requested := false
## The knife's STAT_WP_MODE outlives the view: a knife comes back in the mode it was left in,
## and only the host's events change it.
var _knife_throw_mode := false
var _authoritative_aim_enabled := false
## The next three are kept here because a weapon switch builds a new view.
var _gun_light_share := 1.0
var _land_drop_source: Callable
var _weapon_bob_source: Callable
var authoritative_aim_error := ""
## The original's cg_gunsmoke: the local player's own muzzle trail.
var _detailed_gunsmoke := true
var _eye_under_water := false
## In the MAIN world, never a weapon's private viewport; made at the first shot.
var _gunsmoke: Node3D
var _world_light: OmniLight3D
var _effects_parent_node: Node
var _effects_random := RandomNumberGenerator.new()
var _sight_blur_enabled := false
## Each a child of its view, so it is freed with the view.
var _sight_blurs: Array[Node] = []
var uses_original: bool:
	get: return bool(view.get("uses_original")) if is_instance_valid(view) and _has_property(view, "uses_original") else false
var status: String:
	get: return str(view.get("status")) if is_instance_valid(view) and _has_property(view, "status") else "Unavailable"

## So the GLBs can be decoded ahead of the first switch (GlbSceneCache.warm_in_background).
static func view_sources(recipes: Array[Dictionary]) -> Array[String]:
	var sources: Array[String] = []
	for recipe: Dictionary in recipes:
		var model: Variant = recipe.get("view_model", null)
		var source: String = str((model as Dictionary).get("source_id", "")) if model is Dictionary else ""
		if source.is_empty():
			source = str(recipe.get("view_source_id", ""))
		if not source.is_empty() and source not in sources:
			sources.append(source)
	return sources


func configure(camera: Camera3D, assembly_parent: Node3D = null) -> void:
	view_parent = camera
	gatling_world_parent = assembly_parent

func select_weapon(id: String, recipe: Dictionary = {}) -> void:
	if id == selected_weapon and is_instance_valid(view): return
	selected_weapon = id
	_selected_source_weapon_id = str(recipe.get("id", id))
	scope_enabled = false
	_clear_gatling_assembly()
	if is_instance_valid(view): view.queue_free()
	view = RegisteredView.new()
	view.set("definition", recipe)
	view.set("empty_handed", id.is_empty())
	# A direct camera child: the source-overlay setup reads get_parent() as Camera3D.
	if view_parent != null:
		view_parent.add_child(view)
	else:
		add_child(view)
	view.visible = visible
	_apply_iron_sight_record(str(recipe.get("id", id)))
	_apply_iron_sight_requested()
	_apply_throw_mode()
	_apply_scope_state()
	_apply_free_aim_offset()
	_apply_free_aim_vector_visible()
	_apply_free_aim_aligned()
	_apply_free_aim_debug_level()
	_apply_gun_light_share()
	_apply_land_drop_source()
	_apply_weapon_bob_source()
	if _authoritative_aim_enabled:
		view.call("set_authoritative_aim_enabled", true)
	_apply_sight_blur()

## Only switches observers: selecting two models cannot grant or equip a second pistol.
func select_pistol_pair(left: Dictionary, right: Dictionary, left_recipe: Dictionary, right_recipe: Dictionary) -> void:
	var key := "dual:%s:%s" % [str(left.instance_id), str(right.instance_id)]
	if key == selected_weapon and is_instance_valid(view): return
	selected_weapon = key
	_selected_source_weapon_id = ""
	scope_enabled = false
	_reload_visual_action = ""
	_clear_gatling_assembly()
	if is_instance_valid(view): view.queue_free()
	view = DualPistolView.new()
	add_child(view)
	view.call("configure", view_parent)
	view.call("select_pair", str(left.id), str(right.id), left_recipe, right_recipe, str(left.instance_id), str(right.instance_id))
	view.call("set_weapon_visible", visible)
	_apply_free_aim_offset()
	_apply_free_aim_vector_visible()
	_apply_free_aim_aligned()
	_apply_gun_light_share()
	_apply_land_drop_source()
	_apply_weapon_bob_source()
	if _authoritative_aim_enabled:
		view.call("set_authoritative_aim_enabled", true)
	_apply_sight_blur()


## `slide` is how far toward the eye the rifle is drawn (`scope_optics.slide_factor`).
func set_scope_state(fitted: bool, scoped: bool, slide: float) -> void:
	scope_enabled = scoped
	_scope_fitted = fitted
	_scope_slide = slide
	_apply_scope_state()


func _apply_scope_state() -> void:
	if not is_instance_valid(view):
		return
	if view.has_method("set_scope_fitted"):
		view.call("set_scope_fitted", _scope_fitted)
	if view.has_method("set_scope_slide"):
		view.call("set_scope_slide", _scope_slide)


func set_authoritative_aim_enabled(enabled: bool) -> void:
	_authoritative_aim_enabled = enabled
	authoritative_aim_error = ""
	if is_instance_valid(view) and view.has_method("set_authoritative_aim_enabled"):
		view.call("set_authoritative_aim_enabled", enabled)


## A new match can reuse actor, life and instance strings while its aim tick restarts;
## a fresh observer keeps an old view from rejecting new poses.
func reset_authoritative_aim_generation() -> void:
	_authoritative_aim_enabled = false
	authoritative_aim_error = ""
	if is_instance_valid(view):
		view.visible = false
		view.queue_free()
	view = null
	selected_weapon = ""
	_selected_source_weapon_id = ""
	_reload_visual_action = ""
	_clear_muzzle_effects()


func set_authoritative_aim_binding(actor_id: String, life: int, instance_id: String, hand: String = "single") -> bool:
	if not is_instance_valid(view) or not view.has_method("set_authoritative_aim_binding"):
		authoritative_aim_error = "selected view cannot bind authoritative aim"
		return false
	if not (view is DualPistolView) and hand != "single":
		authoritative_aim_error = "single weapon cannot bind another hand"
		return false
	var accepted: bool = view.call("set_authoritative_aim_binding", actor_id, life, instance_id, hand)
	authoritative_aim_error = "" if accepted else str(view.get("authoritative_aim_error"))
	return accepted


func apply_authoritative_aim_pose(pose: Dictionary) -> bool:
	if not _authoritative_aim_enabled or not is_instance_valid(view):
		authoritative_aim_error = "authoritative arsenal view is disabled or unselected"
		return false
	if view is DualPistolView:
		var accepted: bool = view.call("apply_authoritative_aim_pose", pose)
		authoritative_aim_error = "" if accepted else str(view.get("authoritative_aim_error"))
		return accepted
	var expected := _selected_source_weapon_id
	if str(pose.get("hand", "")) != "single" or str(pose.get("weapon_id", "")) != expected:
		authoritative_aim_error = "pose weapon or single-hand identity mismatch"
		return false
	if not view.has_method("apply_authoritative_aim_pose"):
		authoritative_aim_error = "selected view cannot consume an authoritative pose"
		return false
	var accepted: bool = view.call("apply_authoritative_aim_pose", pose)
	authoritative_aim_error = "" if accepted else str(view.get("authoritative_aim_error"))
	return accepted


## Presentation-only yaw/pitch lead in radians, kept so a newly selected view takes the same pose.
func set_free_aim_offset(offset: Vector2) -> void:
	_free_aim_offset = _finite_offset(offset)
	_apply_free_aim_offset()


func get_free_aim_barrel_screen() -> Dictionary:
	if is_instance_valid(view) and view.has_method("get_free_aim_barrel_screen"):
		return view.call("get_free_aim_barrel_screen") as Dictionary
	return {"valid": false, "muzzle": Vector2.ZERO, "forward": Vector2.ZERO, "muzzle_depth": 0.0, "forward_depth": 0.0}


func set_free_aim_aligned(value: bool) -> void:
	_free_aim_aligned = value
	_apply_free_aim_aligned()


func set_free_aim_vector_visible(value: bool) -> void:
	_free_aim_vector_visible = value
	_apply_free_aim_vector_visible()
## Levels: `sight_debug_markers.gd`.
func set_free_aim_debug_level(value: int) -> void:
	_free_aim_debug_level = value
	_apply_free_aim_debug_level()

func present_dual_snapshot(snapshot: Dictionary) -> void:
	if is_instance_valid(view) and view is DualPistolView:
		view.call("present_snapshot", snapshot)

func advance_visual(elapsed_ms: int) -> void:
	if is_instance_valid(view) and view.has_method("advance_visual"): view.call("advance_visual", elapsed_ms)
	if is_instance_valid(gatling_assembly):
		gatling_assembly.call("present", maxi(elapsed_ms, 0), _gatling_firing, _gatling_reloading, _gatling_reload_progress)
	_advance_muzzle_effects(elapsed_ms)

## Sent after the semantic events, so the animation reload_started chose is kept.
func set_reload_progress(active: bool, progress: float, phase: String = "") -> void:
	if is_instance_valid(view) and view.has_method("set_reload_phase"):
		var requested_phase := _reload_visual_action if phase == "initial" and not _reload_visual_action.is_empty() else phase
		view.call("set_reload_phase", active, requested_phase, progress)
	if not active:
		_reload_visual_action = ""

func set_weapon_visible(value: bool) -> void:
	visible = value
	if is_instance_valid(view) and view is DualPistolView:
		view.call("set_weapon_visible", value)
		return
	if is_instance_valid(view):
		view.visible = value and not _gatling_deployed
		var overlay := view.get_node_or_null("RegisteredWeaponOverlay") as CanvasLayer
		if overlay != null: overlay.visible = value and not _gatling_deployed
	if is_instance_valid(gatling_assembly): gatling_assembly.visible = value


## An already-approved world pose; this does no placement query.
func set_gatling_placement(origin: Vector3, yaw: float) -> void:
	_gatling_placement_valid = origin.is_finite() and is_finite(yaw)
	if not _gatling_placement_valid:
		return
	_gatling_origin = origin
	_gatling_yaw = yaw
	if is_instance_valid(gatling_assembly):
		_apply_gatling_placement()


func present_gatling_state(deployed: bool, firing: bool, reloading: bool, reload_progress: float) -> void:
	if not deployed or not is_instance_valid(gatling_assembly):
		return
	_gatling_firing = firing
	_gatling_reloading = reloading
	_gatling_reload_progress = clampf(reload_progress, 0.0, 1.0)
	gatling_assembly.call("present", 0, _gatling_firing, _gatling_reloading, _gatling_reload_progress)


## Unboxed (Vanilla) keeps the original fixed placement pose.
func sync_free_aim_gatling(aim: Vector2, boxed: bool) -> Node3D:
	if not _gatling_deployed or not is_instance_valid(gatling_assembly):
		return null
	if boxed:
		gatling_assembly.rotation.y = aim.x + _free_aim_offset.x + PI * 0.5
		gatling_assembly.call("set_free_aim_pitch", aim.y + _free_aim_offset.y)
	else:
		_apply_gatling_placement()
		gatling_assembly.call("set_free_aim_pitch", 0.0)
	gatling_assembly.call("set_free_aim_vector_visible", boxed and _free_aim_vector_visible)
	return gatling_assembly

## When the presenter draws the worked gun as a world gun, this only hides the carried one;
## `carried_visible` is the source's lowering and raise around a build and a pack.
func set_gatling_mount_view(mounted: bool, carried_visible: bool) -> void:
	var hidden: bool = mounted and not carried_visible
	if hidden == _gatling_deployed and not is_instance_valid(gatling_assembly):
		return
	if is_instance_valid(gatling_assembly):
		_clear_gatling_assembly()
	_gatling_deployed = hidden
	_set_gatling_carry_visible(true)


func show_gatling_action(action: String) -> void:
	show_switch_action(action)


## WP_ANIM_DROP for the gun going, WP_ANIM_CHANGE for the one coming up (bg_pmove.c:1998,
## :2151). A pistol pair runs its own clock and is left alone.
func show_switch_action(action: String) -> bool:
	if not is_instance_valid(view) or view is DualPistolView or not view.has_method("show_action"):
		return false
	view.call("show_action", action)
	return true


## `own_trail` false: the presenter's simulated gun smoke drew the trail; flash, light and clip
## are unchanged.
func present_event(event: Dictionary, own_trail: bool = true) -> void:
	if not is_instance_valid(view): return
	if view is DualPistolView:
		# Only an accepted event names a hand; a stale or invalid shot arms nothing.
		var accepted_hand: String = view.call("present_event", event)
		if str(event.get("kind", "")) == "shot" and not accepted_hand.is_empty():
			var pair_id := str(event.get("weapon_id", ""))
			if pair_id.is_empty():
				pair_id = str(view.get("left_id") if accepted_hand == "left" else view.get("right_id"))
			if own_trail:
				_arm_gun_smoke(pair_id, 0 if accepted_hand == "left" else 1)
			_sync_muzzle_light()
		return
	var kind := str(event.get("kind", ""))
	if kind == "deploy_started":
		# PM_WeaponAction starts WP_ANIM_DROP with the build (bg_pmove.c:2822).
		show_gatling_action("DROP")
		return
	if kind == "deploy_completed":
		_create_gatling_assembly()
		return
	if kind in ["undeploy_started", "undeploy_completed", "deploy_rejected", "undeploy_rejected"]:
		if kind == "undeploy_completed":
			_clear_gatling_assembly()
			_set_gatling_carry_visible(true)
		return
	if kind == "scope_mode_changed":
		scope_enabled = bool(event.get("enabled", false))
		return
	if kind == "mode_changed":
		# Flag first: the event's clip is the switch, and the mode decides what the hand
		# holds once it has run out.
		_knife_throw_mode = str(event.get("mode", "")) == "throw"
		_apply_throw_mode()
	if kind == "ignite" and view.has_method("set_lit"):
		view.call("set_lit", true)
	elif kind == "projectile_spawn" and str(event.get("weapon_id", "")) in ["wp_molotov", "wp_dynamite"] and view.has_method("set_lit"):
		# The lit one has left the hand; whatever is drawn next is a fresh one.
		view.call("set_lit", false)
	# The flash below is the shot's one flash, for every view.
	if kind in ["shot", "melee"] and view.has_method("show_action") and str(event.get("animation", "")).is_empty(): view.call("show_action", "ALT_FIRE" if bool(event.get("alternate", false)) else "FIRE")
	elif kind in ["reload_started", "reload_inserted", "reload_finished", "reload_completed"] and view.has_method("set_reload_phase"):
		var animation := str(event.get("animation", ""))
		var phase := str(event.get("phase", ""))
		if kind == "reload_started" and not animation.is_empty(): _reload_visual_action = animation
		var requested_phase := _reload_visual_action if phase == "initial" and not _reload_visual_action.is_empty() else phase
		var active := kind not in ["reload_finished", "reload_completed"] and phase != "final"
		view.call("set_reload_phase", active, requested_phase, float(event.get("progress", 0.0)))
		if not active: _reload_visual_action = ""
	if view.has_method("show_action") and not str(event.get("animation", "")).is_empty(): view.call("show_action", str(event.get("animation", "")))
	if kind == "shot":
		_muzzle_effects_for_shot(event, own_trail)

func reset_view() -> void:
	if is_instance_valid(view) and view.has_method("reset_view"): view.call("reset_view")
	_clear_muzzle_effects()
	scope_enabled = false
	_scope_fitted = false
	_scope_slide = 0.0
	_apply_scope_state()
	_reload_visual_action = ""
	# A new life starts from the source's MODE_STAB.
	_knife_throw_mode = false
	_apply_throw_mode()
	_clear_gatling_assembly()
	_set_gatling_carry_visible(true)

func _exit_tree() -> void:
	if is_instance_valid(view): view.queue_free()
	_clear_gatling_assembly()
	_free_muzzle_effects()


func _create_gatling_assembly() -> void:
	if not _gatling_placement_valid or gatling_world_parent == null:
		return
	_clear_gatling_assembly()
	gatling_assembly = GatlingAssemblyView.new()
	gatling_assembly.name = "GatlingAssembly"
	gatling_world_parent.add_child(gatling_assembly)
	_apply_gatling_placement()
	_gatling_deployed = true
	gatling_assembly.visible = visible
	_set_gatling_carry_visible(false)


func _apply_gatling_placement() -> void:
	if not is_instance_valid(gatling_assembly): return
	gatling_assembly.global_position = _gatling_origin
	gatling_assembly.scale = Vector3.ONE / 32.0
	gatling_assembly.rotation.y = _gatling_yaw + PI * 0.5


func _clear_gatling_assembly() -> void:
	if is_instance_valid(gatling_assembly): gatling_assembly.queue_free()
	gatling_assembly = null
	_gatling_firing = false
	_gatling_reloading = false
	_gatling_reload_progress = 0.0
	_gatling_deployed = false


## A deployed world gun replaces the carried renderer; `visible` still governs death and menu hiding.
func _set_gatling_carry_visible(value: bool) -> void:
	if not is_instance_valid(view): return
	view.visible = value and visible and not _gatling_deployed
	var overlay := view.get_node_or_null("RegisteredWeaponOverlay") as CanvasLayer
	if overlay != null: overlay.visible = value and visible and not _gatling_deployed

func _has_property(node: Object, property: String) -> bool:
	for item: Dictionary in node.get_property_list():
		if str(item.get("name", "")) == property: return true
	return false


func _apply_free_aim_offset() -> void:
	if is_instance_valid(view) and view.has_method("set_free_aim_offset"):
		view.call("set_free_aim_offset", _free_aim_offset)


func _apply_free_aim_vector_visible() -> void:
	if is_instance_valid(view) and view.has_method("set_free_aim_vector_visible"):
		view.call("set_free_aim_vector_visible", _free_aim_vector_visible)


func _apply_free_aim_aligned() -> void:
	if is_instance_valid(view) and view.has_method("set_free_aim_aligned"):
		view.call("set_free_aim_aligned", _free_aim_aligned)


func _apply_free_aim_debug_level() -> void:
	if is_instance_valid(view) and view.has_method("set_free_aim_debug_level"):
		view.call("set_free_aim_debug_level", _free_aim_debug_level)


func set_iron_sight_requested(value: bool) -> void:
	_iron_sight_requested = value
	_apply_iron_sight_requested()


func iron_sight_blend() -> float:
	if is_instance_valid(view) and view.has_method("iron_sight_blend"):
		return float(view.call("iron_sight_blend"))
	return 0.0


func iron_sight_available() -> bool:
	return is_instance_valid(view) and view.has_method("iron_sight_available") and bool(view.call("iron_sight_available"))


func iron_sight_fov_scale() -> float:
	if is_instance_valid(view) and view.has_method("iron_sight_fov_scale"):
		return float(view.call("iron_sight_fov_scale"))
	return 1.0


## Only the knife has this mode: every other recipe shares the same view family,
## and a remembered throw mode must not stop one of them idling.
func _apply_throw_mode() -> void:
	if not is_instance_valid(view) or not view.has_method("set_throw_mode"):
		return
	var knife: bool = _selected_source_weapon_id in ["wp_knife", "knife"]
	view.call("set_throw_mode", _knife_throw_mode and knife)


func _apply_iron_sight_requested() -> void:
	if is_instance_valid(view) and view.has_method("set_iron_sight_requested"):
		view.call("set_iron_sight_requested", _iron_sight_requested)


## Free-aim posing reads the record's sight line so sights, barrel and shot agree; the aimed
## pose stays off until requested.
func _apply_iron_sight_record(weapon_id: String) -> void:
	if is_instance_valid(view) and view.has_method("set_iron_sight_record"):
		view.call("set_iron_sight_record", IronSightProfileLoader.shared_record_for(weapon_id))


func _finite_offset(offset: Vector2) -> Vector2:
	return Vector2(offset.x if is_finite(offset.x) else 0.0, offset.y if is_finite(offset.y) else 0.0)

## `graphics.gun_ambient_light`: the share (0..1) of its own light the gun keeps against the map's.
func set_gun_light_share(wanted: float) -> void:
	_gun_light_share = wanted
	_apply_gun_light_share()


func _apply_gun_light_share() -> void:
	if is_instance_valid(view) and view.has_method("set_gun_light_share"):
		view.call("set_gun_light_share", _gun_light_share)


## `graphics.sight_blur`: one `near_field_blur.gd`, at its own defaults, per registered view
## in hand, now and after every switch. Off detaches and frees each and makes nothing.
func set_sight_blur_enabled(on: bool) -> void:
	if on == _sight_blur_enabled:
		return
	_sight_blur_enabled = on
	_apply_sight_blur()


func sight_blur_enabled() -> bool:
	return _sight_blur_enabled


func sight_blurs() -> Array[Node]:
	_prune_sight_blurs()
	return _sight_blurs.duplicate()


func _apply_sight_blur() -> void:
	_prune_sight_blurs()
	if not _sight_blur_enabled:
		for blur: Node in _sight_blurs:
			blur.call("detach")
			if blur.get_parent() != null:
				blur.get_parent().remove_child(blur)
			blur.free()
		_sight_blurs.clear()
		return
	for target: Node3D in _sight_blur_targets():
		if _blur_of(target) != null:
			continue
		var blur: Node = NearFieldBlur.new()
		blur.name = "SightBlur"
		if bool(blur.call("attach", target)):
			_sight_blurs.append(blur)
		else:
			blur.free()


func _sight_blur_targets() -> Array[Node3D]:
	var targets: Array[Node3D] = []
	if not is_instance_valid(view):
		return targets
	if view is DualPistolView:
		for hand: Variant in [view.get("left_view"), view.get("right_view")]:
			if is_instance_valid(hand) and hand is Node3D:
				targets.append(hand as Node3D)
	elif view.get_script() == RegisteredView:
		targets.append(view)
	return targets


func _blur_of(target: Node3D) -> Node:
	for blur: Node in _sight_blurs:
		if blur.get_parent() == target:
			return blur
	return null


func _prune_sight_blurs() -> void:
	var live: Array[Node] = []
	for blur: Node in _sight_blurs:
		if is_instance_valid(blur) and not blur.is_queued_for_deletion() and is_instance_valid(blur.get_parent()) and not blur.get_parent().is_queued_for_deletion():
			live.append(blur)
	_sight_blurs = live


## The mounted Gatling is the world's model, not a gun hung off the view, and takes none.
func set_land_drop_source(source: Callable) -> void:
	_land_drop_source = source
	_apply_land_drop_source()


func _apply_land_drop_source() -> void:
	if not is_instance_valid(view):
		return
	if view.has_method("set_land_drop_source"):
		view.call("set_land_drop_source", _land_drop_source)
	elif "land_drop_source" in view:
		view.set("land_drop_source", _land_drop_source)


func set_weapon_bob_source(source: Callable) -> void:
	_weapon_bob_source = source
	_apply_weapon_bob_source()


func _apply_weapon_bob_source() -> void:
	if not is_instance_valid(view):
		return
	if view.has_method("set_weapon_bob_source"):
		view.call("set_weapon_bob_source", _weapon_bob_source)
	elif "weapon_bob_source" in view:
		view.set("weapon_bob_source", _weapon_bob_source)


func set_detailed_gunsmoke(enabled: bool) -> void:
	_detailed_gunsmoke = enabled


## Under water the original adds no trail puff, though the trail timer runs.
func set_eye_under_water(under_water: bool) -> void:
	_eye_under_water = under_water


## The Gatling is skipped: the standing gun has its own muzzle.
func _muzzle_effects_for_shot(event: Dictionary, own_trail: bool = true) -> void:
	var weapon_id := str(event.get("weapon_id", ""))
	if weapon_id.is_empty():
		weapon_id = _selected_source_weapon_id if not _selected_source_weapon_id.is_empty() else selected_weapon
	if weapon_id == "wp_gatling" or _gatling_deployed:
		return
	# A hidden view (scoped Sharps, a menu) draws no flash model: the original may, but
	# that is unverified. The world light and the timers still run.
	if is_instance_valid(view) and view.has_method("show_muzzle_flash"):
		view.call("show_muzzle_flash")
	if own_trail:
		_arm_gun_smoke(weapon_id, 0)
	_sync_muzzle_light()


func _arm_gun_smoke(weapon_id: String, hand: int) -> void:
	if not _detailed_gunsmoke or not GunSmoke.has_trail(weapon_id):
		return
	if _ensure_muzzle_effects():
		_gunsmoke.call("trail_fired", hand)


## Never a weapon's private viewport.
func _muzzle_effects_parent() -> Node:
	if gatling_world_parent != null and is_instance_valid(gatling_world_parent):
		return gatling_world_parent
	if view_parent != null and is_instance_valid(view_parent) and view_parent.get_parent() != null:
		return view_parent.get_parent()
	return self


func _ensure_muzzle_effects() -> bool:
	var parent := _muzzle_effects_parent()
	if (is_instance_valid(_gunsmoke) or is_instance_valid(_world_light)) and _effects_parent_node != parent:
		_free_muzzle_effects()
	if not is_instance_valid(_gunsmoke):
		_gunsmoke = GunSmoke.new()
		_gunsmoke.name = "GunSmoke"
		parent.add_child(_gunsmoke)
	if not is_instance_valid(_world_light):
		_world_light = MuzzleFlash.make_light(true)
		# Placed in world space, and its range must not scale with the parent.
		_world_light.top_level = true
		parent.add_child(_world_light)
		_effects_random.randomize() # Cosmetic only; never consumes gameplay RNG.
	_effects_parent_node = parent
	return true


func _advance_muzzle_effects(elapsed_ms: int) -> void:
	if is_instance_valid(_gunsmoke):
		_gunsmoke.call("advance", maxi(elapsed_ms, 0))
		# trail_due() runs every frame for each hand, drawn or not: the timers advance while
		# the gun is hidden; a puff comes only with the muzzle on screen.
		for hand: int in 2:
			if not bool(_gunsmoke.call("trail_due", hand)):
				continue
			if not _detailed_gunsmoke or _eye_under_water or not _hand_drawn(hand):
				continue
			var at: Variant = _hand_muzzle(hand)
			if at is Vector3:
				_gunsmoke.call("add_trail_puff", at)
	_sync_muzzle_light()


## Lights the world, which the flash's light in the gun's private viewport cannot. With the
## enhanced muzzle light it follows the brightest hand's level, which outlives the flash.
func _sync_muzzle_light() -> void:
	if not is_instance_valid(_world_light):
		return
	var best_hand := -1
	var best_level := 0.0
	for hand: int in 2:
		var level := _hand_light_level(hand)
		if level > best_level and _hand_muzzle(hand) is Vector3:
			best_hand = hand
			best_level = level
	if best_hand >= 0:
		_world_light.global_position = _hand_muzzle(best_hand) as Vector3
		MuzzleFlash.shape_light(_world_light, best_level, _effects_random)
		# No body shapes: in first person the player's own shadow falls behind them, and the third-person
		# body's nodes are not where their camera is. Other clients draw their flash and shadow.
		MuzzleFlash.aim_light(_world_light, _barrel_forward(), [])
		_world_light.visible = true
		return
	_world_light.visible = false


## The camera's aim: the muzzle tag lives in the private viewport's space, and the shot goes
## along the aim anyway.
func _barrel_forward() -> Vector3:
	if view_parent == null or not is_instance_valid(view_parent) or not view_parent.is_inside_tree():
		return Vector3.ZERO
	return -view_parent.global_basis.z.normalized()


func muzzle_light_lit() -> bool:
	return is_instance_valid(_world_light) and _world_light.visible


## 1 while the flash shows with enhanced light off; the envelope with it on.
func _hand_light_level(hand: int) -> float:
	if not is_instance_valid(view):
		return 0.0
	if view is DualPistolView:
		return float(view.call("muzzle_light_level", "left" if hand == 0 else "right"))
	return float(view.call("muzzle_light_level")) if hand == 0 and view.has_method("muzzle_light_level") else 0.0


func _hand_flash_showing(hand: int) -> bool:
	if not is_instance_valid(view):
		return false
	if view is DualPistolView:
		return bool(view.call("muzzle_flash_showing", "left" if hand == 0 else "right"))
	return hand == 0 and view.has_method("muzzle_flash_showing") and bool(view.call("muzzle_flash_showing"))


## The MAIN-world point this hand's drawn muzzle covers on screen, or null. `hand` 0 is the
## single gun or a pair's left. Read before the FIRE clip moves the gun.
func hand_muzzle_world_position(hand: int) -> Variant:
	return _hand_muzzle(hand)


func _hand_muzzle(hand: int) -> Variant:
	if not is_instance_valid(view):
		return null
	if view is DualPistolView:
		return view.call("muzzle_world_position", "left" if hand == 0 else "right")
	if hand == 0 and view.has_method("muzzle_world_position"):
		return view.call("muzzle_world_position")
	return null


func _hand_drawn(hand: int) -> bool:
	if not is_instance_valid(view) or _gatling_deployed:
		return false
	if view is DualPistolView:
		return bool(view.call("hand_drawn", "left" if hand == 0 else "right"))
	return hand == 0 and view.visible and visible


func _clear_muzzle_effects() -> void:
	if is_instance_valid(_gunsmoke):
		_gunsmoke.call("clear")
	if is_instance_valid(_world_light):
		_world_light.visible = false
	if is_instance_valid(view):
		if view is DualPistolView:
			for hand: String in ["left", "right"]:
				view.call("clear_muzzle_flash", hand)
		elif view.has_method("clear_muzzle_flash"):
			view.call("clear_muzzle_flash")


func _free_muzzle_effects() -> void:
	if is_instance_valid(_gunsmoke):
		_gunsmoke.queue_free()
	if is_instance_valid(_world_light):
		_world_light.queue_free()
	_gunsmoke = null
	_world_light = null
	_effects_parent_node = null
