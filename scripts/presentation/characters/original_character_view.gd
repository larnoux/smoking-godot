# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed SG character pose/attachment adaptation.
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive
# Copyright (C) 2005-2012 Smokin' Guns
# GNU GPL version2 or (at your option) later; WITHOUT ANY WARRANTY, including
# implied MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
extends Node3D
## Observer-only original character. Parent owns position/yaw/collision/health.

const Part = preload("res://scripts/presentation/characters/character_glb_part.gd")
const Profile = preload("res://scripts/presentation/characters/character_animation_profile.gd")
const LeanRules = preload("res://scripts/domain/movement/lean_rules.gd")
const Held = preload("res://scripts/presentation/characters/held_weapon.gd")
const MuzzleFlash = preload("res://scripts/presentation/weapons/muzzle_flash.gd")
const SOURCE_PREFIX := "pkg:smokinguns/sg_pak0.pk3::models/wq3_players/"
const WORLD_WEAPON := "pkg:smokinguns/sg_pak0.pk3::models/weapons2/remington58/e_remington58.md3"
const CHARACTERS: Array[String] = ["wq_male1", "wq_female1", "wq_male2", "wq_male3"]
const LEGACY_SCALE := 1.0 / 32.0
## cg_main.c:1638, on `tag_back` at 0.75 with no turn of its own (cg_players.c:4263-4285).
const MONEYBAG_SOURCE := "pkg:smokinguns/sg_pak0.pk3::models/items/e_moneybag.md3"
const MONEYBAG_TAG := "tag_back"
const MONEYBAG_SCALE := 0.75

var status := "Not configured"
var ready_original := false
var character_id := ""
var skin_id := ""
var lower: Node3D
var upper: Node3D
var head: Node3D
var world_weapon: Node3D
var money_bag: Node3D
## Configured when the gun is put in the hand, never at the shot; parked off the tree when unused.
var muzzle_flash: MuzzleFlash
var _weapon_id := Held.DEFAULT_WEAPON
var _weapon_source := WORLD_WEAPON
var profile := Profile.new()
var _source_root: Node3D
var _torso_lean: Node3D
var _torso_aim: Node3D
var _head_aim: Node3D
var _aim_pitch := 0.0
var _lean_tilt := 0.0
var _drawn_lower := Vector3(-1.0, -1.0, -1.0)
var _drawn_upper := Vector3(-1.0, -1.0, -1.0)
## Clip name -> true for each one-frame hold, built on the first `pose_settled` after a load.
var _one_frame_lower: Dictionary = {}
var _one_frame_upper: Dictionary = {}
var _one_frame_indexed := false

func configure(requested_character: String = "wq_male1", requested_skin: String = "blue") -> bool:
	clear_view()
	if not is_inside_tree():
		status = "Add character view to the scene before configuring"
		return false
	if requested_character not in CHARACTERS:
		status = "Unsupported original character: " + requested_character
		return false
	_source_root = Node3D.new()
	_source_root.name = "SourceCharacter"
	_source_root.scale = Vector3.ONE * LEGACY_SCALE
	_source_root.rotation.y = PI * 0.5
	# Source player origin is above its collision bottom. The port's actor is feet-based.
	_source_root.position.y = 24.0 * LEGACY_SCALE
	add_child(_source_root)
	var parts: Dictionary = {}
	for part_name: String in ["lower", "upper", "head"]:
		var part := Part.new()
		part.name = part_name.capitalize()
		_source_root.add_child(part)
		if not part.load_part(SOURCE_PREFIX + requested_character + "/" + part_name + ".md3", requested_skin):
			return _fail(str(part.status))
		parts[part_name] = part
	lower = parts.lower
	upper = parts.upper
	head = parts.head
	var torso_tag: Node3D = lower.get_tag_node("tag_torso")
	var head_tag: Node3D = upper.get_tag_node("tag_head")
	var weapon_tag: Node3D = upper.get_tag_node("tag_weapon")
	if torso_tag == null or head_tag == null or weapon_tag == null:
		return _fail("Original character is missing a required assembly/weapon tag")
	# The lean bends at the waist tag the upper body hangs from, so the halves never come apart.
	_torso_lean = Node3D.new()
	_torso_lean.name = "TorsoLean"
	torso_tag.add_child(_torso_lean)
	_torso_aim = Node3D.new()
	_torso_aim.name = "TorsoAim"
	_torso_lean.add_child(_torso_aim)
	upper.reparent(_torso_aim, false)
	_head_aim = Node3D.new()
	_head_aim.name = "HeadAim"
	head_tag.add_child(_head_aim)
	head.reparent(_head_aim, false)
	world_weapon = Part.new()
	world_weapon.name = "OriginalWorldWeapon"
	weapon_tag.add_child(world_weapon)
	_weapon_id = Held.DEFAULT_WEAPON
	_weapon_source = WORLD_WEAPON
	if not world_weapon.load_part(_weapon_source, ""):
		return _fail(str(world_weapon.status))
	_attach_muzzle_flash()
	if not profile.configure(lower.entry.get("clips", []), upper.entry.get("clips", [])):
		return _fail(str(profile.status))
	character_id = requested_character
	skin_id = requested_skin
	ready_original = true
	status = "Original " + character_id + " / " + skin_id + " + world weapon"
	reset_view()
	return true

