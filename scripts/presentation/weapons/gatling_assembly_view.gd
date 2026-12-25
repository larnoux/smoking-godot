# SPDX-License-Identifier: GPL-2.0-or-later
# SG v1.1 source assembly: cg_main.c:1861-68; cg_players.c:2943-3230.
# Original notices: Id Software 1999-2005; Iron Claw Interactive 2000-2003;
# Smokin' Guns 2005-2012. GPL version2 or later, WITHOUT ANY WARRANTY.
extends Node3D
const Model = preload("res://scripts/presentation/weapons/registered_weapon_model.gd")
const Spin = preload("res://scripts/presentation/weapons/gatling_spin.gd")
const Stages = preload("res://scripts/presentation/weapons/gatling_turret_stages.gd")
const Muzzle = preload("res://scripts/presentation/weapons/gatling_muzzle.gd")
const StreamLoop = preload("res://scripts/presentation/audio/stream_loop.gd")
const PREFIX := "pkg:smokinguns/sg_pak0.pk3::models/weapons2/gatling/"
const GatlingMount = preload("res://scripts/domain/weapons/gatling_mount_rules.gd")
## CG_Turret draws the head 5 degrees above the gunner's view (cg_players.c:3040); in
## Original aim the shot follows the view. In Free aim and Dynamic aim (`barrel_aim`) the
## shot leaves the bottom barrel along the head, so the head is drawn along its aim.
const HEAD_TILT: float = 5.0 * PI / 180.0
var parts: Dictionary = {}
var available := false
var status := "Not loaded"
var _spin := 0.0
## The source's barrel spin for present_turret(); `_spin` is the carried-weapon preview.
var spin := Spin.new()
var _loop_player: AudioStreamPlayer3D
var muzzle: Node3D
## What present_turret() last showed.
var last_turret: Dictionary = {}
var _free_aim_vector: MeshInstance3D
var _free_aim_vector_visible := false
var _free_aim_pitch := 0.0
var _barrel_tip_local := Vector3.INF
func _ready() -> void:
	if not _load_original_parts():
		return
	_free_aim_vector = _make_barrel_vector()
	add_child(_free_aim_vector)
	_free_aim_vector.visible = _free_aim_vector_visible
	present(0, false, false, 0.0)


## False when a part is missing; `status` says which.
func _load_original_parts() -> bool:
	for name: String in ["g_tripod", "g_middle", "g_gatling", "g_barrel", "g_crank", "g_hand", "g_mag", "g_mag_v"]:
		var part := Model.new()
		add_child(part)
		if not part.load_export(PREFIX + name + ".md3"):
			status = "Gatling assembly missing: " + name
			return false
		parts[name] = part
	for link: Array in [["g_middle", "g_tripod", "tag_tripod"], ["g_gatling", "g_middle", "tag_gatling"], ["g_barrel", "g_gatling", "tag_barrel"], ["g_crank", "g_gatling", "tag_crank"], ["g_hand", "g_crank", "tag_hand"], ["g_mag", "g_gatling", "tag_mag"], ["g_mag_v", "g_gatling", "tag_mag"]]:
		var tag: Node3D = parts[link[1]].model.find_child(link[2], true, false)
		if tag == null:
			status = "Gatling assembly missing tag: " + str(link[2])
			return false
		tag.basis = tag.basis.orthonormalized()
		parts[link[0]].reparent(tag, false)
	var flash_tag: Node3D = parts.g_gatling.model.find_child("tag_flash", true, false)
	if flash_tag != null:
		muzzle = Muzzle.new()
		muzzle.name = "GatlingMuzzle"
		flash_tag.add_child(muzzle)
	available = int(parts.g_mag_v.frame_count) == 43
	if available:
		_barrel_tip_local = _calibrate_barrel_tip_local(parts.g_barrel.model)
	status = "Original eight-part Gatling assembly" if available else "Gatling magazine frame count differs from source"
	return true


func present(elapsed_ms: int, firing: bool, reloading: bool, reload_progress: float) -> void:
	if not available:
		return
	# A preview spin, not the source's (that is `spin`, for present_turret).
	if firing:
		_spin += float(elapsed_ms) * 0.01
	parts.g_barrel.rotation.x = _spin
	parts.g_crank.rotation.z = _spin
	parts.g_hand.sample_frame(fposmod(rad_to_deg(_spin), 360.0) / 6.0)
	parts.g_mag.visible = not reloading
	parts.g_mag_v.visible = reloading
	if reloading:
		var offset := clampf((clampf(reload_progress, 0.0, 1.0) * 2720.0 - 32.0) / 32.0, 0.0, 84.0)
		parts.g_mag_v.sample_frame(84.0 - offset if offset > 42.0 else offset)
	_sync_barrel_vector()


