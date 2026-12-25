extends RefCounted
## Routes Evade and Retreat using only the bot's perception memory and visible hazards
## or those seen within HAZARD_MEMORY_MS. The selector decides whether to act.
const DirectorHost = preload("res://scripts/gameplay/contracts/director_host.gd")
const Arena = preload("res://scripts/gameplay/contracts/arena.gd")
const DevSwitches = preload("res://scripts/adapters/settings/dev_switches.gd")
const ReflexTriggers = preload("res://scripts/domain/ai/reflex_triggers.gd")
const EvadeFlee = preload("res://scripts/domain/ai/evade_flee.gd")
const Retreat = preload("res://scripts/domain/ai/behaviours/retreat_behaviour.gd")
const Temperament = preload("res://scripts/domain/ai/bot_temperament.gd")
const WeaponChoice = preload("res://scripts/domain/ai/bot_weapon_choice.gd")
const CoverCandidates = preload("res://scripts/adapters/maps/cover_candidates.gd")
const NearbyPoints = preload("res://scripts/adapters/maps/nearby_points.gd")
const CoverCells = preload("res://scripts/adapters/maps/cover_cells.gd")
const ThinkSpace = preload("res://scripts/gameplay/ai/think_space.gd")
const BotBrain = preload("res://scripts/gameplay/ai/bot_brain.gd")
const CollisionLayers = preload("res://scripts/domain/combat/collision_layers.gd")

const HAZARD_MEMORY_MS: int = 1500
## Beyond its radius: a hazard farther away cannot cover the bot or its next step, and is neither tested nor
## remembered.
const HAZARD_RANGE_EXTRA_M: float = 12.0
## A burning pool's damage box is +-30 source units; the bot's own body adds to it.
const FIRE_RADIUS_M: float = 30.0 / 32.0 + 0.5
## Beyond the blast plus its margin.
const FLEE_REACH_EXTRA_M: float = 8.0
const FLEE_RECOMPUTE_MS: int = 300
## Flat metres from the bot; a retreat prefers cover at least `COVER_MIN_M` away and takes nearer only when nothing
## far is left. The fine walk's default visit cap stops short of `COVER_MAX_M` on open ground; `COVER_VISIT_CAP` does not.
const COVER_FALLBACK_MIN_M: float = 3.0
const COVER_MIN_M: float = 8.0
const COVER_MAX_M: float = 20.0
const COVER_CELL_M: float = 2.5
const COVER_VISIT_CAP: int = 4000
const COVER_RETRY_MS: int = 2000
const SIGHT_MASK: int = CollisionLayers.SIGHT_MASK

## Cover candidates from the coarse cover graph, not the capped fine walk. `SMOKING_COVER_WALK=fine` turns it off at
## startup and no graph is built; a test or a benchmark may set it directly.
static var cover_walk_coarse: bool = DevSwitches.text(DevSwitches.COVER_WALK) != "fine"

var enabled: bool = true
## Counted, not timed.
var cover_searches: int = 0
var cover_rays: int = 0
var flee_searches: int = 0
var host: DirectorHost = null
var _bots: Dictionary = {}
## Built on the main thread at load and read-only afterwards.
var _cover_cells: CoverCells = null


class BotReflex:
	extends RefCounted
	var life: int = -1
	## key -> {kind, position, radius_m, fuse_left_ms, at_ms}: the hazards as the bot saw them.
	var seen: Dictionary = {}
	## {point, clear_path, at_ms}, or {}.
	var flee: Dictionary = {}
	var has_flee: bool = false
	var flee_at_ms: int = -1
	## {found, point, at_ms}, or {}.
	var cover: Dictionary = {}


## Returns `{goal}` when a reflex wants the route elsewhere, else `{}`. Call it after the observation has its
## sighting and before the route block.
func fill(director_host: DirectorHost, id: String, actor: CharacterBody3D, observation: RefCounted, brain: BotBrain) -> Dictionary:
	if not enabled or not observation.self_alive:
		return {}
	host = director_host
	var bot: BotReflex = _bot(id)
	var now: int = observation.host_time_ms
	FrameProfiler.begin(&"bots/reflex")
	FrameProfiler.begin(&"reflex/inputs")
	_fill_retreat_inputs(id, observation, brain)
	FrameProfiler.end(&"reflex/inputs")
	# Evade beats Retreat: while a flee point leads the route, no cover is searched for.
	FrameProfiler.begin(&"reflex/evade")
	var goal: Dictionary = _fill_evade(actor, observation, brain, bot, now)
	FrameProfiler.end(&"reflex/evade")
	if goal.is_empty():
		FrameProfiler.begin(&"reflex/retreat")
		goal = _fill_retreat(actor, observation, brain, bot, now)
		FrameProfiler.end(&"reflex/retreat")
	if not goal.is_empty():
		# One query when the reflex's goal is new; the follower's 250 ms cadence covers the rest.
		var follower: RefCounted = brain.follower
		if follower.goal != goal.goal:
			follower.next_query_ms = 0
	FrameProfiler.end(&"bots/reflex")
	return goal


