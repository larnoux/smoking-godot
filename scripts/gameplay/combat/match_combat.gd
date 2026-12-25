# SPDX-License-Identifier: GPL-2.0-or-later
# Moved out of scripts/gameplay/match/match_session.gd (CORE-STRUCT-001 S08b),
# whose notice travels with it:
# Reuses source-derived local-match/BOT orchestration: pinned SG v1.1
# 633725a6276cf2ab1be878d37fde0c953e79668a g_combat.c, g_active.c,
# g_main.c, g_weapon.c and bg_misc.c; existing domain/adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version2 or later, WITHOUT ANY WARRANTY.
extends RefCounted
## The authoritative damage, hit and death dispatch of a match.

const Match = preload("res://scripts/domain/match/match_state.gd")
const Arena = preload("res://scripts/gameplay/contracts/arena.gd")
const ArsenalCombat = preload("res://scripts/gameplay/loadouts/arsenal_combat.gd")
const WeaponTraits = preload("res://scripts/domain/weapons/weapon_traits.gd")
const ShotBoxHeadRoom = preload("res://scripts/adapters/combat/shot_box_head_room.gd")
const DamageModel = preload("res://scripts/domain/damage/damage_model.gd")
const DamageRequest = preload("res://scripts/domain/damage/damage_request.gd")
const DamageResult = preload("res://scripts/domain/damage/damage_result.gd")
const DamageSettingsLoader = preload("res://scripts/adapters/combat/damage_settings_loader.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const DeathRecord = preload("res://scripts/domain/death/death_record.gd")
const DeathAnimRule = preload("res://scripts/domain/death/death_anim_rule.gd")
const Ballistics = preload("res://scripts/domain/weapons/remington_ballistics.gd")
const ShotQuery = preload("res://scripts/adapters/aim/actor_shot_query.gd")
const Penetration = preload("res://scripts/adapters/weapons/penetration_query.gd")
const MissileWorldShapes = preload("res://scripts/adapters/weapons/missile_world_shapes.gd")
const ShotWorld = preload("res://scripts/adapters/weapons/shot_world.gd")
const PenetrationRules = preload("res://scripts/domain/weapons/surface_penetration.gd")
const LocatedTrace = preload("res://scripts/adapters/combat/located_trace.gd")

## Benchmarks and scripted tours only; world-limit kills are not damage and still apply.
var damage_enabled: bool = true
var damage_profile: int = DamageSettingsLoader.shared().profile
## config/damage.cfg `[fall] damage`: the original's DF_NO_FALLING, inverted.
var fall_damage: bool = DamageSettingsLoader.shared().fall_damage
## Bot Practice: a bot's hits on a human do nothing; the human's still land.
var harmless_bots: bool = false

## Null in a local match. Wraps only a firearm's shot, as G_DoTimeShiftFor / G_UndoTimeShiftFor do.
var shot_rewind: Object = null
## MAXS_Z_BBOX_UPDATE boxes, tipped with a lean.
var shot_boxes: RefCounted = ShotBoxHeadRoom.new()
const TRACED_EVENTS: PackedStringArray = ["shot", "melee", "projectile_spawn"]
var _combats: Dictionary = {}

var participants: Dictionary
var actors: Dictionary
var brains: Dictionary
var driven: Dictionary
## Victim id -> {shooter id -> match clock ms of the shooter's last hurt}.
var _recent_attackers: Dictionary
var _query: RefCounted
var combat_event: Signal
var counters: Dictionary = {}
var match_state: Match = null
var _ids: Array[String] = []
var arena: Arena = null
var _recipes: Array[Dictionary] = []
var _weapon_traits: WeaponTraits = WeaponTraits.new()
var bodies: RefCounted = null
var corpses: Node3D = null
var projectiles: Node3D = null
var economy: RefCounted = null
var _aim_runtime: RefCounted = null
var _settle_death: Callable
var _friendly_fire_lands: Callable
var _acts_as_human: Callable
var _simulation_open: Callable
var _finish_if_needed: Callable


func _init(
		participant_table: Dictionary, actor_table: Dictionary, brain_table: Dictionary,
		driven_table: Dictionary, recent_attackers: Dictionary, shot_query: RefCounted,
		event_signal: Signal,
		settle_death: Callable, friendly_fire_lands: Callable, acts_as_human: Callable,
		simulation_open: Callable, finish_if_needed: Callable) -> void:
	participants = participant_table
	actors = actor_table
	brains = brain_table
	driven = driven_table
	_recent_attackers = recent_attackers
	_query = shot_query
	combat_event = event_signal
	_settle_death = settle_death
	_friendly_fire_lands = friendly_fire_lands
	_acts_as_human = acts_as_human
	_simulation_open = simulation_open
	_finish_if_needed = finish_if_needed


func bind_match(match: Match, roster_ids: Array[String], arena_definition: RefCounted, recipes: Array[Dictionary]) -> void:
	match_state = match
	_ids = roster_ids
	arena = arena_definition
	wire_missile_world()
	_recipes = recipes
	_weapon_traits = WeaponTraits.from_recipes(recipes) as WeaponTraits


func bind_bodies(value: RefCounted) -> void:
	bodies = value


func bind_corpses(value: Node3D) -> void:
	corpses = value


func bind_projectiles(value: Node3D) -> void:
	projectiles = value
	wire_missile_world()


func bind_economy(value: RefCounted) -> void:
	economy = value


## Only arsenals made after this call get it.
func bind_aim_runtime(value: RefCounted) -> void:
	_aim_runtime = value


func bind_shot_rewind(value: Object) -> void:
	shot_rewind = value


## Once, after the world is in the tree and bound.
func wire_projectiles() -> void:
	projectiles.configure_target_registry(Callable(self, "combat_targets"), Callable(self, "apply_projectile_damage"))
	projectiles.configure_map_entities(Callable(self, "map_entity_targets"), Callable(self, "damage_map_entity_at"))
	projectiles.surface_flags_provider = Callable(self, "projectile_surface_flags")


## The missiles' world drops clip and ladder brushes: MASK_SHOT and MASK_SOLID omit PLAYERCLIP.
func wire_missile_world() -> void:
	if arena == null or projectiles == null or not projectiles.has_method("configure_world_shapes"):
		return
	if not is_instance_valid(arena.geometry):
		return
	var world_body: StaticBody3D = MissileWorldShapes.world_body_of(arena.geometry)
	if world_body != null:
		projectiles.call("configure_world_shapes", world_body)


## In roster order, after `bind_match`. The arsenal shares the seat's random stream, not a copy.
func add_arsenal(id: String) -> RefCounted:
	var combat := ArsenalCombat.new(id, actors[id], participants[id].rng, _query, Callable(self, "combat_targets"), Callable(self, "apply_combat_damage"), projectiles)
	combat.set_recipes(_recipes)
	combat.set_authoritative_aim(_aim_runtime)
	combat.set_hit_locator(Callable(self, "locate_hit"))
	combat.set_map_damage(Callable(self, "damage_map_entity"))
	# What `BG_ShootThruWall` reads off `tr.surfaceFlags` (g_weapon.c:825).
	combat.set_surface_flags(Callable(self, "projectile_surface_flags"))
	_combats[id] = combat
	return combat


## `FireWeapon`'s Duel block (`g_weapon.c:1954-1968`): 0.8 spread, the Peacemaker 0.9 damage instead.
## `config/spread.cfg` may still name a profile outright.
func apply_gametype(gametype: int) -> void:
	for combat: Variant in _combats.values():
		(combat as RefCounted).call("set_gametype", gametype)


## G_HitModelCheck against the server pose, from where the line enters the lean-tipped box.
func locate_hit(victim_id: String, body: Variant, muzzle: Vector3, entry: Vector3) -> int:
	var box_entry: Variant = shot_boxes.leaning_entry(body as Object, muzzle, entry)
	if box_entry == null:
		return -1
	return bodies.locate(victim_id, body as CharacterBody3D, muzzle, box_entry as Vector3)


func target_entry(id: String) -> Dictionary:
	var actor: CharacterBody3D = actors[id]
	return {"id": id, "body": actor, "target": participants[id].target, "alive": participants[id].target.is_alive()}


func target_for_body(collider: Variant) -> Dictionary:
	for id: String in _ids:
		if match_state.alive[id] and actors[id] == collider:
			return target_entry(id)
	return {}


## Teammates stay: `g_friendlyFire` registers as "1" in Smokin' Guns (`g_main.c:267`).
func combat_targets() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for id: String in _ids:
		if not match_state.alive[id]: continue
		var actor: CharacterBody3D = actors[id]
		result.append({"id": id, "body": actor, "target": participants[id].target, "alive": participants[id].target.is_alive(), "bounds_min": (actor.global_position + Vector3(-0.45, 0.0, -0.45)) * 32.0, "bounds_max": (actor.global_position + Vector3(0.45, 1.75, 0.45)) * 32.0})
	return result


## So a sky (SURF_NOIMPACT) touch is neither an impact nor a bounce (g_missile.c:899-921).
func projectile_surface_flags(hit: Dictionary) -> int:
	if not is_instance_valid(arena.interactions) or not arena.interactions.has_method("surface_flags_at"):
		return 0
	return int(arena.interactions.call("surface_flags_at", hit))


func damage_map_entity(shooter_id: String, hit: Dictionary, amount: float, weapon_class: String) -> void:
	if arena == null or not actors.has(shooter_id) or not is_instance_valid(arena.interactions):
		return
	if not arena.interactions.has_method("resolve_map_bullet"):
		return
	arena.interactions.resolve_map_bullet(actors[shooter_id], hit, amount, weapon_class)


func map_entity_targets() -> Array[Dictionary]:
	if arena == null or not is_instance_valid(arena.interactions) or not arena.interactions.has_method("blast_targets"):
		return []
	return arena.interactions.blast_targets()


## The weapon class is resolved here: a breakable that names a `weapon` asks about the item
## class (`weapon_dynamite`, g_combat.c:1606-1610), and the projectile adapter knows no inventories.
func damage_map_entity_at(id: String, amount: float, weapon_id: String, point_source: Vector3) -> void:
	if arena == null or not is_instance_valid(arena.interactions) or not arena.interactions.has_method("resolve_map_blast"):
		return
	arena.interactions.resolve_map_blast(id, amount, ArsenalCombat.weapon_class_for(weapon_id, _weapon_traits), point_source)


## Surface flags for the observer's mark (cg_weapons.c:3685-3694). A corpse hit is marked
## `corpse`: a source mark clips against world surfaces alone (cg_marks.c:201).
func note_surface(query: Dictionary) -> void:
	var hit: Variant = query.get("hit")
	if not hit is Dictionary or (hit as Dictionary).is_empty():
		return
	if stops_on_corpse(hit as Dictionary):
		(hit as Dictionary)["corpse"] = true
		return
	if not is_instance_valid(arena.interactions) or not arena.interactions.has_method("surface_flags_at"):
		return
	var flags: int = int(arena.interactions.call("surface_flags_at", hit))
	if flags != 0:
		(hit as Dictionary)["surface_flags"] = flags


## `facts` is a located shot's trace (located_trace.gd), empty for every other harm.
func apply_combat_damage(victim_id: String, base: float, falloff: float, distance: float, kind: String, shooter_id: String, facts: Dictionary = {}) -> Dictionary:
	if not _simulation_open.call() or match_state.phase != "playing" or not participants.has(victim_id) or not match_state.alive.get(victim_id, false):
		return {"damage": 0, "killed": false, "health": 0}
	if not damage_enabled or (harmless_bots and brains.has(shooter_id) and not driven.has(shooter_id) and _acts_as_human.call(victim_id)):
		return {"damage": 0, "killed": false, "health": int(participants[victim_id].target.health)}
	# `G_Damage`'s friendly-fire gate (`g_combat.c:1694-1706`). The current health, not 0:
	# the source returns before touching `health`, and a zero would read as death.
	if not _friendly_fire_lands.call(victim_id, shooter_id):
		return {"damage": 0, "killed": false, "health": int(participants[victim_id].target.health)}
	var target: RefCounted = participants[victim_id].target
	var armor: int = economy.armor_of(victim_id) if economy != null else 0
	var request: DamageRequest = damage_request(victim_id, base, falloff, distance, kind, shooter_id, facts)
	if kind == "melee" and shooter_id != victim_id:
		bodies.note_stab_by(shooter_id)
	var health_before: int = int(target.health)
	var resolved: DamageResult = DamageModel.resolve(request, health_before, armor, damage_profile)
	if request.means == DamageRequest.MEANS_BULLET or request.means == DamageRequest.MEANS_PELLET or request.means == DamageRequest.MEANS_MELEE:
		bodies.note_client_hit(victim_id, request.location, health_before, resolved.take)
	if economy != null and resolved.armor_after != armor:
		economy.set_armor(victim_id, resolved.armor_after)
	var result: Dictionary = target.apply_resolved(resolved)
	if resolved.boiler_plate:
		result["armor_absorbed"] = true
	if resolved.located:
		result["location"] = resolved.location
	bodies.note_hit(victim_id, resolved.located, resolved.knock, resolved.location, resolved.direction,
		resolved.dynamite_explodes, _knock_direction(victim_id, kind, facts), resolved.knockback_speed,
		resolved.knockback_time_ms)
	# The leg hit's speed cut (g_combat.c:1360) is omitted: the next command overwrites it (g_active.c:1437).
	if resolved.dynamite_explodes:
		_instant_explode(resolved.explode_point, shooter_id)
	if int(result.get("damage", 0)) > 0:
		counters.hits += 1
		# Being shot is the only cue a bot has that something is behind it.
		if shooter_id != victim_id and participants.has(shooter_id):
			if not _recent_attackers.has(victim_id):
				_recent_attackers[victim_id] = {}
			(_recent_attackers[victim_id] as Dictionary)[shooter_id] = match_state.elapsed_ms
	if bool(result.get("killed", false)):
		_settle_death.call(victim_id, shooter_id, {"cause": _death_cause(kind), "weapon_id": death_weapon(kind, request),
			"location": resolved.location if resolved.located else -1,
			"direction": DeathAnimRule.record_direction(resolved.direction) if resolved.located else DeathRecord.DIRECTION_NONE})
	return result


## G_Damage's `dir`, unnormalised (g_combat.c:1634); a blast adds 24 units up (g_combat.c:2214-2217).
## Zero for DAMAGE_NO_KNOCKBACK.
func _knock_direction(victim_id: String, kind: String, facts: Dictionary) -> Vector3:
	if facts.get("direction") is Vector3:
		return facts.direction
	if kind == "splash" and facts.get("blast_origin") is Vector3 and actors.has(victim_id):
		var victim: CharacterBody3D = actors[victim_id]
		var centre: Vector3 = victim.global_position + Vector3.UP * SourceSpace.ORIGIN_ABOVE_FEET_METRES
		var away: Vector3 = centre - (facts.blast_origin as Vector3)
		away.y += SourceSpace.ORIGIN_ABOVE_FEET_METRES
		return away
	return Vector3.ZERO


static func _death_cause(kind: String) -> int:
	match kind:
		"shot":
			return DeathRecord.CAUSE_SHOT
		"melee":
			return DeathRecord.CAUSE_MELEE
		"projectile":
			return DeathRecord.CAUSE_PROJECTILE
		"splash", "fire":
			return DeathRecord.CAUSE_HURT
		"drown":
			return DeathRecord.CAUSE_DROWN
		"fall":
			return DeathRecord.CAUSE_FALL
	return DeathRecord.CAUSE_WORLD


## A throw's weapon is the missile's MOD (g_missile.c).
static func death_weapon(kind: String, request: DamageRequest) -> String:
	match kind:
		"shot", "melee":
			return request.weapon_id
		"projectile":
			return request.mod_weapon()
		"splash":
			return "wp_dynamite"
		"fire":
			return "wp_molotov"
	return ""


func damage_request(victim_id: String, base: float, falloff: float, distance: float, kind: String, shooter_id: String, facts: Dictionary) -> DamageRequest:
	var request := DamageRequest.new()
	var shot: bool = kind == "shot"
	match kind:
		"shot":
			request.means = DamageRequest.MEANS_PELLET if bool(facts.get("pellet", false)) else DamageRequest.MEANS_BULLET
		"melee":
			request.means = DamageRequest.MEANS_MELEE
		"projectile":
			request.means = DamageRequest.MEANS_PROJECTILE
		"splash", "fire":
			request.means = DamageRequest.MEANS_RADIUS
		_:
			request.means = DamageRequest.MEANS_WORLD
	request.weapon_id = held_source_id(shooter_id)
	# The model reads it for the knockback cap (g_combat.c:1650).
	if kind == "splash":
		request.mod_weapon_id = "wp_dynamite"
	elif kind == "projectile" and facts.has("missile_weapon_id"):
		request.mod_weapon_id = str(facts.missile_weapon_id)
	request.falloff_range = falloff
	request.base_damage = base
	request.distance = distance
	if shot and facts.has("base"):
		var retraced: bool = not (facts.get("passed", []) as Array).is_empty()
		if damage_profile == DamageModel.PROFILE_SOURCE:
			# The retrace has already compounded the falloff up to its last line.
			request.base_damage = float(facts.base)
			request.distance = float(facts.distance_legacy)
		elif retraced:
			request.distance = float(facts.distance_legacy)
	elif kind == "splash":
		# G_RadiusDamage passes `(int)points` (g_combat.c:2218).
		request.base_damage = float(int(base))
	request.location = int(facts.get("location", -1)) if shot else -1
	# A located shot's own part overrides it in the model (g_weapon.c:749, before G_Damage).
	request.victim_last_part = bodies.last_hurt_part(victim_id)
	var victim: CharacterBody3D = actors[victim_id]
	request.victim_origin = SourceSpace.actor_origin(victim.global_position)
	request.victim_view_yaw = SourceSpace.yaw(victim.get_aim().x)
	var hit: Dictionary = facts.get("hit", {})
	request.hit_point = SourceSpace.point(hit.position) if hit.has("position") else request.victim_origin
	var loadout: RefCounted = participants[victim_id].loadout
	request.victim_holds_dynamite = loadout != null and str(loadout.selected_weapon) == "dynamite"
	request.has_direction = kind != "fire" and request.means != DamageRequest.MEANS_WORLD
	request.self_inflicted = shooter_id == victim_id
	return request


## `attacker->client->ps.weapon`; empty for no attacker.
func held_source_id(id: String) -> String:
	if not participants.has(id):
		return ""
	var loadout: RefCounted = participants[id].loadout
	if loadout == null:
		return "wp_rem58"
	return _weapon_traits.source_id(str(loadout.selected_weapon))


## G_InstantExplode (g_missile.c:141). The direct damage roll is drawn and meets nobody.
func _instant_explode(source_point: Vector3, shooter_id: String) -> void:
	if not is_instance_valid(projectiles):
		return
	var rng: RandomNumberGenerator = participants[shooter_id].rng if participants.has(shooter_id) else RandomNumberGenerator.new()
	rng.randi()
	var splash: int = 600 + int(rng.randi() % 200)
	var radius: int = 200 + int(rng.randi() % 50)
	projectiles.explode_at(SourceSpace.godot_point(source_point), shooter_id, float(splash), float(radius))


## Published as a `hurt`: a projectile lands long after its throw.
func apply_projectile_damage(victim_id: String, base: float, falloff: float, distance: float, kind: String, shooter_id: String, missile_weapon_id: String = "", impact: Dictionary = {}) -> Dictionary:
	var facts: Dictionary = impact.duplicate()
	if not missile_weapon_id.is_empty():
		facts["missile_weapon_id"] = missile_weapon_id
	var result: Dictionary = apply_combat_damage(victim_id, base, falloff, distance, kind, shooter_id, facts)
	_publish_hurt(victim_id, shooter_id, kind, result)
	return result


## MOD_FALLING, no attacker (g_active.c:944-981, g_combat.c:780-782). The caller checks `fall_damage`.
func apply_fall_damage(victim_id: String, damage: int) -> Dictionary:
	var result: Dictionary = apply_combat_damage(victim_id, float(damage), 0.0, 0.0, "fall", "")
	_publish_hurt(victim_id, "", "fall", result)
	return result


func _publish_hurt(victim_id: String, attacker_id: String, kind: String, result: Dictionary) -> void:
	if int(result.get("damage", 0)) > 0:
		combat_event.emit({"kind": "hurt", "victim_id": victim_id, "actor_id": attacker_id, "damage_kind": kind,
			"damage": int(result.damage), "killed": bool(result.get("killed", false)), "health": victim_health(victim_id),
			"position": actors[victim_id].global_position, "time_ms": match_state.elapsed_ms})


## As EV_PAIN carries player->health (P_DamageFeedback), for the pain voice.
func victim_health(victim_id: String) -> int:
	if victim_id.is_empty() or not participants.has(victim_id):
		return 0
	return int(participants[victim_id].target.health)


## Called before the aim is published.
func resolve_weapon_event(id: String, combat: RefCounted, event: Dictionary, resolved_event: Dictionary, command: RefCounted, firearm_shot: bool) -> Array[Dictionary]:
	var rewound: bool = shot_rewind != null and firearm_shot and bool(shot_rewind.call("begin_shot", id))
	var traced: bool = str(event.get("kind", "")) in TRACED_EVENTS
	if traced:
		shot_boxes.begin(actors.values())
	FrameProfiler.begin(&"combat/resolve")
	var results: Array[Dictionary] = combat.resolve_event(resolved_event, command)
	FrameProfiler.end(&"combat/resolve")
	if traced:
		shot_boxes.end()
	if rewound:
		shot_rewind.call("end_shot")
	return results


## Called after the aim is published and before the Gatling's notice.
func record_weapon_results(id: String, event: Dictionary, results: Array[Dictionary], firearm_shot: bool, wire_sequence: int) -> void:
	# Only under `--shot-debug`: the shooter's client draws where the bodies were tested.
	var rewind_debug: Dictionary = shot_rewind.call("debug_record") if firearm_shot and shot_rewind != null and shot_rewind.has_method("debug_record") else {}
	FrameProfiler.begin(&"combat/record")
	for result: Dictionary in results:
		_record_arsenal_result(id, event, result, rewind_debug, wire_sequence)
	FrameProfiler.end(&"combat/record")


## The client pairs its predicted line by `command_sequence`, not arrival: a refused pull shifts nothing.
func _record_arsenal_result(actor_id: String, event: Dictionary, result: Dictionary, rewind: Dictionary = {}, command_sequence: int = -1) -> void:
	if str(result.get("kind", "")) == "shot": counters.shots += 1
	FrameProfiler.begin(&"combat/record_copy")
	var record := result.duplicate(true)
	record["kind"] = str(result.get("kind", event.get("kind", "weapon")))
	record["actor_id"] = actor_id
	record["command_sequence"] = command_sequence
	if not rewind.is_empty():
		record["rewind"] = rewind
	for field: String in ["hand", "instance_id", "dual_wield", "normal_fire"]:
		if event.has(field): record[field] = event[field]
	record["time_ms"] = match_state.elapsed_ms
	if record.has("victim_id"):
		record["health"] = victim_health(str(record["victim_id"]))
	note_surface(record.get("query", {}) as Dictionary)
	for continuation: Variant in record.get("continuations", []):
		if continuation is Dictionary:
			note_surface(continuation as Dictionary)
	FrameProfiler.end(&"combat/record_copy")
	FrameProfiler.begin(&"combat/record_emit")
	combat_event.emit(record)
	FrameProfiler.end(&"combat/record_emit")


## `hurt_touch` has no attacker (g_trigger.c:415-441). `actor_index` indexes `living_ids`.
func apply_map_hurt(touches: Array, living_ids: Array[String]) -> void:
	for touch: Dictionary in touches:
		var index: int = int(touch.get("actor_index", -1))
		if index < 0 or index >= living_ids.size():
			continue
		var id: String = living_ids[index]
		if not match_state.alive.get(id, false):
			continue
		apply_combat_damage(id, float(int(touch.get("damage", 0))), 0.0, 0.0, "world", id)


## DAMAGE_NO_ARMOR for MOD_WATER: the absorber here reads only "shot" damage.
func drowning_kills(event: Dictionary, id: String) -> bool:
	var result: Dictionary = apply_combat_damage(
		id, float(int(event.get("damage", 0))), 0.0, 0.0, "drown", id
	)
	return bool(result.get("killed", false))


func fire_shot(id: String, command: RefCounted, alternate: bool) -> Dictionary:
	if not match_state.alive[id] or match_state.phase != "playing":
		return {}
	var state: RefCounted = participants[id]
	var spread: float = Ballistics.spread_for(command.move != Vector2.ZERO, command.crouch_held, alternate)
	var offset: Vector2 = Ballistics.offset_for(spread, state.rng.randf(), state.rng.randf_range(-1.0, 1.0), state.rng.randf_range(-1.0, 1.0))
	shot_boxes.begin(actors.values())
	var query: Dictionary = _query.cast_from_actor(actors[id], Vector2(command.aim_yaw, command.aim_pitch), offset)
	var record: Dictionary = resolve_shot(id, query)
	shot_boxes.end()
	return record


func resolve_shot(shooter_id: String, query: Dictionary) -> Dictionary:
	if not _simulation_open.call() or match_state.phase != "playing" or not participants.has(shooter_id) or not match_state.alive[shooter_id]:
		return {}
	var shooter: CharacterBody3D = actors[shooter_id]
	var victim_id: String = ""
	var result: Dictionary = {"damage": 0, "killed": false}
	# Bullet_Fire walks the shot through up to ten segments, crossing what BG_ShootThruWall
	# allows. A hit client ends the bullet: shoot-through is only on the non-client branch.
	var segment: Dictionary = query
	var damage: float = 23.0
	var crossings: Array[Dictionary] = []
	var continuations: Array[Dictionary] = []
	var first_trace: Dictionary = {}
	# The caller cast the query's own line; its retraces and continuations meet the box here.
	shot_boxes.begin(actors.values())
	var corpse_hit: Dictionary = {}
	for index: int in range(PenetrationRules.MAX_SEGMENTS):
		var hit: Dictionary = segment.get("hit", {})
		# CONTENTS_CORPSE: MASK_SHOT meets it but it has no client, so the bullet reaches
		# `wall:` (g_weapon.c:735) and is absorbed; a body is nothing ShootThruWall crosses.
		if stops_on_corpse(hit):
			corpse_hit = hit
			break
		victim_id = ""
		for id: String in _ids:
			if id != shooter_id and match_state.alive[id] and hit.get("collider") == actors[id]:
				victim_id = id
				break
		if is_instance_valid(arena.interactions):
			var map_query: Dictionary = segment.duplicate()
			map_query["base_damage"] = damage
			arena.interactions.resolve_map_shot(shooter, map_query)
		if not victim_id.is_empty():
			var trace: Dictionary = LocatedTrace.follow(hit, target_entry(victim_id), segment.origin, segment.end,
				shooter.global_position + Vector3.UP * (SourceSpace.ORIGIN_ABOVE_FEET_UNITS / SourceSpace.UNITS_PER_METRE), damage, 600.0, false,
				shooter.get_world_3d().direct_space_state, ShotWorld.exclude(shooter.get_world_3d(), [shooter.get_rid()] as Array[RID]), ShotWorld.mask(shooter.get_world_3d(), ShotQuery.SHOT_MASK),
				Callable(self, "target_for_body"), Callable(self, "locate_hit"))
			# Bullet_Fire's `forward`, which this seam's segment is drawn along.
			trace["direction"] = ((segment.end as Vector3) - (segment.origin as Vector3)).normalized()
			if index == 0:
				first_trace = trace
			var struck: Dictionary = trace.victim
			victim_id = str(struck.get("id", ""))
			if not victim_id.is_empty():
				result = apply_combat_damage(victim_id, damage, 600.0, float(segment.distance_legacy), "shot", shooter_id, trace)
				result["location"] = int(trace.location)
				break
			# Through the body into a wall (`goto wall`, g_weapon.c:733/768): BG_ShootThruWall
			# gets the damage the retraces left (g_weapon.c:792), not the shot's full damage.
			if str(trace.stopped) != "wall":
				break
			hit = trace.hit
			damage = float(trace.carried)
			if stops_on_corpse(hit):
				corpse_hit = hit
				break
		if hit.is_empty() or not is_instance_valid(arena.interactions) or not arena.interactions.has_method("surface_flags_at"):
			break
		var crossing: Dictionary = Penetration.resolve(shooter.get_world_3d().direct_space_state, hit.position, segment.origin, int(arena.interactions.call("surface_flags_at", hit)), damage, ShotWorld.mask(shooter.get_world_3d(), ShotQuery.SHOT_MASK), ShotWorld.exclude(shooter.get_world_3d(), [shooter.get_rid()] as Array[RID]))
		if not bool(crossing.get("penetrated", false)):
			break
		crossings.append(crossing)
		damage = float(crossing.damage)
		segment = _query.cast_continuation(shooter, crossing.exit, segment.end)
		continuations.append(segment)
	shot_boxes.end()
	counters.shots += 1
	var record: Dictionary = {"kind": "shot", "actor_id": shooter_id, "victim_id": victim_id, "location": int(result.get("location", -1)), "damage": result.damage, "killed": result.killed, "health": victim_health(victim_id), "time_ms": match_state.elapsed_ms, "query": query, "penetrations": crossings, "continuations": continuations}
	if not first_trace.is_empty():
		record["passed_ids"] = first_trace.get("passed", [])
		var last_hit: Dictionary = first_trace.get("hit", {})
		if last_hit.has("position"):
			record["impact_position"] = last_hit.position
			if last_hit.get("normal") is Vector3:
				record["impact_normal"] = last_hit.normal
	if not corpse_hit.is_empty():
		record["corpse_stop"] = true
		if corpse_hit.has("position"):
			record["impact_position"] = corpse_hit.position
			if corpse_hit.get("normal") is Vector3:
				record["impact_normal"] = corpse_hit.normal
	combat_event.emit(record)
	_finish_if_needed.call()
	return record


## A queued body stops the line and takes nothing: no damage, location or penetration
## (`takedamage = qfalse`, g_client.c:862/873; g_combat.c:1568).
func stops_on_corpse(hit: Dictionary) -> bool:
	return not hit.is_empty() and is_instance_valid(corpses) and corpses.is_corpse(hit.get("collider"))
