# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed: Smokin' Guns v1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/cgame/cg_weapons.c:1585 and 2159 (the view weapon takes its parent's
# `lightingOrigin` and is drawn `RF_DEPTHHACK | RF_FIRST_PERSON | RF_MINLIGHT`) and
# code/renderer/tr_light.c:323-328 (the minimum light add every entity receives).
# Copyright (C) 1999-2005 Id Software, Inc.; Copyright (C) 2000-2003 Iron Claw
# Interactive; Copyright (C) 2005-2012 Smokin' Guns. GNU GPL version 2 or later;
# WITHOUT ANY WARRANTY.
extends Node3D

const STUDIO_AMBIENT_COLOR := Color(0.85, 0.87, 0.92)
const STUDIO_AMBIENT_ENERGY := 0.8
const STUDIO_KEY_ROTATION := Vector3(-35.0, -30.0, 0.0)
const STUDIO_KEY_ENERGY := 1.1
## `ent->ambientLight[i] += tr.identityLight * 32`, in Godot's 0-1 terms.
const MINLIGHT_ADD := 32.0 / 255.0
## Seconds. Walking from sun into shade is far slower than a frame.
const SAMPLE_INTERVAL := 0.1
## Metres.
const SHADOW_REACH := 60.0
## World solids only, as the source's own traces use.
const SOLID_MASK := 1
## Per second, so walking under a beam does not strobe the gun.
const SHADE_RATE := 8.0
const GRID_META: StringName = &"map_light_grid_source"
## Compatibility clamps N.L before wrapping. Roughness r leaves the unlit side at
## r/(1+r)^2 and the facing side at 1/(1+r).
const WRAP_MODE := BaseMaterial3D.DIFFUSE_LAMBERT_WRAP
const WRAP_ROUGHNESS := 0.25
## Roughness also sizes Godot's highlight, which at 0.25 puts plastic glints on the metal.
const WRAP_SPECULAR := BaseMaterial3D.SPECULAR_DISABLED
## PBR meshes keep their authored roughness, metalness and normal maps.
const KEEP_MATERIAL_META: StringName = &"weapon_keeps_own_material"

const LightMode = preload("res://scripts/presentation/weapons/weapon_light_mode.gd")
const OriginalLight = preload("res://scripts/presentation/weapons/original_weapon_light.gd")
const EnhancedLight = preload("res://scripts/presentation/weapons/enhanced_weapon_light.gd")

var original := OriginalLight.new(self)
var enhanced := EnhancedLight.new(self)
var active_mode: LightMode
var _wrapped: Dictionary = {}

## A standalone viewport starts at full studio light until a host supplies the mix.
var share := 1.0
## Where the gun's owner stands, in the *game* world; this rig lives in the weapon's own
## world, so everything is sampled through it.
var probe: Node3D
var _environment: WorldEnvironment
var _key: DirectionalLight3D
var _world_light: DirectionalLight3D
var _elapsed := 0.0
## 1.0 in the open, 0.0 with something between the owner and the light.
var _sunlit := 1.0
## The private camera stays fixed, so the map light is turned into the player's view to
## keep highlights anchored in the world.
var _follow_source: Node3D
var _follow_private: Node3D
## A light's basis in the WORLD (it shines along -Z); not valid under the studio rig or
## with no map light.
var _map_key := Basis.IDENTITY
var _map_key_valid := false


static func requested_mode() -> String:
	var args := OS.get_cmdline_user_args()
	if args.has("--legacy-weapon-lighting") or args.has("--weapon-lighting=classic"):
		return "classic"
	if args.has("--weapon-lighting=original"):
		return "original"
	if args.has("--weapon-lighting=enhanced"):
		return "enhanced"
	return ""


func select_mode(mode: LightMode) -> void:
	if active_mode == mode:
		return
	if active_mode != null:
		active_mode.deactivate()
	active_mode = mode
	if active_mode != null:
		active_mode.activate(probe)


func set_live_lighting(enabled: bool) -> void:
	enhanced.sun.enable(enabled and requested_mode() != "classic")


func _physics_process(delta: float) -> void:
	enhanced.sun.advance(delta)


func studio_brightness(key_weight: float) -> float:
	return STUDIO_AMBIENT_COLOR.get_luminance() * STUDIO_AMBIENT_ENERGY + key_weight * STUDIO_KEY_ENERGY