func _fill_evade(actor: CharacterBody3D, observation: RefCounted, brain: BotBrain, bot: BotReflex, now: int) -> Dictionary:
	FrameProfiler.begin(&"reflex/hazards")
	var hazards: Array[Dictionary] = _hazards(str(observation.actor_id), actor, bot, now)
	FrameProfiler.end(&"reflex/hazards")
	if hazards.is_empty():
		bot.has_flee = false
		bot.flee = {}
		return {}
	var position: Vector3 = actor.global_position
	var follower: RefCounted = brain.follower
	var next_waypoint: Vector3 = position
	if follower.status == "route" and follower.waypoint < follower.path.size():
		next_waypoint = follower.path[follower.waypoint]
	var threat: Dictionary = ReflexTriggers.evade_threat(position, next_waypoint, hazards)
	if threat.is_empty():
		bot.has_flee = false
		bot.flee = {}
		return {}
	observation.hazard_active = true
	observation.hazard_point = threat.position
	if not _flee_still_good(bot, hazards) and (bot.flee_at_ms < 0 or now - bot.flee_at_ms >= FLEE_RECOMPUTE_MS):
		FrameProfiler.begin(&"reflex/flee_search")
		_choose_flee(actor, bot, hazards, now)
		FrameProfiler.end(&"reflex/flee_search")
	if bot.has_flee:
		observation.evade_available = true
		observation.evade_point = bot.flee.point
		observation.evade_direct = bool(bot.flee.clear_path) and _segment_clear(position, bot.flee.point)
		return {"goal": bot.flee.point}
	return {}


## Outside every blast the bot perceives, plus the margin.
func _flee_still_good(bot: BotReflex, hazards: Array[Dictionary]) -> bool:
	if not bot.has_flee:
		return false
	var point: Vector3 = bot.flee.point
	for hazard: Dictionary in hazards:
		var radius: float = float(hazard.get("radius_m", 0.0))
		if radius > 0.0 and point.distance_to(hazard.position as Vector3) <= radius + EvadeFlee.DEFAULT_MARGIN_M:
			return false
	return true


func _choose_flee(actor: CharacterBody3D, bot: BotReflex, hazards: Array[Dictionary], now: int) -> void:
	flee_searches += 1
	bot.flee_at_ms = now
	var reach: float = EvadeFlee.DEFAULT_MARGIN_M + FLEE_REACH_EXTRA_M
	for hazard: Dictionary in hazards:
		var centre: Vector3 = hazard.position
		reach = maxf(reach, actor.global_position.distance_to(centre) + float(hazard.get("radius_m", 0.0)) + EvadeFlee.DEFAULT_MARGIN_M + FLEE_REACH_EXTRA_M)
	FrameProfiler.begin(&"reflex/flee_points")
	var candidates: Array[Vector3] = NearbyPoints.around(_navigation(), actor.global_position, 0.0, reach, 2.0)
	FrameProfiler.end(&"reflex/flee_points")
	FrameProfiler.count(&"reflex flee points", candidates.size())
	FrameProfiler.begin(&"reflex/flee_pick")
	var answer: Dictionary = EvadeFlee.flee_point(actor.global_position, hazards, candidates)
	FrameProfiler.end(&"reflex/flee_pick")
	bot.has_flee = not answer.is_empty()
	bot.flee = answer


func _segment_clear(from_point: Vector3, to_point: Vector3) -> bool:
	var navigation: Object = _navigation()
	return navigation != null and navigation.has_method("segment_clear") and bool(navigation.call("segment_clear", from_point, to_point))


## What the bot sees now, and what it saw within `HAZARD_MEMORY_MS` that still exists.
func _hazards(id: String, actor: CharacterBody3D, bot: BotReflex, now: int) -> Array[Dictionary]:
	var live: Dictionary = _live_hazards(actor)
	var result: Array[Dictionary] = []
	for key: String in bot.seen.keys():
		var remembered: Dictionary = bot.seen[key]
		if not live.has(key) or now - int(remembered.at_ms) > HAZARD_MEMORY_MS:
			bot.seen.erase(key)
	for key: String in live:
		var hazard: Dictionary = live[key]
		if _perceives(id, actor, hazard):
			bot.seen[key] = {"kind": hazard.kind, "position": hazard.position, "radius_m": hazard.radius_m, "fuse_left_ms": hazard.fuse_left_ms, "at_ms": now}
	for key: String in bot.seen:
		var known: Dictionary = bot.seen[key]
		var fuse: int = int(known.fuse_left_ms)
		if fuse >= 0:
			fuse = maxi(0, fuse - (now - int(known.at_ms)))
		result.append({"id": key, "kind": known.kind, "position": known.position, "radius_m": known.radius_m, "fuse_left_ms": fuse})
	return result