## Draws a standing gun from the session's `gatling_list()` row (CG_Turret,
## cg_players.c:2877-3290). `viewer_first_person` is the local viewer's not cg_thirdPerson;
## `own_first_person` means the viewer works this gun from their own eyes; `own_gun` that they
## work it in either view (cg's thisplayer, for the smoke).
func present_turret(gun: Dictionary, elapsed_ms: int, viewer_first_person: bool, own_first_person: bool, own_gun: bool = false) -> void:
	if not available:
		return
	var phase: String = str(gun.get("phase", "ready"))
	var phase_ms: int = int(gun.get("phase_ms", 0))
	var origin: Variant = gun.get("origin", global_position)
	if origin is Vector3 and (origin as Vector3).is_finite():
		global_position = (origin as Vector3) + Vector3.UP * Stages.fall_height(phase, phase_ms, float(gun.get("drop", 0.0)))
	scale = Vector3.ONE / 32.0
	var head_yaw: float = float(gun.get("yaw", 0.0))
	var base_yaw: float = float(gun.get("base_yaw", head_yaw))
	var pitch: float = float(gun.get("pitch", 0.0))
	var barrel_aim: bool = bool(gun.get("barrel_aim", false))
	var tilt: float = head_tilt(gun)
	rotation = Vector3(0.0, base_yaw + PI * 0.5, 0.0)
	var tripod_frame: int = Stages.tripod_frame(phase, phase_ms)
	var middle_shown: bool = Stages.middle_visible(phase, phase_ms, viewer_first_person)
	# The middle turns about the tripod's tag by the head's yaw less the tripod's.
	var middle_yaw: float = angle_difference(base_yaw, head_yaw)
	_free_aim_pitch = pitch
	var firing: bool = bool(gun.get("firing", false)) and phase == "ready"
	var turn: float = deg_to_rad(spin.advance(maxi(0, elapsed_ms), firing))
	var magazine_shown: bool = Stages.magazine_visible(phase, phase_ms)
	var reloading: bool = bool(gun.get("reloading", false))
	var mag_v_frame: float = -1.0
	# The gunner's own first person: g_mag_v in place of the plain magazine, and their
	# hand. Anyone else's view: the plain magazine, gone while the gunner reloads (their
	# body carries it then), and no hand.
	var plain_magazine: bool = magazine_shown and not reloading
	var hand_shown := false
	if own_first_person:
		var staged_frame: int = Stages.first_person_magazine_frame(phase, phase_ms)
		if staged_frame >= 0:
			mag_v_frame = float(staged_frame)
		elif reloading:
			mag_v_frame = _reload_frame(float(gun.get("reload_progress", 0.0)))
		plain_magazine = magazine_shown and mag_v_frame < 0.0
		hand_shown = magazine_shown
	var mag_v_shown: bool = own_first_person and magazine_shown and mag_v_frame >= 0.0
	# Barrel: ROLL by the spin; crank and hand: PITCH (q3 pitch p is -p about the model's
	# lateral axis here). The hand's frame stays 0 (the source computes it from an angle
	# it has just cleared) and it turns back by spin and pitch to keep its grip level.
	(parts.g_tripod as Node).call("sample_frame", float(tripod_frame))
	(parts.g_middle as Node3D).visible = middle_shown
	(parts.g_middle as Node3D).rotation = Vector3(0.0, middle_yaw, 0.0)
	(parts.g_gatling as Node3D).rotation = Vector3(0.0, 0.0, pitch + tilt)
	(parts.g_barrel as Node3D).rotation = Vector3(turn, 0.0, 0.0)
	(parts.g_crank as Node3D).rotation = Vector3(0.0, 0.0, -turn)
	(parts.g_mag as Node3D).visible = plain_magazine
	(parts.g_mag_v as Node3D).visible = mag_v_shown
	if own_first_person and mag_v_frame >= 0.0:
		(parts.g_mag_v as Node).call("sample_frame", mag_v_frame)
	(parts.g_hand as Node3D).visible = hand_shown
	if own_first_person:
		(parts.g_hand as Node).call("sample_frame", 0.0)
		(parts.g_hand as Node3D).rotation = Vector3(0.0, 0.0, turn - pitch)
	_sync_loop(spin.audible and middle_shown)
	if is_instance_valid(muzzle):
		# The flash stands on the barrel the shot leaves: the bottom one with `barrel_aim`,
		# else tag_flash. Asked every frame: that tag may turn with the barrels.
		var bottom: Vector3 = _bottom_flash_local() if barrel_aim else Vector3.INF
		muzzle.position = bottom if bottom.is_finite() else Vector3.ZERO
		muzzle.call("present", maxi(0, elapsed_ms), firing, own_gun or own_first_person)
	last_turret = {"phase": phase, "phase_ms": phase_ms, "tripod_frame": tripod_frame,
		"head_tilt_degrees": rad_to_deg(tilt), "flash_at_bottom": is_instance_valid(muzzle) and muzzle.position != Vector3.ZERO,
		"middle_visible": middle_shown, "magazine_visible": plain_magazine,
		"mag_v_visible": mag_v_shown, "mag_v_frame": mag_v_frame,
		"hand_visible": hand_shown, "spin_degrees": spin.angle, "spinning": spin.spinning,
		"loop_playing": is_instance_valid(_loop_player) and _loop_player.playing,
		"flash_visible": is_instance_valid(muzzle) and (muzzle.get("flash") as Node3D).visible,
		"flash_light": is_instance_valid(muzzle) and (muzzle.get("light") as Node3D).visible,
		"flash_roll": rad_to_deg((muzzle.get("flash") as Node3D).rotation.x) if is_instance_valid(muzzle) else 0.0,
		"smoke_puffs": (muzzle.get("puffs") as Array).size() if is_instance_valid(muzzle) else 0,
		"shot_sounds": int(muzzle.get("shots_played")) if is_instance_valid(muzzle) else 0}
	_sync_barrel_vector()