func configure(viewport: SubViewport, world_probe: Node3D = null) -> void:
	probe = world_probe
	_environment = WorldEnvironment.new()
	_environment.name = "WeaponViewEnvironment"
	_environment.environment = Environment.new()
	_environment.environment.background_mode = Environment.BG_CLEAR_COLOR
	_environment.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	viewport.add_child(_environment)
	_key = DirectionalLight3D.new()
	_key.name = "WeaponViewKeyLight"
	viewport.add_child(_key)
	enhanced.sun.configure(self, _key, _environment.environment)
	viewport.add_child(self)
	_apply_studio()
	apply_wrap_shading()
	if probe != null:
		var eye := probe.get("_source_camera") as Camera3D
		var mode := requested_mode()
		if eye != null and (eye.has_meta(&"weapon_lighting_modes") or not mode.is_empty()):
			var modes: Node = load("res://scripts/presentation/weapons/weapon_lighting_modes.gd").new()
			# Release the sky before Godot starts removing the viewport's children.
			probe.add_child(modes)
			modes.call("configure", probe, eye, mode)


func set_original_lighting(eye: Node3D, camera: Node3D) -> void:
	select_mode(null)
	if eye != null and camera != null:
		active_mode = original
		original.set_cameras(eye, camera)


func bind_original(top: Node) -> void:
	original.bind(top, _wrapped, KEEP_MATERIAL_META)


func uses_original_lighting() -> bool:
	return active_mode == original


## The graphics option; takes effect at once, not at the next sample.
func set_share(wanted: float) -> void:
	var next: float = clampf(wanted, 0.0, 1.0) if is_finite(wanted) else 1.0
	if is_equal_approx(share, next) and _environment != null:
		return
	share = next
	_sunlit = 1.0
	if is_equal_approx(share, 1.0):
		enhanced.sun.clear()
		_apply_studio()
	else:
		sample_world()


func _process(delta: float) -> void:
	_advance_rig(delta)
	if active_mode != null:
		active_mode.advance()


func _advance_rig(delta: float) -> void:
	if is_equal_approx(share, 1.0) or _environment == null:
		return
	# Every frame, not every sample: the player turns faster than the world's light changes.
	turn_key()
	_elapsed += delta
	if _elapsed < SAMPLE_INTERVAL:
		return
	_elapsed = 0.0
	FrameProfiler.begin(&"weapon/lighting")
	sample_world()
	FrameProfiler.end(&"weapon/lighting")


## Public: a test has no frames to wait for.
func sample_world() -> void:
	if _environment == null or _key == null:
		return
	var world: World3D = probe.get_world_3d() if is_instance_valid(probe) else null
	var grid: RefCounted = light_grid()
	enhanced.sun.sample(world, grid)
	if grid != null:
		_sample_grid(grid)
		return
	if _grid_unread():
		# A packaged map with no readable grid has zero scene ambient.
		_apply_studio()
		return
	var settings: Environment = world.environment if world != null else null
	var ambient_color := STUDIO_AMBIENT_COLOR
	var ambient_energy := 0.0
	var has_ambient: bool = settings != null \
			and settings.ambient_light_source == Environment.AMBIENT_SOURCE_COLOR
	if not has_ambient and _find_world_light(world) == null:
		# Nothing to sample: the floor alone would be black.
		_apply_studio()
		return
	if has_ambient:
		ambient_color = settings.ambient_light_color
		ambient_energy = settings.ambient_light_energy
	# The source's floor is an add, not a clamp, and belongs to the map's half of the
	# blend: the studio rig is a floor of its own.
	_environment.environment.ambient_light_color = ambient_color.lerp(
		STUDIO_AMBIENT_COLOR, share)
	_environment.environment.ambient_light_energy = lerpf(
		ambient_energy + MINLIGHT_ADD, STUDIO_AMBIENT_ENERGY, share)
	var light: DirectionalLight3D = _find_world_light(world)
	var studio_basis := Basis.from_euler(
		Vector3(deg_to_rad(STUDIO_KEY_ROTATION.x), deg_to_rad(STUDIO_KEY_ROTATION.y), 0.0))
	if light == null:
		_map_key_valid = false
		_key.basis = studio_basis
		_key.light_color = Color.WHITE
		_key.light_energy = STUDIO_KEY_ENERGY * share
		return
	# The mix turns one light rather than crossfading two: one shadow across the gun.
	_map_key = light.global_basis.orthonormalized()
	_map_key_valid = true
	if _following():
		turn_key()
	else:
		_key.basis = Basis(Quaternion(light.global_basis.orthonormalized()).slerp(
			Quaternion(studio_basis), share))
	_key.light_color = light.light_color.lerp(Color.WHITE, share)
	_sunlit = move_toward(_sunlit, 0.0 if _shaded(world, light) else 1.0,
		SHADE_RATE * SAMPLE_INTERVAL)
	_key.light_energy = lerpf(light.light_energy * _sunlit, STUDIO_KEY_ENERGY, share)