## The world's truth; `_perceives` is what lets the bot know any of it.
func _live_hazards(actor: CharacterBody3D) -> Dictionary:
	var live: Dictionary = {}
	var projectiles: Node3D = host.projectile_world()
	if projectiles == null or not is_instance_valid(projectiles):
		return live
	if projectiles.active.is_empty() and projectiles.pool_state.pools.is_empty():
		return live
	var here: Vector3 = actor.global_position
	for item: Dictionary in projectiles.active:
		var data: Dictionary = item.data
		if str(data.get("weapon_id", "")) != "wp_dynamite" or int(data.get("fuseTimeMs", -1)) < 0:
			continue
		var radius: float = float(data.get("splashRadius", 0)) / 32.0
		var flight: RefCounted = item.flight
		var position: Vector3 = flight.position
		if radius <= 0.0 or here.distance_to(position) > radius + HAZARD_RANGE_EXTRA_M:
			continue
		var rids: Array[RID] = []
		var body: Variant = item.get("body")
		if body is CollisionObject3D and is_instance_valid(body):
			rids.append((body as CollisionObject3D).get_rid())
		live[str(data.get("missile_id", "stick:%d" % hash(position)))] = {"kind": "stick", "position": position, "radius_m": radius, "fuse_left_ms": maxi(0, int(data.fuseTimeMs) - int(flight.age_ms)), "rids": rids}
	for pool: Dictionary in projectiles.pool_state.burning_pools():
		var centre: Vector3 = (pool.position as Vector3) / 32.0
		if here.distance_to(centre) > FIRE_RADIUS_M + HAZARD_RANGE_EXTRA_M:
			continue
		live["pool:%d" % int(pool.id)] = {"kind": "fire", "position": centre, "radius_m": FIRE_RADIUS_M, "fuse_left_ms": -1, "rids": [] as Array[RID]}
	return live


## The session's own sight test (view cone, then a ray past the hazard's own body). The one place the perception
## filter lives; a test overrides it to show that dropping the filter changes what bots do.
func _perceives(_id: String, actor: CharacterBody3D, hazard: Dictionary) -> bool:
	var aim: Vector2 = actor.get_aim()
	var origin: Vector3 = ThinkSpace.eye_origin(actor, aim, &"reflex/eye")
	var point: Vector3 = (hazard.position as Vector3) + Vector3.UP * 0.1
	var direction: Vector3 = point - origin
	var facing: Vector3 = -Basis(Vector3.UP, aim.x).z
	if not host.within_sight_cone(facing, direction):
		return false
	var exclude: Array[RID] = [actor.get_rid()]
	exclude.append_array(hazard.rids as Array[RID])
	var query := PhysicsRayQueryParameters3D.create(origin, point, SIGHT_MASK, ThinkSpace.excluded(exclude))
	return ThinkSpace.of(actor, &"reflex/perceives").intersect_ray(query).is_empty()


## From the bot's own state only.
func _fill_retreat_inputs(id: String, observation: RefCounted, brain: BotBrain) -> void:
	var participants: Dictionary = host.participant_table()
	var target: Object = (participants[id] as Object).get("target") as Object
	observation.self_health = float(target.get("health"))
	# No temperament (Classic, or a mode with no plan table) reads as the neutral one: 0.5, threshold 27.5 hp.
	var temperament: Dictionary = brain.temperament if brain.planned else Temperament.NEUTRAL
	observation.aggression = clampf(float(temperament.get("aggression", 0.5)), 0.0, 1.0)
	observation.patience = clampf(float(temperament.get("patience", 0.5)), 0.0, 1.0)
	# Only the out-of-ammo trigger reads this, so the inventory is looked at only when the gun in hand is dry.
	if observation.ammo_loaded == 0 and observation.ammo_reserve == 0 and (not observation.dual_wield or observation.alternate_loaded == 0):
		var inventory: Dictionary = host.inventory_snapshot(id)
		if not inventory.is_empty():
			observation.any_gun_has_ammo = not WeaponChoice.choose(inventory).is_empty()
	# The bag exempts a bot from Retreat. The carrier test is asked of this bot only: it knows what it holds.
	var economy: Object = host.economy_service()
	observation.carrying_bag = economy != null and bool(economy.call("carries_moneybag", id))


