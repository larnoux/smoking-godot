# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived: Smokin' Guns 1.1, commit 633725a6276cf2ab1be878d37fde0c953e79668a:
# cgame/cg_ents.c:471-665 (CG_Missile).
# Copyright (C) 1999-2005 Id Software, Inc.; (C) 2000-2003 Iron Claw Interactive;
# (C) 2005-2010 Smokin' Guns. GPL version 2 or later; WITHOUT ANY WARRANTY.
extends "res://scripts/adapters/weapons/projectile_world.gd".View
## Draw and voice authoritative projectiles without affecting damage or simulation.
## Only this view owns visual and rest_pose in each active entry. Dedicated servers
## omit the view entirely.

const World = preload("res://scripts/adapters/weapons/projectile_world.gd")
const Model = preload("res://scripts/presentation/weapons/registered_weapon_model.gd")
const Audio = preload("res://scripts/presentation/weapons/playtest_weapon_audio.gd")
const MolotovFire = preload("res://scripts/presentation/weapons/molotov_fire_view.gd")
const FireAudio = preload("res://scripts/presentation/weapons/molotov_fire_audio.gd")
const LyingModelPose = preload("res://scripts/presentation/weapons/lying_model_pose.gd")
## CG_Missile spins a missile about its travel by cg.time/6 degrees (cg_ents.c:575-580, SMOKINGUNS).
const MISSILE_SPIN_MS_PER_DEGREE := 6.0
## A lit stick's burn: BG_AnimLength and numFrames of WP_ANIM_SPECIAL (arsenal.json wp_dynamite SPECIAL).
const DYNAMITE_SPECIAL_MS := 4884
const DYNAMITE_SPECIAL_FRAMES := 31

var _pool_visuals: Dictionary = {}
var _audio := Audio.new()
var _fire_audio := FireAudio.new()
## Pool visuals whose pool has gone but whose marks still show (60 s).
var _lingering_pool_visuals: Array[Node3D] = []
var _pool_sequence := 0


## Before anything is thrown: a missile already in `active` gets no model.
func attach(world: World) -> void:
	world.add_child(self)
	world.view = self


func set_audio_paused(paused: bool) -> void:
	# Keeps the stream and loop positions, so a menu pause resumes without restarting fuse sounds.
	for voice: Node in _audio.find_children("*", "AudioStreamPlayer", true, false):
		(voice as AudioStreamPlayer).stream_paused = paused
	_audio.set_loops_paused(paused)
	for voice: Node in _fire_audio.find_children("*", "AudioStreamPlayer3D", true, false):
		(voice as AudioStreamPlayer3D).stream_paused = paused

func stop_audio() -> void:
	_audio.reset_audio()
	_fire_audio.reset_audio()

func _ready() -> void:
	add_child(_audio)
	_fire_audio.name = "MolotovFireAudio"
	add_child(_fire_audio)


## `item` is the entry `spawn_launched` has just made.
func missile_spawned(item: Dictionary, source_id: String) -> void:
	var data: Dictionary = item.data
	var visual := Model.new()
	add_child(visual)
	visual.scale = Vector3.ONE / 32.0
	visual.position = item.origin
	visual.load_export(source_id)
	if str(data.weapon_id) == "wp_molotov" and visual.model != null:
		var fire_tag := visual.model.find_child("tag_fire", true, false) as Node3D
		if fire_tag != null:
			var wick := MolotovFire.new()
			wick.name = "MolotovWick"
			fire_tag.add_child(wick)
			wick.scale = Vector3.ONE * 32.0
			wick.configure("wick")
			wick.set_lit(bool(data.get("lit", false)))
	if str(data.weapon_id) == "wp_dynamite" and bool(data.get("lit", false)) and visual.model != null:
		# CG_Missile (cg_ents.c:618-640): a lit stick draws wqfx/sparks on tag_sparks.
		var sparks_tag := visual.model.find_child("tag_sparks", true, false) as Node3D
		if sparks_tag != null:
			var sparks := MolotovFire.new()
			sparks.name = "DynamiteSparks"
			sparks_tag.add_child(sparks)
			sparks.scale = Vector3.ONE * 32.0
			sparks.configure("sparks")
			sparks.set_lit(true)
	item["visual"] = visual
	if str(data.weapon_id) == "wp_dynamite" and bool(data.get("lit", false)) and int(data.get("fuseTimeMs", -1)) >= 0:
		sample_burning_dynamite(visual, 0, int(data.fuseTimeMs))
	if not str(data.get("loop_sound_event", "")).is_empty():
		# The lit stick's dyn_burn loop sounds at the stick (cg_ents.c:528-538).
		_audio.start_source_loop(str(data.loop_sound_event), str(data.loop_channel), visual)
	# Along the throw from the first frame drawn, not one frame in the model's built pose.
	pose_missile(item)