## A lightmapped map has no lights or ambient in its scene; the grid at the owner is the
## map's half of the blend. It already carries the source's minimum add and shade.
func _sample_grid(grid: RefCounted) -> void:
	var light: Dictionary = grid.call("sample", probe.global_position)
	var ambient: Color = light.ambient
	var directed: Color = light.directed
	var strength := maxf(directed.r, maxf(directed.g, directed.b))
	var toward: Vector3 = light.direction
	var up := Vector3.RIGHT if absf(toward.y) > 0.99 else Vector3.UP
	var studio_basis := Basis.from_euler(
		Vector3(deg_to_rad(STUDIO_KEY_ROTATION.x), deg_to_rad(STUDIO_KEY_ROTATION.y), 0.0))
	_environment.environment.ambient_light_color = ambient.lerp(STUDIO_AMBIENT_COLOR, share)
	_environment.environment.ambient_light_energy = lerpf(1.0, STUDIO_AMBIENT_ENERGY, share)
	# A light shines along its own -Z, and the grid's direction points at the light.
	_map_key = Basis.looking_at(-toward, up)
	_map_key_valid = true
	if _following():
		turn_key()
	else:
		_key.basis = Basis(Quaternion(Basis.looking_at(-toward, up)).slerp(
			Quaternion(studio_basis), share))
	var key_color := Color(directed.r, directed.g, directed.b) / strength if strength > 0.0 else Color.WHITE
	_key.light_color = Color(key_color.r, key_color.g, key_color.b).lerp(Color.WHITE, share)
	enhanced.sun.apply_grid(strength, lerpf(strength, STUDIO_KEY_ENERGY, share))


## GRID_META on the probe or an ancestor (the presenter puts it on the camera).
func light_grid() -> RefCounted:
	var node: Node = probe if is_instance_valid(probe) else null
	while node != null:
		if node.has_meta(GRID_META):
			var grid: Variant = node.get_meta(GRID_META)
			if grid is RefCounted and (grid as RefCounted).has_method("is_valid") \
					and (grid as RefCounted).call("is_valid"):
				return grid as RefCounted
		node = node.get_parent()
	return null


## Hosts hand over the arena's grid object whether or not its BSP opened.
func _grid_unread() -> bool:
	var node: Node = probe if is_instance_valid(probe) else null
	while node != null:
		if node.has_meta(GRID_META):
			var grid: Variant = node.get_meta(GRID_META)
			return grid is RefCounted and (grid as RefCounted).has_method("is_valid") \
				and not (grid as RefCounted).call("is_valid")
		node = node.get_parent()
	return false


## Returns how many surfaces it changed. The catalogue's meshes and materials are shared
## process-wide, so a copy goes on the surface override and the shared one is never
## edited. Unshaded and non-BaseMaterial3D materials are left alone. Safe to call again.
func apply_wrap_shading(root: Node = null) -> int:
	var top: Node = root if root != null else get_parent()
	if top == null:
		return 0
	var changed := 0
	for node: Node in top.find_children("*", "MeshInstance3D", true, false):
		var instance := node as MeshInstance3D
		if instance.mesh == null or instance.has_meta(KEEP_MATERIAL_META):
			continue
		for surface: int in instance.mesh.get_surface_count():
			# An existing override is an effect's, edited in place, or this rig's copy.
			if instance.get_surface_override_material(surface) != null:
				continue
			var base := instance.mesh.surface_get_material(surface) as BaseMaterial3D
			if base == null or base.blend_mode != BaseMaterial3D.BLEND_MODE_MIX \
					or base.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED \
					or base.diffuse_mode == WRAP_MODE:
				continue
			instance.set_surface_override_material(surface, wrap_copy(base))
			changed += 1
	if original.bound and changed > 0:
		bind_original(top)
		original.advance()
	return changed


func wrap_copy(base: BaseMaterial3D) -> BaseMaterial3D:
	var copy: BaseMaterial3D = _wrapped.get(base) as BaseMaterial3D
	if copy == null:
		copy = base.duplicate() as BaseMaterial3D
		copy.diffuse_mode = WRAP_MODE
		copy.roughness = WRAP_ROUGHNESS
		copy.specular_mode = WRAP_SPECULAR
		_wrapped[base] = copy
	return copy


## Null before `configure`.
func view_environment() -> Environment:
	return _environment.environment if _environment != null else null