func apply_pose(pose: Dictionary) -> bool:
	if not ready_original: return false
	if not _pose_readable(pose): return false
	if profile.dead:
		# A corpse lies as its clip left it; its transform may carry the fall-off slide.
		return true
	_take_pose(pose)
	_sample_pose()
	return true

## `apply_pose` then `advance_visual`, with one sampling instead of two.
func present(pose: Dictionary, elapsed_ms: int) -> bool:
	if not ready_original: return false
	# A refused pose still runs the clock, as a refused `apply_pose` then `advance_visual` would.
	var readable: bool = _pose_readable(pose)
	if readable and not profile.dead:
		_take_pose(pose)
	profile.advance_visual(elapsed_ms)
	advance_muzzle_flash(elapsed_ms)
	_sample_pose()
	return readable

func _pose_readable(pose: Dictionary) -> bool:
	var velocity_value: Variant = pose.get("velocity_local", Vector3.ZERO)
	var pitch_value: Variant = pose.get("aim_pitch", 0.0)
	if not velocity_value is Vector3 or not velocity_value.is_finite(): return false
	if not (pitch_value is float or pitch_value is int) or not is_finite(float(pitch_value)): return false
	for field: String in ["crouched", "walking"]:
		if pose.has(field) and not pose[field] is bool: return false
	var lean_value: Variant = pose.get("lean_tilt", 0.0)
	if not (lean_value is float or lean_value is int) or not is_finite(float(lean_value)):
		return false
	return true

func _take_pose(pose: Dictionary) -> void:
	# Before the pose: a body that changed guns is drawn with the new one in the same frame.
	if pose.has("weapon_id"):
		set_held_weapon(str(pose["weapon_id"]), bool(pose.get("gatling_deployed", false)))
	# Bank Robbery's `PW_GOLD`. A pose that says nothing leaves the back as it is.
	if pose.has("carries_bag"):
		set_carries_bag(bool(pose["carries_bag"]))
	_apply_lean(float(pose.get("lean_tilt", 0.0)), float(pose.get("lean_pivot", 0.0)))
	var velocity_local: Vector3 = pose.get("velocity_local", Vector3.ZERO)
	var moving := Vector2(velocity_local.x, velocity_local.z).length() > 0.05
	_aim_pitch = clampf(float(pose.get("aim_pitch", 0.0)), -1.45, 1.45)
	profile.set_motion(moving, bool(pose.get("crouched", false)), bool(pose.get("walking", false)), velocity_local.z > 0.05)

## Samples as `profile.get_*_sample()` returns them, until the next `apply_pose` or `advance_visual`.
func show_frames(lower_sample: Vector3, upper_sample: Vector3) -> void:
	if not ready_original: return
	lower.sample_blend_frames(int(lower_sample.x), int(lower_sample.y), lower_sample.z)
	upper.sample_blend_frames(int(upper_sample.x), int(upper_sample.y), upper_sample.z)
	_drawn_lower = lower_sample
	_drawn_upper = upper_sample
	_bend_torso()
	_apply_aim()

func advance_visual(elapsed_ms: int) -> void:
	if not ready_original: return
	profile.advance_visual(elapsed_ms)
	advance_muzzle_flash(elapsed_ms)
	_sample_pose()

## True when a pose call would change nothing: a corpse on its one-frame `BOTH_DEAD_*` hold.
func pose_settled() -> bool:
	if not ready_original or not profile.dead or profile.dead_phase != Profile.PHASE_HELD:
		return false
	if not is_zero_approx(_lean_tilt) or muzzle_effect_active():
		return false
	if not _one_frame_indexed:
		_index_one_frame_clips()
	if not _one_frame_lower.has(profile.lower_clip) or not _one_frame_upper.has(profile.upper_clip):
		return false
	return profile.get_lower_sample() == _drawn_lower and profile.get_upper_sample() == _drawn_upper


