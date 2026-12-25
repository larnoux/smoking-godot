# SPDX-License-Identifier: GPL-2.0-or-later
# Host-owned combat application for the existing weapon state events.
extends RefCounted

const RegisteredBallistics = preload("res://scripts/domain/weapons/registered_firearm_ballistics.gd")
const RemingtonRange = preload("res://scripts/domain/weapons/remington_ballistics.gd")
const WeaponBoreQuery = preload("res://scripts/adapters/aim/weapon_bore_query.gd")
const LocatedTrace = preload("res://scripts/adapters/combat/located_trace.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const GatlingAim = preload("res://scripts/gameplay/loadouts/gatling_aim.gd")
const ProjectileWorld = preload("res://scripts/adapters/weapons/projectile_world.gd")
const DamageModel = preload("res://scripts/domain/damage/damage_model.gd")
const SpreadSettingsLoader = preload("res://scripts/adapters/weapons/spread_settings_loader.gd")
const Items = preload("res://scripts/domain/items/item_catalogue.gd")
const WeaponTraits = preload("res://scripts/domain/weapons/weapon_traits.gd")
const Penetration = preload("res://scripts/adapters/weapons/penetration_query.gd")
const PenetrationRules = preload("res://scripts/domain/weapons/surface_penetration.gd")
const CollisionLayers = preload("res://scripts/domain/combat/collision_layers.gd")
const ShotWorld = preload("res://scripts/adapters/weapons/shot_world.gd")

## MASK_SHOT (bg_public.h:1346), which has no CONTENTS_PLAYERCLIP: always asked through `ShotWorld`.
const SHOT_MASK: int = CollisionLayers.SHOT_MASK

## `DAM_FACTOR` (g_weapon.c:1119): halves only a pellet's shoot-through reach, not its damage.
const PELLET_DAM_FACTOR: float = 0.5

## The registry `ballistics` that are hitscan and bind a bore; a path is chosen by this, never by id.
const BORE_BALLISTICS: Array[String] = ["bullet", "pellets"]

## Which of FireWeapon's two gametype branches spreads these shots; see `set_gametype`.
var spread_profile: int = SpreadSettingsLoader.shared().profile
var actor_id: String
var actor: CharacterBody3D
var random: RandomNumberGenerator
var shot_query: RefCounted
var target_provider: Callable
var damage_callback: Callable
var projectile_world: Node3D
var _recipes: Dictionary = {}
var _traits: WeaponTraits = WeaponTraits.new()
var aim_runtime: RefCounted
var aim_generation := 1
## G_HitModelCheck: `(victim_id, body, muzzle, entry) -> int`, -1 between the limbs.
var hit_locator: Callable = Callable()
## `(actor_id, hit, damage, weapon_class) -> void`. Unset without a map.
var map_damage: Callable = Callable()
## `(hit) -> int`, what `BG_ShootThruWall` reads off `tr.surfaceFlags` (g_weapon.c:825).
var surface_flags: Callable = Callable()
## The shot being resolved: body -> target, read once, and the ids its own pellets killed.
var _shot_targets: Dictionary = {}
var _shot_targets_read: bool = false
var _shot_killed: Dictionary = {}
static var _reported_no_traits: bool = false


func _init(configured_actor_id: String = "", configured_actor: CharacterBody3D = null, configured_random: RandomNumberGenerator = null, configured_shot_query: RefCounted = null, configured_target_provider: Callable = Callable(), configured_damage_callback: Callable = Callable(), configured_projectile_world: Node3D = null) -> void:
	actor_id = configured_actor_id
	actor = configured_actor
	random = configured_random if configured_random != null else RandomNumberGenerator.new()
	shot_query = configured_shot_query
	target_provider = configured_target_provider
	damage_callback = configured_damage_callback
	projectile_world = configured_projectile_world


func set_recipes(recipes: Array[Dictionary]) -> void:
	_recipes.clear()
	for recipe: Dictionary in recipes:
		_recipes[str(recipe.get("id", ""))] = recipe.duplicate(true)
	_traits = WeaponTraits.from_recipes(recipes) as WeaponTraits


func set_hit_locator(locator: Callable) -> void:
	hit_locator = locator


## `FireWeapon`'s gametype block (`g_weapon.c:1954-1968`); an explicit `profile=` in
## `config/spread.cfg` still wins.
func set_gametype(gametype: int) -> void:
	spread_profile = SpreadSettingsLoader.shared().profile_for_gametype(gametype)


func set_map_damage(callback: Callable) -> void:
	map_damage = callback


func set_surface_flags(callback: Callable) -> void:
	surface_flags = callback


func set_authoritative_aim(runtime: RefCounted, generation: int = 1) -> void:
	aim_runtime = runtime
	aim_generation = generation


## The source's G_Damage asks nothing of the traced entity; a breakable is gated only by its
## `weapon` key (g_weapon.c:762-830, 263-336; g_combat.c:1606-1610).
func _damage_map_entity(hit: Dictionary, amount: float, weapon_id: String) -> void:
	if not map_damage.is_valid() or hit.is_empty() or amount <= 0.0:
		return
	map_damage.call(actor_id, hit, amount, weapon_class_for(weapon_id, _traits))


## The item classname a breakable's `weapon` key names the weapon by.
static func weapon_class_for(weapon_id: String, traits: WeaponTraits) -> String:
	var type_id: String = traits.short_id_of(weapon_id)
	return Items.class_for_weapon(type_id) if not type_id.is_empty() else ""


## The inventory's hands as aim bindings; rebinding a stable instance keeps its recoil.
## The snapshot carries no traits, so a caller without its own binds no single gun.
static func bindings_for_snapshot(snapshot: Dictionary, traits: WeaponTraits) -> Array[Dictionary]:
	var bindings: Array[Dictionary] = []
	if bool(snapshot.get("dual_wield", false)):
		var dual: Dictionary = snapshot.get("dual", {})
		for hand: String in ["left", "right"]:
			var entry: Dictionary = dual.get(hand, {})
			var weapon_id: String = str(entry.get("weapon_id", ""))
			if weapon_id.is_empty():
				continue
			bindings.append({"hand": hand, "instance_id": str(entry.get("instance_id", "")), "definition_id": weapon_id + ":" + hand, "action": _aim_action(str(entry.get("action_state", "ready")))})
		return bindings
	if traits == null or traits.is_empty():
		if not _reported_no_traits:
			_reported_no_traits = true
			push_error("ArsenalCombat.bindings_for_snapshot: no weapon traits, so no gun binds a bore; pass the caller's WeaponTraits")
		return bindings
	var range_id: String = str(snapshot.get("selected_weapon", ""))
	var weapon_id: String = str(snapshot.get("selected_weapon_id", ""))
	if weapon_id.is_empty() or not weapon_id.begins_with("wp_"):
		for weapon: Dictionary in snapshot.get("weapons", []):
			if str(weapon.get("id", "")) == range_id:
				weapon_id = str(weapon.get("weapon_id", ""))
				break
	if traits.ballistics(traits.short_id_of(weapon_id)) in BORE_BALLISTICS:
		var action := "ready"
		for weapon: Dictionary in snapshot.get("weapons", []):
			if str(weapon.get("id", "")) == range_id:
				action = str(weapon.get("action_state", "ready"))
				break
		bindings.append({"hand": "single", "instance_id": str(snapshot.get("selected_instance_id", "")), "definition_id": weapon_id + ":single", "action": _aim_action(action)})
	return bindings


static func _aim_action(source_action: String) -> String:
	match source_action:
		"ready": return "IDLE"
		"cooldown", "firing": return "FIRE"
		"alternate_cooldown": return "ALT_FIRE"
		"reloading", "suppressed": return "RELOAD"
		"raising": return "DRAW"
		"dead", "invalid", "unknown_hand": return "DEAD"
		_: return "DEAD"


## A double barrel's alternate fires both tubes (bg_pmove.c:2885-2886, 2906-2908); its primary
## the first tube while two shells are loaded, the second once one is.
static func normalize_discharge(event: Dictionary, post_loaded: int, generation: int = 1, double_barrel: bool = false) -> Dictionary:
	var weapon_id: String = str(event.get("weapon_id", ""))
	var alternate: bool = bool(event.get("alternate", false))
	var barrel_indices: Array[int] = [0]
	if double_barrel:
		if alternate:
			barrel_indices = [0, 1]
		else:
			var pre_loaded: int = post_loaded + int(event.get("shells", 1))
			barrel_indices = [0 if pre_loaded >= 2 else 1]
	return {"weapon_id": weapon_id, "instance_id": str(event.get("instance_id", "")), "hand": str(event.get("hand", "single")), "shot_sequence": int(event.get("shot_id", -1)), "alternate": alternate, "barrel_indices": barrel_indices, "generation": generation}


## `{}`, which the range passes for its Remington and Winchester, is one barrel.
static func double_barrel(recipe: Dictionary) -> bool:
	return not recipe.is_empty() and bool(WeaponTraits.rules_row(recipe).get("double_barrel", false))


static func ballistics(recipe: Dictionary) -> String:
	return str(WeaponTraits.rules_row(recipe).get("ballistics", ""))


func resolve_event(event: Dictionary, command: RefCounted) -> Array[Dictionary]:
	var kind: String = str(event.get("kind", ""))
	if actor == null or command == null:
		return []
	_begin_shot()
	if kind == "shot":
		# A throw does damage only from its later projectile_spawn.
		var recipe: Dictionary = _recipes.get(str(event.get("weapon_id", "")), {})
		if not recipe.is_empty() and ballistics(recipe) == "thrown": return []
		# Only a firearm the host bound this tick resolves through V2.
		if actor.has_method("is_authoritative_aim_enabled") and bool(actor.call("is_authoritative_aim_enabled")):
			if aim_runtime == null:
				push_error("V2 shot rejected: no authoritative aim runtime")
				return []
			if fires_through_the_scope(event):
				return _resolve_scoped_shot(event, command)
			return _resolve_authoritative_shot(event, command)
		return _resolve_shot(event, command)
	if kind == "melee":
		return _resolve_melee(event, command)
	if kind == "projectile_spawn":
		return _resolve_projectile(event, command)
	return []


## `through_the_eye` asks the eye cast by name: `cast_from_actor` would send a boxed actor to V1.
func _resolve_shot(event: Dictionary, command: RefCounted, through_the_eye: bool = false) -> Array[Dictionary]:
	var weapon_id: String = str(event.get("weapon_id", ""))
	var recipe: Dictionary = _recipes.get(weapon_id, {})
	if recipe.is_empty() or shot_query == null:
		return []
	if through_the_eye and not shot_query.has_method("cast_vanilla_from_actor"):
		push_error("scoped shot rejected: the shot query has no eye cast")
		return []
	var alternate: bool = bool(event.get("alternate", false))
	var moving: bool = command.move != Vector2.ZERO
	var crouch: bool = bool(command.crouch_held)
	var kind: String = ballistics(recipe)
	var shotgun: bool = kind == "pellets"
	# Only the Sharps carries the two scope flags.
	var spread: float = RegisteredBallistics.spread_for(recipe, moving, crouch, alternate, bool(event.get("scoped", false)), bool(event.get("scope_fitted", false)), spread_profile)
	var pellets: int = RegisteredBallistics.pellet_count(recipe, alternate) if shotgun else 1
	var blast_angle: float = random.randf() if shotgun else 0.0
	# EXPERIMENTAL — for owner review: the mounted Gatling's aim lives in gatling_aim.gd.
	var mounted: bool = GatlingAim.applies(kind, shot_query)
	var aim: Vector2 = GatlingAim.aim_for(command) if mounted else Vector2(command.aim_yaw, command.aim_pitch)
	var results: Array[Dictionary] = []
	for pellet: int in pellets:
		var offset: Vector2
		if shotgun:
			offset = RegisteredBallistics.offset_for(recipe, spread, blast_angle, random.randf(), random.randf(), pellet, pellets)
		else:
			offset = _offset_for(recipe, spread)
		var query: Dictionary
		if mounted:
			query = GatlingAim.cast(shot_query, actor, aim, offset, command)
		elif through_the_eye:
			query = shot_query.cast_vanilla_from_actor(actor, aim, offset)
		else:
			query = shot_query.cast_from_actor(actor, aim, offset)
		if _is_killed_body((query.hit as Dictionary).get("collider")):
			# A host that leaves the dead solid: the line goes on past the body.
			query = query.duplicate()
			query.hit = _past_the_dead(query.hit, query.end)
		var damage: float = RegisteredBallistics.damage_for(recipe, spread_profile)
		var falloff: float = float(recipe.get("gameplay", {}).get("range", 1e9))
		var walk: Dictionary = _walk_segments(query, weapon_id, damage, falloff, shotgun)
		var victim: Dictionary = walk.victim
		var trace: Dictionary = walk.trace
		var result: Dictionary = _result(event, query, victim, walk.damage_result as Dictionary, pellet, pellets)
		_merge_trace(result, trace)
		result.merge({"alternate": alternate, "spread": spread, "offset": offset, "aim": aim})
		_merge_crossings(result, walk)
		results.append(result)
	return results


## With the eye at the Sharps scope's glass the shot leaves the eye, not the bore: the one
## exception to the simulated gun, as the original shoots along `ps.viewangles`
## (g_weapon.c:1888-1902, 1984, 621-631, 2053-2058).
static func fires_through_the_scope(event: Dictionary) -> bool:
	return bool(event.get("scoped", false))


## The bullet is the Vanilla eye cast; the discharge is still frozen and kicked as a V2 shot,
## and each result carries the spent `request` so the host publishes the kicked pose.
func _resolve_scoped_shot(event: Dictionary, command: RefCounted) -> Array[Dictionary]:
	var recipe: Dictionary = _recipes.get(str(event.get("weapon_id", "")), {})
	if recipe.is_empty():
		return []
	var accepted_event: Dictionary = normalize_discharge(event, int(event.get("post_loaded", 0)), aim_generation, double_barrel(recipe))
	var request_result: Dictionary = aim_runtime.snapshot_discharge(actor_id, accepted_event, actor.call("authoritative_eye_world"), RemingtonRange.FORWARD_DISTANCE)
	if not bool(request_result.get("ok", false)):
		push_error("V2 scoped shot request rejected: " + str(request_result.get("error", "unknown")))
		return []
	var request: Dictionary = request_result["request"]
	var results: Array[Dictionary] = _resolve_shot(event, command, true)
	if results.is_empty():
		return results
	for result: Dictionary in results:
		result["request"] = request.duplicate(true)
	if not aim_runtime.apply_discharge_recoil(request):
		push_error("V2 recoil rejected for accepted scoped discharge")
	return results


func _resolve_authoritative_shot(event: Dictionary, command: RefCounted) -> Array[Dictionary]:
	var weapon_id: String = str(event.get("weapon_id", ""))
	var recipe: Dictionary = _recipes.get(weapon_id, {})
	if recipe.is_empty():
		return []
	var alternate: bool = bool(event.get("alternate", false))
	var accepted_event: Dictionary = normalize_discharge(event, int(event.get("post_loaded", 0)), aim_generation, double_barrel(recipe))
	var request_result: Dictionary = aim_runtime.snapshot_discharge(actor_id, accepted_event, actor.call("authoritative_eye_world"), RemingtonRange.FORWARD_DISTANCE)
	if not bool(request_result.get("ok", false)):
		push_error("V2 shot request rejected: " + str(request_result.get("error", "unknown")))
		return []
	var request: Dictionary = request_result["request"]
	var shotgun: bool = ballistics(recipe) == "pellets"
	var spread: float = RegisteredBallistics.spread_for(recipe, command.move != Vector2.ZERO, command.crouch_held, alternate, false, false, spread_profile) if shotgun else 0.0
	var pellet_count: int = RegisteredBallistics.pellet_count(recipe, alternate) if shotgun else 1
	var blast_angle: float = random.randf() if shotgun else 0.0
	var rays: Array[Dictionary] = []
	var offsets: Array[Vector2] = []
	for pellet_index: int in pellet_count:
		var emitter: Dictionary = request.emitters[pellet_index % request.emitters.size()]
		var bore: Transform3D = emitter.bore_world
		var offset := Vector2.ZERO
		if shotgun:
			offset = RegisteredBallistics.offset_for(recipe, spread, blast_angle, random.randf(), random.randf(), pellet_index, pellet_count)
		offsets.append(offset)
		var direction: Vector3 = (-bore.basis.z * RemingtonRange.FORWARD_DISTANCE + bore.basis.x * offset.x + bore.basis.y * offset.y).normalized()
		rays.append({"pellet_index": pellet_index, "barrel_index": int(emitter.barrel_index), "origin": bore.origin, "direction": direction, "max_distance_m": RemingtonRange.FORWARD_DISTANCE})
	var world: World3D = actor.get_world_3d()
	var resolved: Dictionary = WeaponBoreQuery.cast(request, rays, world.direct_space_state, ShotWorld.exclude(world, [actor.get_rid()] as Array[RID]),
		ShotWorld.mask(world, 7), ShotWorld.mask(world, WeaponBoreQuery.GUARD_MASK))
	if not bool(resolved.get("ok", false)):
		push_error("V2 bore query rejected: " + str(resolved.get("error", "unknown")))
		return []
	var results: Array[Dictionary] = []
	for pellet: Dictionary in resolved.pellets:
		var hit: Dictionary = pellet.hit
		var endpoint: Vector3 = pellet.endpoint
		if not bool(pellet.muzzle_obstructed) and _is_killed_body(hit.get("collider")):
			# All pellets were cast before any damage; the source traces them one by one and
			# player_die clears the dead player's contents at once (g_combat.c:869).
			hit = _past_the_dead(hit, pellet.ray_end)
			endpoint = hit.get("position", pellet.ray_end)
		var distance_legacy: float = (actor.global_position + Vector3.UP * SourceSpace.ORIGIN_ABOVE_FEET_METRES).distance_to(endpoint) * SourceSpace.UNITS_PER_METRE
		var guard_contact: Dictionary = {}
		for guard: Dictionary in resolved.guards:
			if int(guard.barrel_index) == int(pellet.barrel_index):
				guard_contact = guard.guard_contact
				break
		var query := {"origin": pellet.origin, "end": endpoint, "ray_end": pellet.ray_end, "direction": pellet.direction, "hit": hit, "distance_legacy": distance_legacy, "muzzle_obstructed": pellet.muzzle_obstructed, "guard_contact": guard_contact, "authoritative": true, "request": request.duplicate(true), "pellet_index": pellet.pellet_index, "barrel_index": pellet.barrel_index}
		var victim: Dictionary = _target_for_collider(hit.get("collider"))
		var damage_result: Dictionary = {}
		var trace: Dictionary = {}
		var walk: Dictionary = {}
		if not bool(pellet.muzzle_obstructed):
			var base: float = RegisteredBallistics.damage_for(recipe, spread_profile)
			var range_units: float = float(recipe.get("gameplay", {}).get("range", 1e9))
			var first := {"origin": pellet.origin, "end": pellet.ray_end, "hit": hit, "distance_legacy": distance_legacy}
			walk = _walk_segments(first, weapon_id, base, range_units, shotgun)
			victim = walk.victim
			damage_result = walk.damage_result
			trace = walk.trace
		var result: Dictionary = _result(event, query, victim, damage_result, int(pellet.pellet_index), pellet_count)
		_merge_trace(result, trace)
		result.merge({"alternate": alternate, "spread": spread, "offset": offsets[int(pellet.pellet_index)], "aim": Vector2(command.aim_yaw, command.aim_pitch), "request": request.duplicate(true)})
		_merge_crossings(result, walk)
		results.append(result)
	if not aim_runtime.apply_discharge_recoil(request):
		push_error("V2 recoil rejected for accepted discharge")
	return results


## CheckKnifeAttack's box sweep from the eye, in either aim mode. Reach is the sweep itself;
## there is no separate range gate.
func _resolve_melee(event: Dictionary, command: RefCounted) -> Array[Dictionary]:
	if shot_query == null or not shot_query.has_method("cast_melee_from_actor"):
		push_error("melee rejected: the shot query has no knife sweep")
		return []
	var query: Dictionary = shot_query.cast_melee_from_actor(actor, Vector2(command.aim_yaw, command.aim_pitch))
	# A lying dynamite too (g_weapon.c:263-336); only a thrown knife spares it (g_missile.c:628-630).
	_hit_missile((query.get("hit", {}) as Dictionary).get("collider"), float(event.get("baseDamage", 0)), "melee")
	_damage_map_entity(query.get("hit", {}) as Dictionary, float(event.get("baseDamage", 0)), str(event.get("weapon_id", "wp_knife")))
	var victim: Dictionary = _target_for_collider((query.get("hit", {}) as Dictionary).get("collider"))
	# G_Damage's `forward` is the swing's direction (g_weapon.c:335).
	var swing: Vector3 = Vector3.ZERO
	if query.get("origin") is Vector3 and query.get("end") is Vector3:
		swing = ((query.end as Vector3) - (query.origin as Vector3)).normalized()
	var damage_result: Dictionary = _damage(victim, float(event.get("baseDamage", 0)), 1e9, 0.0, "melee", {"direction": swing}) if not victim.is_empty() else {}
	return [_result(event, query, victim, damage_result, 0, 1)]


## Bullet_Fire's G_Damage on a dynamite's box (g_weapon.c:666-673, 761-763). Returns whether it was a missile.
func _shoot_missile(hit: Dictionary, damage: float, falloff: float, distance_legacy: float, pellet: bool) -> bool:
	return _hit_missile(hit.get("collider"), _landed_damage(damage, falloff, distance_legacy, pellet), "shot")


func _landed_damage(damage: float, falloff: float, distance_legacy: float, pellet: bool) -> float:
	return DamageModel.pellet_damage(damage, falloff, distance_legacy) if pellet else DamageModel.bullet_falloff(damage, falloff, distance_legacy)


func _hit_missile(collider: Variant, amount: float, means: String) -> bool:
	if collider == null or projectile_world == null or not projectile_world.has_method("damage_missile"):
		return false
	return bool(projectile_world.call("damage_missile", collider, amount, actor_id, means, actor.get_rid()))


## FireWeapon for a throw; the command RNG serves only the missile's damage ranges.
func _resolve_projectile(event: Dictionary, command: RefCounted) -> Array[Dictionary]:
	if projectile_world == null or not projectile_world.has_method("spawn_throw"):
		return []
	var weapon_id: String = str(event.get("weapon_id", ""))
	var recipe: Dictionary = _recipes.get(weapon_id, {})
	var source_id: String = ProjectileWorld.missile_source_id(weapon_id, recipe)
	var thrower: Dictionary = ProjectileWorld.thrower_from_actor(actor, Vector2(command.aim_yaw, command.aim_pitch))
	var launch: Variant = projectile_world.call("spawn_throw", event, thrower, random, source_id, actor_id, actor.get_rid())
	# What `CG_Missile` reads (`cg_ents.c:531/594/619`) and no more: the damage stays on the server.
	return [{"kind": "projectile_spawn", "actor_id": actor_id, "weapon_id": weapon_id, "hand": str(event.get("hand", "")), "query": {}, "victim_id": "", "damage": 0, "killed": false, "pellets": [], "launch": launch if launch is Dictionary else {},
		"shot_id": int(event.get("shot_id", 0)), "lit": bool(event.get("lit", false)),
		"fuseTimeMs": int(event.get("fuseTimeMs", -1)), "loop_sound_event": str(event.get("loop_sound_event", ""))}]


func _offset_for(recipe: Dictionary, spread: float) -> Vector2:
	var angle: float = random.randf()
	var vertical: float = random.randf_range(-1.0, 1.0)
	var horizontal: float = random.randf_range(-1.0, 1.0)
	return RegisteredBallistics.offset_for(recipe, spread, angle, vertical, horizontal)


## Read once a shot; a player this shot's own pellets killed is no longer a target.
func _target_for_collider(collider: Variant) -> Dictionary:
	if not is_instance_valid(collider):
		return {}
	if not _shot_targets_read:
		_read_targets()
	var candidate: Dictionary = _shot_targets.get(collider, {})
	if candidate.is_empty() or _shot_killed.has(str(candidate.get("id", ""))):
		return {}
	return candidate


func _begin_shot() -> void:
	_shot_targets.clear()
	_shot_killed.clear()
	_shot_targets_read = false


func _read_targets() -> void:
	_shot_targets_read = true
	if not target_provider.is_valid():
		return
	for candidate: Dictionary in target_provider.call():
		var body: Variant = candidate.get("body")
		if body != null and is_instance_valid(body) and bool(candidate.get("alive", true)):
			_shot_targets[body] = candidate


func _note_killed(victim: Dictionary, damage_result: Dictionary) -> void:
	if bool(damage_result.get("killed", false)):
		_shot_killed[str(victim.get("id", ""))] = true


func _is_killed_body(collider: Variant) -> bool:
	if _shot_killed.is_empty() or not is_instance_valid(collider):
		return false
	if not _shot_targets_read:
		_read_targets()
	var candidate: Dictionary = _shot_targets.get(collider, {})
	return not candidate.is_empty() and _shot_killed.has(str(candidate.get("id", "")))


## As the source's trace passes a body whose contents player_die has cleared.
func _past_the_dead(hit: Dictionary, end: Vector3) -> Dictionary:
	var excluded: Array[RID] = [actor.get_rid()]
	var world: World3D = actor.get_world_3d()
	var space: PhysicsDirectSpaceState3D = world.direct_space_state
	while _is_killed_body(hit.get("collider")) and excluded.size() <= _shot_killed.size():
		excluded.append((hit.collider as CollisionObject3D).get_rid())
		hit = space.intersect_ray(ShotWorld.ray(world, hit.position, end, SHOT_MASK, excluded))
	return hit


## The hit model's body part, or on past the body when it missed every part. Without a
## locator the box hit stands, with no location.
func _follow_into_body(hit: Dictionary, victim: Dictionary, muzzle: Vector3, end: Vector3, base: float, falloff: float, distance_legacy: float, pellet: bool) -> Dictionary:
	# The knockback `dir` is the line's `forward`, the same for every retrace (g_weapon.c:732/758/1097).
	var direction: Vector3 = (end - muzzle).normalized()
	if not hit_locator.is_valid():
		return {"victim": victim, "location": -1, "hit": hit, "base": base, "pellet": pellet, "distance_legacy": distance_legacy, "passed": [] as Array[String], "stopped": "", "direction": direction}
	var shooter_origin: Vector3 = actor.global_position + Vector3.UP * SourceSpace.ORIGIN_ABOVE_FEET_METRES
	var world: World3D = actor.get_world_3d()
	var exclude: Array[RID] = ShotWorld.exclude(world, [actor.get_rid()] as Array[RID])
	var trace: Dictionary = LocatedTrace.follow(hit, victim, muzzle, end, shooter_origin, base, falloff, pellet,
		world.direct_space_state, exclude, ShotWorld.mask(world, SHOT_MASK), Callable(self, "_target_for_collider"), hit_locator)
	trace["direction"] = direction
	return trace


## `Bullet_Fire`'s ten-segment walk (g_weapon.c:636-830) from the line `first` already cast.
## A live player, a corpse, a face without a material or a miss ends it; a breakable it just
## destroyed does not (`if(shootthru)` at :826 is unconditional).
func _walk_segments(first: Dictionary, weapon_id: String, base: float, falloff: float, shotgun: bool) -> Dictionary:
	var segment: Dictionary = first
	# The source's single `damage`, before this segment's Modify_BulletDamage.
	var carried: float = base
	# A pellet stays one across a wall, not after passing through a body (g_weapon.c:1010).
	var pellet: bool = shotgun
	var victim: Dictionary = {}
	var damage_result: Dictionary = {}
	var trace: Dictionary = {}
	var crossings: Array[Dictionary] = []
	var continuations: Array[Dictionary] = []
	for _index: int in PenetrationRules.MAX_SEGMENTS:
		var hit: Dictionary = segment.get("hit", {})
		if hit.is_empty() or _stops_on_corpse(hit):
			break
		var distance_legacy: float = float(segment.get("distance_legacy", 0.0))
		# `damage = Modify_BulletDamage(damage, ...)` (:668), handed to the shoot-through (:825).
		var landed: float = _landed_damage(carried, falloff, distance_legacy, pellet)
		_shoot_missile(hit, carried, falloff, distance_legacy, pellet)
		_damage_map_entity(hit, landed, weapon_id)
		victim = _target_for_collider(hit.get("collider"))
		if not victim.is_empty():
			trace = _follow_into_body(hit, victim, segment.origin, segment.end, carried, falloff, distance_legacy, pellet)
			victim = trace.victim
			if not victim.is_empty():
				damage_result = _damage(victim, carried, falloff, distance_legacy, "shot", trace)
				_note_killed(victim, damage_result)
				break
			# Through the body into a wall (`goto wall`, :733/768), with what the retraces left.
			if str(trace.get("stopped", "")) != "wall":
				break
			hit = trace.get("hit", {}) as Dictionary
			if hit.is_empty() or _stops_on_corpse(hit):
				break
			landed = float(trace.get("carried", landed))
			pellet = false
		var crossing: Dictionary = _cross_wall(hit, segment.origin as Vector3, landed, pellet)
		if crossing.is_empty():
			break
		crossings.append(crossing)
		carried = float(crossing.damage)
		segment = _continuation(crossing.exit, segment.end)
		continuations.append(segment)
	return {"victim": victim, "damage_result": damage_result, "trace": trace,
		"penetrations": crossings, "continuations": continuations}


## Published so an observer marks the far face too; left off when nothing was crossed.
static func _merge_crossings(result: Dictionary, walk: Dictionary) -> void:
	var crossings: Array = walk.get("penetrations", []) as Array
	if crossings.is_empty():
		return
	result["penetrations"] = crossings
	result["continuations"] = walk.get("continuations", [])


## One `BG_ShootThruWall` call (g_weapon.c:825, :1123); a pellet asks with `DAM_FACTOR` and
## is given the answer back undivided (:1119-1125). Empty when the bullet stops.
func _cross_wall(hit: Dictionary, muzzle: Vector3, damage: float, pellet: bool) -> Dictionary:
	if damage <= 0.0 or actor == null:
		return {}
	var flags: int = _surface_flags_at(hit)
	if flags == 0:
		return {}
	var probe: float = damage * PELLET_DAM_FACTOR if pellet else damage
	# BG_ShootThruWall's probes are MASK_SHOT (bg_misc.c:3177-3202) and Bullet_Fire's
	# exit-face trace MASK_SOLID|CONTENTS_BODY (g_weapon.c:807): none sees a clip brush.
	var world: World3D = actor.get_world_3d()
	var crossing: Dictionary = Penetration.resolve(world.direct_space_state,
		hit.position, muzzle, flags, probe, ShotWorld.mask(world, SHOT_MASK), ShotWorld.exclude(world, [actor.get_rid()] as Array[RID]))
	if not bool(crossing.get("penetrated", false)):
		return {}
	if pellet:
		crossing["damage"] = float(crossing.damage) / PELLET_DAM_FACTOR
	return crossing


## 0 means no material, so the bullet stops, as `prefixInfo`'s trailing flag-0 row never matches.
func _surface_flags_at(hit: Dictionary) -> int:
	if surface_flags.is_valid():
		return int(surface_flags.call(hit))
	if hit.has("surface_flags"):
		return int(hit["surface_flags"])
	if projectile_world != null and "surface_flags_provider" in projectile_world:
		var provider: Callable = projectile_world.get("surface_flags_provider")
		if provider.is_valid():
			return int(provider.call(hit))
	return 0


## A body in the queue has no client and cannot be hurt, so the bullet is absorbed at
## `wall:` (g_client.c:862/873, g_weapon.c:735).
static func _stops_on_corpse(hit: Dictionary) -> bool:
	var collider: Variant = hit.get("collider")
	if not collider is CollisionObject3D or not is_instance_valid(collider):
		return false
	return ((collider as CollisionObject3D).collision_layer & CollisionLayers.CORPSE_LAYER) != 0


## `goto pistolfire` from the far side of the wall. The host's own query draws it when it
## has one, so a boxed or lag-compensated line stays that host's.
func _continuation(muzzle: Vector3, end: Vector3) -> Dictionary:
	if shot_query != null and shot_query.has_method("cast_continuation"):
		return shot_query.cast_continuation(actor, muzzle, end)
	var world: World3D = actor.get_world_3d()
	var hit: Dictionary = world.direct_space_state.intersect_ray(ShotWorld.ray(world, muzzle, end, SHOT_MASK, [actor.get_rid()] as Array[RID]))
	return {"origin": muzzle, "end": end, "hit": hit,
		"distance_legacy": (actor.global_position + Vector3.UP * SourceSpace.ORIGIN_ABOVE_FEET_METRES).distance_to(hit.get("position", end)) * SourceSpace.UNITS_PER_METRE}


static func _merge_trace(result: Dictionary, trace: Dictionary) -> void:
	if trace.is_empty():
		result["location"] = -1
		return
	result["location"] = int(trace.get("location", -1))
	result["passed_ids"] = trace.get("passed", [])
	var last_hit: Dictionary = trace.get("hit", {})
	if last_hit.has("position"):
		result["impact_position"] = last_hit.position
		if last_hit.get("normal") is Vector3:
			result["impact_normal"] = last_hit.normal
	for entry: Dictionary in result.get("pellets", []):
		entry["location"] = int(trace.get("location", -1))


## `facts` is the located trace; a callback of six arguments is called without it.
func _damage(victim: Dictionary, base: float, falloff: float, distance: float, kind: String, facts: Dictionary = {}) -> Dictionary:
	if not damage_callback.is_valid():
		return {}
	if facts.is_empty() or damage_callback.get_argument_count() < 7:
		return damage_callback.call(str(victim.get("id", "")), base, falloff, distance, kind, actor_id)
	return damage_callback.call(str(victim.get("id", "")), base, falloff, distance, kind, actor_id, facts)


func _result(event: Dictionary, query: Dictionary, victim: Dictionary, damage_result: Dictionary, pellet: int, pellet_count: int) -> Dictionary:
	return {"kind": str(event.get("kind", "")), "actor_id": actor_id, "weapon_id": str(event.get("weapon_id", "")), "hand": str(event.get("hand", "")), "query": query, "victim_id": str(victim.get("id", "")), "damage": int(damage_result.get("damage", 0)), "killed": bool(damage_result.get("killed", false)), "pellet": pellet, "pellet_count": pellet_count, "pellets": [{"pellet": pellet, "victim_id": str(victim.get("id", "")), "damage": int(damage_result.get("damage", 0))}]}