## HEAD_TILT unless the row's gunner fires from the bottom barrel (`barrel_aim`).
static func head_tilt(gun: Dictionary) -> float:
	return 0.0 if bool(gun.get("barrel_aim", false)) else HEAD_TILT


## In the muzzle's parent's frame, or INF. The original's comes from the numbers the shot
## uses (`GatlingMount.BOTTOM_MUZZLE_MD3`, md3 axes to the model's +x forward, +y up, +z right).
func _bottom_flash_local() -> Vector3:
	if not is_instance_valid(muzzle) or not (muzzle.get_parent() is Node3D):
		return Vector3.INF
	var at: Vector3
	var bottom: Vector3 = GatlingMount.BOTTOM_MUZZLE_MD3
	at = ((parts.g_gatling as Node).get("model") as Node3D).to_global(Vector3(bottom.x, bottom.z, -bottom.y))
	return (muzzle.get_parent() as Node3D).to_local(at)


## EV_FIRE_WEAPON. The local gunner's shot sound is their weapon audio's, so the presenter
## passes `play_sound` false for it. Returns whether a sound was started.
func present_shot(play_sound: bool) -> bool:
	if not is_instance_valid(muzzle):
		return false
	muzzle.call("fired")
	return bool(muzzle.call("play_shot_sound")) if play_sound else false


## gatling_1..4 (cg_weapons.c:753-759), for shots heard from the gun.
func set_shot_streams(streams: Array[AudioStream]) -> void:
	if is_instance_valid(muzzle):
		(muzzle.get("shot_sounds") as Array).assign(streams)


## sfx_gatling_loop (cg_weapons.c:1361,1372), while the barrels turn or coast.
func set_loop_stream(stream: AudioStream) -> void:
	if stream == null:
		return
	if not is_instance_valid(_loop_player):
		_loop_player = AudioStreamPlayer3D.new()
		_loop_player.name = "GatlingLoop"
		_loop_player.volume_db = -6.0
		_loop_player.max_distance = 80.0
		add_child(_loop_player)
	_loop_player.stream = StreamLoop.looping_copy(stream)


func _sync_loop(audible: bool) -> void:
	if not is_instance_valid(_loop_player) or _loop_player.stream == null:
		return
	if audible and not _loop_player.playing and _loop_player.is_inside_tree():
		_loop_player.play()
	elif not audible and _loop_player.playing:
		_loop_player.stop()