func drop_spawned(item: Dictionary) -> void:
	var visual := MolotovFire.new()
	add_child(visual)
	visual.configure("drop")
	visual.set_lit(bool(item.data.lit))
	visual.position = (item.flight as RefCounted).position
	item["visual"] = visual


func missile_advanced(item: Dictionary, elapsed_ms: int) -> void:
	if not item.has("visual"):
		return
	var flight: RefCounted = item.flight
	item.visual.position = flight.position
	pose_missile(item)
	if item.visual.has_method("advance_visual"):
		item.visual.advance_visual(elapsed_ms)
	for flame_name: String in ["MolotovWick", "DynamiteSparks"]:
		var flame: Node = item.visual.find_child(flame_name, true, false)
		if flame != null:
			flame.advance_visual(elapsed_ms)
	if int(item.data.get("burnEndMs", -1)) >= 0:
		sample_burning_dynamite(item.visual, flight.age_ms, int(item.data.burnEndMs))


func missile_gone(item: Dictionary) -> void:
	_audio.stop_source_loop(str(item.data.get("loop_channel", "")))
	if item.has("visual"):
		item.visual.queue_free()


func pool_added(id: int, origin: Vector3, lit: bool, normal: Vector3 = Vector3.UP) -> void:
	_pool_visuals[id] = _make_pool_visual(origin, lit, normal)


func pool_ignited(id: int) -> void:
	if _pool_visuals.has(id):
		_color_pool(_pool_visuals[id], true)


func pool_expired(id: int) -> void:
	if not _pool_visuals.has(id):
		return
	# The client's fire and marks keep their own clocks (up to 20 s of
	# fire, 60 s of marks) after the server's pool is freed.
	_lingering_pool_visuals.append(_pool_visuals[id])
	_pool_visuals.erase(id)


func pool_burned(at: Vector3) -> void:
	# WhiskeyBurn's G_Sound: electro.wav on the burned player, every burn (g_missile.c:367).
	_fire_audio.present_burn(at)


func pools_advanced(elapsed_ms: int) -> void:
	for visual: Node3D in _pool_visuals.values():
		visual.advance_visual(elapsed_ms)
	advance_drawn_pools(elapsed_ms)


func world_reset(items: Array[Dictionary]) -> void:
	for item: Dictionary in items:
		if item.has("visual"):
			item.visual.queue_free()
	_audio.reset_audio()
	_fire_audio.reset_audio()
	for visual: Node3D in _pool_visuals.values():
		visual.queue_free()
	_pool_visuals.clear()
	for visual: Node3D in _lingering_pool_visuals:
		visual.queue_free()
	_lingering_pool_visuals.clear()
	_pool_sequence = 0


## CG_Missile (cg_ents.c:594-611) for a lit stick: e_dynamite plays the burn
## over the last BG_AnimLength(SPECIAL) of the fuse; past its final frame the
## stick and its sparks are not drawn. Earlier than the clip the renderer's
## out-of-range frame falls back to frame 0.
static func sample_burning_dynamite(visual: Node3D, age_ms: int, burn_end_ms: int) -> float:
	var frame_ms: int = DYNAMITE_SPECIAL_MS / DYNAMITE_SPECIAL_FRAMES
	var position := float(age_ms - burn_end_ms + DYNAMITE_SPECIAL_MS) / float(frame_ms)
	var frame := ceili(position)
	visual.visible = frame <= DYNAMITE_SPECIAL_FRAMES
	var sampled := position if frame >= 1 else 0.0
	if visual.has_method("sample_frame") and visual.get("model") != null:
		visual.sample_frame(sampled)
	return sampled


## Ages the pools on their own clock, frees the burnt-out and faded ones, and puts the fire loop
## at the newest burning one. A network client, which never advances this world, runs it for
## every pool it draws.
func advance_drawn_pools(elapsed_ms: int) -> void:
	for index: int in range(_lingering_pool_visuals.size() - 1, -1, -1):
		var lingering: Node3D = _lingering_pool_visuals[index]
		lingering.advance_visual(elapsed_ms)
		if lingering.is_finished():
			lingering.queue_free()
			_lingering_pool_visuals.remove_at(index)
	_update_fire_loop()


## One fire loop at the newest burning client fire: the loop follows the fire sprites, which can
## outlast the server's pool.
func _update_fire_loop() -> void:
	var burning: Array[Node3D] = []
	for visual: Node3D in _lingering_pool_visuals:
		if visual.is_fire_active():
			burning.append(visual)
	for visual: Node3D in _pool_visuals.values():
		if visual.is_fire_active():
			burning.append(visual)
	burning.sort_custom(func(a: Node3D, b: Node3D) -> bool: return int(a.get_meta("fire_order", 0)) < int(b.get_meta("fire_order", 0)))
	var fires: Array = []
	for visual: Node3D in burning:
		fires.append(visual.global_position if visual.is_inside_tree() else visual.position)
	_fire_audio.set_fires(fires)