## True while the shot clip, a flash or its light needs a pose call on time.
func pose_timed() -> bool:
	return ready_original and not profile.dead and (profile.upper_clip == Profile.TORSO_PISTOL_ATTACK or muzzle_effect_active())


func _index_one_frame_clips() -> void:
	_one_frame_indexed = true
	_one_frame_lower = _one_frame_names(lower)
	_one_frame_upper = _one_frame_names(upper)


static func _one_frame_names(part: Node3D) -> Dictionary:
	var names: Dictionary = {}
	for clip: Variant in part.entry.get("clips", []):
		if clip is Dictionary and int((clip as Dictionary).get("num_frames", 0)) == 1:
			names[str((clip as Dictionary).get("name", ""))] = true
	return names

## `tilt` in radians, positive leaning right; the hit model bends PART_UPPER and PART_HEAD about
## the same waist tag.
func _apply_lean(tilt: float, _pivot: float) -> void:
	_lean_tilt = tilt if is_finite(tilt) else 0.0
	_bend_torso()


## The waist tag moves with the legs clip, so this runs after every sample.
func _bend_torso() -> void:
	if _torso_lean == null:
		return
	if is_zero_approx(_lean_tilt):
		_torso_lean.transform = Transform3D.IDENTITY
		return
	var view_turn: Basis = LeanRules.upper_transform(_lean_tilt, 0.0).basis
	var tag: Node3D = _torso_lean.get_parent_node_3d()
	var to_view: Basis = (global_transform.basis.inverse() * tag.global_transform.basis).orthonormalized()
	_torso_lean.transform = Transform3D(to_view.inverse() * view_turn * to_view, Vector3.ZERO)


func lean_tilt() -> float:
	return _lean_tilt

func show_shot() -> void:
	if not ready_original: return
	profile.show_shot()
	_sample_pose()

## MUZZLE_FLASH_TIME, 20 ms (cg_weapons.c:2009-2060); `show_shot` is the separate firing pose.
func show_muzzle_flash() -> void:
	if not ready_original or profile.dead:
		return
	if not is_instance_valid(muzzle_flash) or not muzzle_flash.is_inside_tree() or not world_weapon.visible:
		return
	muzzle_flash.fire()


func muzzle_flash_showing() -> bool:
	return is_instance_valid(muzzle_flash) and muzzle_flash.is_showing()


## On `tag_flash`, whose barrel is +X; null when no gun with a flash is drawn.
func muzzle_world_transform() -> Variant:
	if not ready_original or profile.dead or not is_instance_valid(muzzle_flash) or not muzzle_flash.is_inside_tree():
		return null
	if not world_weapon.is_visible_in_tree():
		return null
	return muzzle_flash.global_transform


## The tag is under `_source_root`'s 1/32, the flash's own scale, and orthonormal: no basis rebuilt.
func _attach_muzzle_flash() -> void:
	var tag: Node3D = null
	if is_instance_valid(world_weapon) and not _weapon_source.is_empty():
		tag = world_weapon.get_tag_node("tag_flash")
	if tag == null or not MuzzleFlash.has_flash(_weapon_id):
		_park_muzzle_flash()
		return
	if not is_instance_valid(muzzle_flash):
		muzzle_flash = MuzzleFlash.new()
		muzzle_flash.name = "MuzzleFlash"
		muzzle_flash.shooter = self
	var holder: Node = muzzle_flash.get_parent()
	if holder != tag:
		if holder != null:
			holder.remove_child(muzzle_flash)
		tag.add_child(muzzle_flash)
	if muzzle_flash.weapon_id != _weapon_id or muzzle_flash.flash == null:
		muzzle_flash.configure(_weapon_id)


func _park_muzzle_flash() -> void:
	if not is_instance_valid(muzzle_flash):
		muzzle_flash = null
		return
	muzzle_flash.configure("")
	var holder: Node = muzzle_flash.get_parent()
	if holder != null:
		holder.remove_child(muzzle_flash)


## A parked flash is no descendant of the body, so freeing the body would not free it.
func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and is_instance_valid(muzzle_flash) and muzzle_flash.get_parent() == null:
		muzzle_flash.free()


