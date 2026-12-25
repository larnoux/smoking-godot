# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed: Smokin' Guns v1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/cgame/cg_weapons.c:1585 and 2159 (the view weapon takes its parent's
# `lightingOrigin` and is drawn `RF_DEPTHHACK | RF_FIRST_PERSON | RF_MINLIGHT`) and
# code/renderer/tr_light.c:323-328 (the minimum light add every entity receives).
# Copyright (C) 1999-2005 Id Software, Inc.; Copyright (C) 2000-2003 Iron Claw
# Interactive; Copyright (C) 2005-2012 Smokin' Guns. GNU GPL version 2 or later;
# WITHOUT ANY WARRANTY.
extends RefCounted
## The sky supplies bounce but misses small lamps. Keep half the directed grid
## light in shade and leave specular highlights to the visible sun.
const SHADE_GRID_GAIN := 0.50
const SUN_ENERGY := 1.35
const SUN_TRANSITION_SECONDS := 0.09

var _rig: Node3D
var _key: DirectionalLight3D
var _environment: Environment
var _live := false
var _sun_source: RefCounted
var _sun: DirectionalLight3D
var _exposure := 0.0
var _grid_strength := 0.0
var _saved_specular: float
var _saved_sky_share: float


func configure(owner: Node3D, key: DirectionalLight3D, environment: Environment) -> void:
	_rig = owner
	_key = key
	_environment = environment


func enable(enabled: bool) -> void:
	if _live == enabled:
		return
	_live = enabled
	if not is_equal_approx(_rig.share, 1.0):
		_rig.sample_world()


func sample(world: World3D, grid: RefCounted) -> void:
	if not _live and _sun == null:
		return
	var source: RefCounted
	if _live and is_zero_approx(_rig.share) and grid != null and world != null and world.environment != null:
		source = world.environment.get_meta(&"weapon_sun", null)
		if source != null and not source.call("available"):
			source = null
	if source == _sun_source:
		return
	clear()
	if source == null:
		return
	_sun_source = source
	_saved_specular = _key.light_specular
	_saved_sky_share = _environment.ambient_light_sky_contribution
	_key.light_specular = 0.0
	_environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	_environment.ambient_light_sky_contribution = 1.0
	_sun = DirectionalLight3D.new()
	_sun.name = "WeaponSun"
	_sun.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	_sun.light_color = Color(1.0, 0.94, 0.83)
	_rig.add_child(_sun)
	_update_sun(SUN_TRANSITION_SECONDS)
	_rig.turn_key()


func clear() -> void:
	if _sun == null:
		return
	_sun.visible = false
	_rig.remove_child(_sun)
	_sun.queue_free()
	_sun = null
	_sun_source = null
	_key.light_specular = _saved_specular
	_environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	_environment.ambient_light_sky_contribution = _saved_sky_share


func advance(delta: float) -> void:
	if _sun != null and is_instance_valid(_rig.probe):
		_update_sun(delta)


func _update_sun(delta: float) -> void:
	var target := 1.0 if _sun_source.call("visible_at", _rig.probe.global_position) else 0.0
	_exposure = move_toward(_exposure, target, delta / SUN_TRANSITION_SECONDS)
	_sun.light_energy = SUN_ENERGY * _exposure
	_apply_fill()


func _apply_fill() -> void:
	_key.light_energy = _grid_strength * SHADE_GRID_GAIN * (1.0 - _exposure)


func apply_grid(strength: float, base_energy: float) -> void:
	if _sun == null:
		_key.light_energy = base_energy
	else:
		_grid_strength = strength
		_apply_fill()


func turn() -> void:
	if _sun != null:
		var toward: Vector3 = _sun_source.get("direction")
		var up := Vector3.RIGHT if absf(toward.y) > 0.99 else Vector3.UP
		_sun.basis = _rig.view_from_world() * Basis.looking_at(-toward, up)