func _fill_retreat(actor: CharacterBody3D, observation: RefCounted, brain: BotBrain, bot: BotReflex, now: int) -> Dictionary:
	var memory: RefCounted = brain.memory
	if memory.retreat_active:
		# The policy holds its own copy of the cover point.
		bot.cover = {}
		return {"goal": memory.retreat_point}
	FrameProfiler.begin(&"reflex/retreat_trigger")
	var trigger: String = Retreat.trigger_reason(observation, memory)
	FrameProfiler.end(&"reflex/retreat_trigger")
	if trigger.is_empty():
		bot.cover = {}
		return {}
	if bot.cover.is_empty() or (not bool(bot.cover.found) and now - int(bot.cover.at_ms) >= COVER_RETRY_MS):
		FrameProfiler.begin(&"reflex/cover_search")
		bot.cover = _search_cover(actor, observation, memory, now)
		FrameProfiler.end(&"reflex/cover_search")
	if bool(bot.cover.found):
		observation.retreat_point_available = true
		observation.retreat_point = bot.cover.point
		return {"goal": bot.cover.point}
	return {}


## One per retreat entry, at most `CoverCandidates.MAX_RAYS` rays.
func _search_cover(actor: CharacterBody3D, observation: RefCounted, memory: RefCounted, now: int) -> Dictionary:
	# The threat is the enemy in view, else the place the bot itself remembers a sighting or contact at.
	var threat: Vector3 = observation.visible_enemy_position if observation.visible_enemy else memory.last_seen_position
	var threat_id: String = observation.visible_enemy_id if observation.visible_enemy else str(memory.get("last_seen_enemy_id"))
	var exclude: Array[RID] = [actor.get_rid()]
	var actors: Dictionary = host.actor_table()
	var threat_body: CollisionObject3D = actors.get(threat_id) as CollisionObject3D
	if threat_body != null:
		exclude.append(threat_body.get_rid())
	cover_searches += 1
	FrameProfiler.begin(&"reflex/cover_points")
	# The coarse graph only when it was built at load for this very graph; a think never builds it.
	var cells: CoverCells = _cover_cells if cover_walk_coarse and _cover_cells != null and _cover_cells.serves(_navigation()) else null
	var candidates: Array[Vector3] = []
	if cells != null:
		candidates = cells.around(actor.global_position, COVER_FALLBACK_MIN_M, COVER_MAX_M)
	else:
		candidates = NearbyPoints.around(_navigation(), actor.global_position, COVER_FALLBACK_MIN_M, COVER_MAX_M, COVER_CELL_M, COVER_VISIT_CAP)
	FrameProfiler.end(&"reflex/cover_points")
	FrameProfiler.begin(&"reflex/cover_rays")
	var found: Dictionary = CoverCandidates.find(ThinkSpace.of(actor, &"reflex/cover"), actor.get_eye_height(), actor.global_position, threat, candidates, CoverCandidates.SIGHT_MASK, ThinkSpace.excluded(exclude), COVER_MIN_M)
	FrameProfiler.end(&"reflex/cover_rays")
	FrameProfiler.count(&"reflex cover searches")
	FrameProfiler.count(&"reflex cover points", candidates.size())
	FrameProfiler.count(&"reflex cover rays", int(found.rays))
	cover_rays += int(found.rays)
	var counters: Dictionary = host.counter_table()
	counters["cover_rays"] = int(counters.get("cover_rays", 0)) + int(found.rays)
	if found.has("point"):
		return {"found": true, "point": found.point, "at_ms": now, "rays": int(found.rays)}
	return {"found": false, "point": Vector3.ZERO, "at_ms": now, "rays": int(found.rays)}


## Main thread only, once the arena's navigation is configured and before any think; builds nothing when the coarse
## walk is off. A think never builds the graph, only reads it, on whatever thread it runs.
func prepare_cover_cells(navigation: Object) -> void:
	if not cover_walk_coarse:
		return
	var built := CoverCells.new()
	_cover_cells = built if built.build(navigation, COVER_CELL_M) else null


func cover_cells() -> CoverCells:
	return _cover_cells


func _navigation() -> Object:
	var arena: Arena = host.arena_definition()
	return arena.navigation if arena != null else null


## A new life forgets the hazards, the flee point and the cover.
func _bot(id: String) -> BotReflex:
	var bot: BotReflex = _bots.get(id) as BotReflex
	if bot == null:
		bot = BotReflex.new()
		_bots[id] = bot
	var life: int = host.life_generation(id)
	if life != bot.life:
		bot.life = life
		bot.seen = {}
		bot.flee = {}
		bot.has_flee = false
		bot.flee_at_ms = -1
		bot.cover = {}
	return bot