func muzzle_effect_active() -> bool:
	return is_instance_valid(muzzle_flash) and muzzle_flash.is_active()


## World-space `[a, b, radius]` for the muzzle light's body shadow, read from the tags every call.
func body_shapes(arms: bool = true) -> Array:
	var feet := global_position
	if not ready_original or _head_aim == null:
		return [MuzzleFlash.torso_shape(feet, feet + Vector3.UP * 1.5)]
	var head_tag := head_tag_transform()
	var shoulders := head_tag.origin - Vector3.UP * MuzzleFlash.ENHANCED_SHOULDER_DROP
	var centre := head_tag.origin + Vector3.UP * MuzzleFlash.ENHANCED_HEAD_LIFT
	var shapes: Array = [MuzzleFlash.torso_shape(feet, shoulders), MuzzleFlash.shape(centre, centre, MuzzleFlash.ENHANCED_HEAD_RADIUS)]
	if not arms or not is_instance_valid(world_weapon) or not world_weapon.is_inside_tree():
		return shapes
	var hand_node := world_weapon.get_parent_node_3d()
	if hand_node == null or not hand_node.is_inside_tree():
		return shapes
	var facing := head_tag.basis.x
	facing.y = 0.0
	facing = facing.normalized()
	var right := facing.cross(Vector3.UP)
	var hand := hand_node.global_position
	shapes.append(MuzzleFlash.shape(shoulders + right * 0.2, hand, MuzzleFlash.ENHANCED_ARM_RADIUS))
	if is_instance_valid(muzzle_flash) and muzzle_flash.is_inside_tree():
		var along := muzzle_flash.global_position - hand
		if along.length() > MuzzleFlash.ENHANCED_GUN_STOP * 2.0:
			shapes.append(MuzzleFlash.shape(hand, muzzle_flash.global_position - along.normalized() * MuzzleFlash.ENHANCED_GUN_STOP, MuzzleFlash.ENHANCED_GUN_RADIUS))
	return shapes


func advance_muzzle_flash(elapsed_ms: int) -> void:
	if is_instance_valid(muzzle_flash) and muzzle_flash.is_active():
		muzzle_flash.advance(elapsed_ms)

## Death clip `death_anim`, then its BOTH_DEAD_* hold, unarmed (WP_NONE, g_combat.c:858) until `reset_view`. `_direction`
## is ignored because Smokin' Guns folds it into the clip id.
func show_death(death_anim: int = 0, elapsed_ms: int = 0, _direction: int = 0) -> void:
	if not ready_original or profile.dead: return
	# Death clips are authored upright: a body dying bent over would lie through the floor.
	transform = Transform3D.IDENTITY
	_lean_tilt = 0.0
	_aim_pitch = 0.0
	if is_instance_valid(world_weapon):
		world_weapon.visible = false
	# Its light is not part of the hidden gun's mesh and would light the corpse.
	if is_instance_valid(muzzle_flash) and muzzle_flash.is_active():
		muzzle_flash.stop()
	# A corpse carries no bag (g_combat.c:859, 892; g_client.c:758).
	_drop_money_bag()
	profile.show_death(death_anim, elapsed_ms)
	_sample_pose()

## A fall-off body has landed: BOTH_DEATH_LAND, then BOTH_DEAD_LAND.
func show_landing(elapsed_ms: int = 0) -> bool:
	if not ready_original: return false
	var landed: bool = profile.show_landing(elapsed_ms)
	_sample_pose()
	return landed

func reset_view() -> void:
	transform = Transform3D.IDENTITY
	_lean_tilt = 0.0
	if not ready_original: return
	_aim_pitch = 0.0
	# A respawn has no powerups (g_client.c:2168); the next pose restores a carrier's bag.
	_drop_money_bag()
	if is_instance_valid(world_weapon):
		world_weapon.visible = true
	profile.reset_view()
	_sample_pose()

## The original's first-person death view rides here (cg_players.c 2060-2063); X is `axis[0]`.
func head_tag_transform() -> Transform3D:
	if not ready_original or _head_aim == null:
		return Transform3D.IDENTITY
	return _head_aim.get_parent_node_3d().global_transform

func get_visual_snapshot() -> Dictionary:
	return {"ready_original": ready_original, "status": status, "character_id": character_id,
		"skin_id": skin_id, "lower_clip": profile.lower_clip, "upper_clip": profile.upper_clip,
		"samples": {"lower": profile.get_lower_sample(), "upper": profile.get_upper_sample()},
		"dead": profile.dead, "aim_pitch": _aim_pitch, "world_weapon_source": _weapon_source,
		"weapon_id": _weapon_id}