## Points the drawn knife the way CG_Missile does, keeping the 1/32 model scale.
func _face_knife(item: Dictionary) -> void:
	var visual: Node3D = item.visual
	var angles: Variant = item.get("angles")
	var rotation_basis: Basis = angles as Basis if angles is Basis else World.missile_basis(
		(item.flight as RefCounted).velocity, float((item.flight as RefCounted).age_ms) / MISSILE_SPIN_MS_PER_DEGREE)
	visual.basis = rotation_basis.scaled(Vector3.ONE / 32.0)


## A client that draws a missile it does not fly poses it here too, so the rule lives in one place.
func pose_missile(item: Dictionary) -> void:
	match str(item.data.get("weapon_id", "")):
		"wp_knife":
			_face_knife(item)
		"wp_dynamite":
			_pose_dynamite(item)
		"wp_molotov":
			_face_missile(item)


## CG_Missile's rule for a missile with nothing of its own to add: drawn along
## its own trajectory, rolling about it, at the 1/32 model scale.
func _face_missile(item: Dictionary) -> void:
	var flight: RefCounted = item.flight
	(item.visual as Node3D).transform = Transform3D(World.missile_basis(flight.velocity,
		float(flight.age_ms) / MISSILE_SPIN_MS_PER_DEGREE).scaled(Vector3.ONE / 32.0), flight.position)


## In the air, CG_Missile's rule. At rest the roll freezes: a stationary missile spins by
## `s1->time`, not the running clock (cg_ents.c:581-589). An unlit rested stick is G_Suck's
## ET_ITEM (g_missile.c:1313-1338), drawn lying as a dropped stick is.
func _pose_dynamite(item: Dictionary) -> void:
	var flight: RefCounted = item.flight
	if not bool(flight.settled):
		# Kept only while it rests, so a stick that is ever moving again flies.
		item.erase("rest_pose")
		_face_missile(item)
		return
	if not item.has("rest_pose"):
		item["rest_pose"] = _dynamite_rest_pose(item)
	var pose: Transform3D = item.rest_pose
	(item.visual as Node3D).transform = Transform3D(pose.basis, flight.position + pose.origin)


## Taken once; `origin` is the offset from the stick's origin, in world axes. Seeded from the
## stick's name, so no other sequence is disturbed.
func _dynamite_rest_pose(item: Dictionary) -> Transform3D:
	var stick_random := RandomNumberGenerator.new()
	stick_random.seed = hash(str(item.data.get("missile_id", "")))
	var turn := float(stick_random.randi_range(0, 359))
	if int(item.data.get("fuseTimeMs", -1)) >= 0:
		return Transform3D(World.missile_basis(Vector3.ZERO, turn).scaled(Vector3.ONE / 32.0), Vector3.ZERO)
	return LyingModelPose.lying_dynamite_pose(item.visual, turn)


func _make_pool_visual(origin: Vector3, lit: bool, normal: Vector3) -> Node3D:
	var visual := MolotovFire.new()
	add_child(visual)
	visual.configure("pool")
	visual.position = origin
	# The fire and marks draw from the pool's own generator, never _effect_random.
	_pool_sequence += 1
	visual.seed_pool(18581 + _pool_sequence * 7919)
	_color_pool(visual, lit)
	return visual

func _color_pool(visual: Node3D, lit: bool) -> void:
	var was_burning: bool = visual.is_fire_active()
	visual.set_lit(lit)
	if visual.is_fire_active() and not was_burning:
		_pool_sequence += 1
		visual.set_meta("fire_order", _pool_sequence)


## A network client's landed drop, drawn where the server's `impact` says. The pool itself is the
## server's; this visual lives on its own clock as a freed pool does (cg_localents.c:510-555,
## 720-783), so it joins the lingering list.
func present_pool(origin: Vector3, lit: bool, normal: Vector3 = Vector3.UP) -> Node3D:
	var visual: Node3D = _make_pool_visual(origin, lit, normal)
	_lingering_pool_visuals.append(visual)
	return visual


## EV_WHISKEY_BURNS for a pool a client drew unlit (cg_event.c:1514-1517): the nearest never-burnt
## pool within `radius` metres takes its fire. False when there is none, so a repeat does nothing.
func present_pool_ignited(position: Vector3, radius: float = 0.25) -> bool:
	var best: Node3D = null
	var best_distance: float = radius
	for visual: Node3D in _lingering_pool_visuals:
		# `fire_order` is set the first time a pool burns; a pool whose fire has
		# since gone out is not an unlit one.
		if visual.has_meta("fire_order"):
			continue
		var distance: float = visual.position.distance_to(position)
		if distance <= best_distance:
			best = visual
			best_distance = distance
	if best == null:
		return false
	_color_pool(best, true)
	return true


## The pools drawn without a simulation behind them, for a test and the diagnose key.
func drawn_pools() -> Array[Node3D]:
	return _lingering_pool_visuals.duplicate()


func is_fire_looping() -> bool:
	return _fire_audio.is_fire_looping()