func key_light() -> DirectionalLight3D:
	return _key


func snapshot() -> Dictionary:
	return {
		"share": share,
		"ambient_color": _environment.environment.ambient_light_color if _environment != null else Color.BLACK,
		"ambient_energy": _environment.environment.ambient_light_energy if _environment != null else 0.0,
		"key_energy": _key.light_energy if _key != null else 0.0,
		"key_rotation_degrees": _key.global_rotation_degrees if _key != null else Vector3.ZERO,
		"sunlit": _sunlit,
		"world_light": _world_light.name if is_instance_valid(_world_light) else "",
	}


## `source` is the player's camera in the game's world, `private` this rig's camera;
## `null`s turn following off. The key is put right at once.
func set_view_follow(source: Node3D, private: Node3D) -> void:
	_follow_source = source
	_follow_private = private
	if _environment == null or is_equal_approx(share, 1.0) or not is_inside_tree():
		return
	sample_world()


func is_following_view() -> bool:
	return _following()


## A world direction `d` is seen in the gun's world at `view_from_world() * d`; identity
## when not following.
func view_from_world() -> Basis:
	if not _following():
		return Basis.IDENTITY
	return _follow_private.global_basis.orthonormalized() * _follow_source.global_basis.orthonormalized().inverse()


## Puts the map's half of the key into the view as the player faces now, blended by `share`
## as a sample does. Public for a caller that must see this frame's key.
func turn_key() -> void:
	enhanced.sun.turn()
	if not _following() or not _map_key_valid or _key == null:
		return
	var studio_basis := Basis.from_euler(
		Vector3(deg_to_rad(STUDIO_KEY_ROTATION.x), deg_to_rad(STUDIO_KEY_ROTATION.y), 0.0))
	_key.basis = Basis(Quaternion((view_from_world() * _map_key).orthonormalized()).slerp(
		Quaternion(studio_basis), share))


## A unit WORLD direction pointing at the map's key; ZERO under the studio rig or with no
## map light.
func map_light_toward() -> Vector3:
	if not _map_key_valid or is_equal_approx(share, 1.0):
		return Vector3.ZERO
	return _map_key.z.normalized()


func _following() -> bool:
	return is_instance_valid(_follow_source) and is_instance_valid(_follow_private) \
		and _follow_source.is_inside_tree() and _follow_private.is_inside_tree()


func _apply_studio() -> void:
	_map_key_valid = false
	if _environment == null or _key == null:
		return
	_environment.environment.ambient_light_color = STUDIO_AMBIENT_COLOR
	_environment.environment.ambient_light_energy = STUDIO_AMBIENT_ENERGY
	_key.rotation_degrees = STUDIO_KEY_ROTATION
	_key.light_color = Color.WHITE
	_key.light_energy = STUDIO_KEY_ENERGY


## The brightest directional light in the owner's world: every weapon view has a light
## of its own in the same scene tree, in a world of its own.
func _find_world_light(world: World3D) -> DirectionalLight3D:
	if is_instance_valid(_world_light) and _world_light.is_visible_in_tree() \
			and _world_light.get_world_3d() == world:
		return _world_light
	_world_light = null
	if world == null or not is_instance_valid(probe) or probe.get_tree() == null:
		return null
	var best := 0.0
	for node: Node in probe.get_tree().root.find_children("*", "DirectionalLight3D", true, false):
		var light := node as DirectionalLight3D
		if not light.is_visible_in_tree() or light.get_world_3d() != world:
			continue
		if _world_light == null or light.light_energy > best:
			_world_light = light
			best = light.light_energy
	return _world_light


## A directional light travels along its own -Z, so the light lies along +Z.
func _shaded(world: World3D, light: DirectionalLight3D) -> bool:
	var space: PhysicsDirectSpaceState3D = world.direct_space_state if world != null else null
	if space == null or not is_instance_valid(probe):
		return false
	var toward: Vector3 = light.global_transform.basis.z * SHADOW_REACH
	var query := PhysicsRayQueryParameters3D.create(probe.global_position,
		probe.global_position + toward, SOLID_MASK)
	query.exclude = _probe_exclusions()
	FrameProfiler.count(&"space queries")
	return not space.intersect_ray(query).is_empty()


## The owner's own body is always between them and everything.
func _probe_exclusions() -> Array[RID]:
	var bodies: Array[RID] = []
	var node: Node = probe
	while node != null:
		if node is CollisionObject3D:
			bodies.append((node as CollisionObject3D).get_rid())
		node = node.get_parent()
	return bodies