## WP_ANIM_RELOAD on g_mag_v: 43 frames, 32 ms initial lerp and frame lerp,
## flip-flop, so 2,720 ms out and back (BG_AnimLength).
static func _reload_frame(progress: float) -> float:
	var offset := clampf((clampf(progress, 0.0, 1.0) * 2720.0 - 32.0) / 32.0, 0.0, 84.0)
	return 84.0 - offset if offset > 42.0 else offset


## For the mounted first-person aim adapter only: the barrel's +X as a -Z forward basis
func get_free_aim_world_barrel_transform() -> Transform3D:
	if not available or not parts.has("g_barrel"):
		return Transform3D.IDENTITY
	var barrel := parts.g_barrel as Node3D
	var model: Variant = barrel.get("model") if barrel != null else null
	if barrel == null or not (model is Node3D):
		return Transform3D.IDENTITY
	var direction: Vector3 = barrel.global_transform.basis.x.normalized()
	var tip: Vector3 = (model as Node3D).to_global(_barrel_tip_local) if _barrel_tip_local.is_finite() else Vector3.INF
	return _aim_frame(direction, barrel.global_transform.basis.y.normalized(), tip)


## Identity when either is unusable.
static func _aim_frame(direction: Vector3, up: Vector3, tip: Vector3) -> Transform3D:
	if not tip.is_finite() or direction.length_squared() < 0.999:
		return Transform3D.IDENTITY
	if absf(direction.dot(up)) > 0.98:
		up = Vector3.UP
	return Transform3D(Basis.looking_at(direction, up), tip)


func set_free_aim_vector_visible(value: bool) -> void:
	_free_aim_vector_visible = value
	if is_instance_valid(_free_aim_vector):
		_free_aim_vector.visible = value


## The host owns yaw and supplies camera pitch only while its V1 mounted-aim mode is
## active.
func set_free_aim_pitch(pitch_radians: float) -> void:
	_free_aim_pitch = clampf(pitch_radians if is_finite(pitch_radians) else 0.0, -1.45, 1.45)
	if available and parts.has("g_gatling"):
		(parts.g_gatling as Node3D).rotation.z = _free_aim_pitch
	_sync_barrel_vector()


## Called by the V1 query just before tracing, so a shot in the same tick as fast mouse
## motion uses the displayed barrel pose.
func sync_free_aim_pose(aim: Vector2, offset: Vector2) -> void:
	rotation.y = aim.x + offset.x + PI * 0.5
	set_free_aim_pitch(aim.y + offset.y)


func _calibrate_barrel_tip_local(model: Node3D) -> Vector3:
	var best := -INF
	var sum := Vector3.ZERO
	var count := 0
	for node: Node in model.find_children("*", "MeshInstance3D", true, false):
		var mesh_node := node as MeshInstance3D
		if mesh_node.mesh == null:
			continue
		for surface: int in mesh_node.mesh.get_surface_count():
			var arrays := mesh_node.mesh.surface_get_arrays(surface)
			if arrays.size() <= Mesh.ARRAY_VERTEX or not (arrays[Mesh.ARRAY_VERTEX] is PackedVector3Array):
				continue
			for vertex: Vector3 in arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array:
				var point := model.to_local(mesh_node.to_global(vertex))
				var depth := point.x
				if depth > best + 0.001:
					best = depth
					sum = point
					count = 1
				elif absf(depth - best) <= 0.001:
					sum += point
					count += 1
	return sum / float(count) if count > 0 else Vector3.INF


func _make_barrel_vector() -> MeshInstance3D:
	var marker := MeshInstance3D.new()
	marker.name = "FreeAimBarrelVector"
	var mesh := CylinderMesh.new()
	mesh.top_radius = 0.02
	mesh.bottom_radius = 0.02
	mesh.height = 0.35
	marker.mesh = mesh
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = Color(0.15, 0.95, 0.35)
	marker.material_override = material
	return marker


func _sync_barrel_vector() -> void:
	if not is_instance_valid(_free_aim_vector):
		return
	var barrel_transform := get_free_aim_world_barrel_transform()
	if barrel_transform == Transform3D.IDENTITY:
		_free_aim_vector.visible = false
		return
	_free_aim_vector.visible = _free_aim_vector_visible
	_free_aim_vector.global_position = barrel_transform.origin - barrel_transform.basis.z * 0.175
	_free_aim_vector.global_basis = Basis(Quaternion(Vector3.UP, -barrel_transform.basis.z))