## `weapon_id` is a canonical `wp_*` id or "" for empty hands; the MD3 reloads only on a change.
func set_held_weapon(weapon_id: String, gatling_deployed: bool = false) -> bool:
	if not ready_original or not is_instance_valid(world_weapon):
		return false
	var source := Held.source_of(weapon_id, gatling_deployed)
	if weapon_id == _weapon_id and source == _weapon_source:
		return true
	_weapon_id = weapon_id
	_weapon_source = source
	# Before the part is cleared: the flash hangs on the model's tag and would go with it.
	_park_muzzle_flash()
	world_weapon.clear_part()
	if source.is_empty():
		return true
	if not world_weapon.load_part(source, ""):
		push_warning("Original character: %s" % str(world_weapon.status))
		_weapon_source = ""
		return false
	_attach_muzzle_flash()
	world_weapon.visible = not profile.dead
	return true


func held_weapon_id() -> String:
	return _weapon_id


## Idempotent; refused for a corpse. Visibility is the parent's (RF_THIRD_PERSON, cg_players.c:3556-3563).
func set_carries_bag(carries: bool) -> bool:
	if not ready_original:
		return false
	if not carries:
		_drop_money_bag()
		return true
	if profile.dead:
		return false
	if is_instance_valid(money_bag):
		return true
	var back: Node3D = upper.get_tag_node(MONEYBAG_TAG)
	if back == null:
		push_warning("Original character: the upper body has no %s for the moneybag" % MONEYBAG_TAG)
		return false
	var bag := Part.new()
	bag.name = "OriginalMoneyBag"
	bag.scale = Vector3.ONE * MONEYBAG_SCALE
	back.add_child(bag)
	if not bag.load_part(MONEYBAG_SOURCE, ""):
		push_warning("Original character: %s" % str(bag.status))
		back.remove_child(bag)
		bag.queue_free()
		return false
	money_bag = bag
	return true


func carries_bag() -> bool:
	return is_instance_valid(money_bag)


func _drop_money_bag() -> void:
	if not is_instance_valid(money_bag):
		money_bag = null
		return
	var parent: Node = money_bag.get_parent()
	if parent != null:
		parent.remove_child(money_bag)
	money_bag.queue_free()
	money_bag = null

func clear_view() -> void:
	# Out of the tree it would otherwise be left orphaned; in it, it goes with the body.
	if is_instance_valid(muzzle_flash):
		var holder: Node = muzzle_flash.get_parent()
		if holder != null:
			holder.remove_child(muzzle_flash)
		muzzle_flash.queue_free()
	muzzle_flash = null
	ready_original = false
	character_id = ""
	skin_id = ""
	lower = null
	upper = null
	head = null
	world_weapon = null
	money_bag = null
	_weapon_id = Held.DEFAULT_WEAPON
	_weapon_source = WORLD_WEAPON
	_torso_lean = null
	_torso_aim = null
	_head_aim = null
	_lean_tilt = 0.0
	_drawn_lower = Vector3(-1.0, -1.0, -1.0)
	_drawn_upper = Vector3(-1.0, -1.0, -1.0)
	_one_frame_lower = {}
	_one_frame_upper = {}
	_one_frame_indexed = false
	if is_instance_valid(_source_root):
		remove_child(_source_root)
		_source_root.queue_free()
	_source_root = null
	profile.reset_view()
	status = "Not configured"

func _sample_pose() -> void:
	var lower_sample: Vector3 = profile.get_lower_sample()
	var upper_sample: Vector3 = profile.get_upper_sample()
	lower.sample_blend_frames(int(lower_sample.x), int(lower_sample.y), lower_sample.z)
	upper.sample_blend_frames(int(upper_sample.x), int(upper_sample.y), upper_sample.z)
	_drawn_lower = lower_sample
	_drawn_upper = upper_sample
	_bend_torso()
	_apply_aim()

func _apply_aim() -> void:
	# Source pitch turns about local Z (the outer +90Y makes it X); the torso takes 75%, as SG.
	_torso_aim.rotation.z = 0.0 if profile.dead else _aim_pitch * 0.75
	_head_aim.rotation.z = 0.0 if profile.dead else _aim_pitch * 0.25

func _fail(message: String) -> bool:
	clear_view()
	status = message
	return false
