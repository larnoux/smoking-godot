# SPDX-License-Identifier: GPL-2.0-or-later
## The bot AI sitting in a client's seat: the server's own policy objects, fed from what a client holds.
## What it decides goes up the wire as an ordinary command.
extends RefCounted

const Command = preload("res://scripts/domain/participants/participant_command.gd")
const CollisionLayers = preload("res://scripts/domain/combat/collision_layers.gd")
const Policy = preload("res://scripts/domain/ai/search_bot_policy.gd")
const PolicyState = preload("res://scripts/domain/ai/search_bot_state.gd")
const Observation = preload("res://scripts/domain/ai/navigation_observation.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const Follower = preload("res://scripts/adapters/navigation/bot_path_follower.gd")
const Selector = preload("res://scripts/domain/match/multi_target_selector.gd")
const Config = preload("res://scripts/adapters/ai/bot_config.gd")
const Difficulty = preload("res://scripts/domain/ai/bot_difficulty.gd")
const Awareness = preload("res://scripts/domain/ai/awareness_meter.gd")
const Hearing = preload("res://scripts/domain/ai/sound_perception.gd")
const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const ArsenalCatalogue = preload("res://scripts/adapters/loadouts/arsenal_catalogue.gd")
const ViewCone = preload("res://scripts/domain/ai/bot_view_cone.gd")
const FightStance = preload("res://scripts/domain/ai/behaviours/fight_stance.gd")
const BotPolicyDataLoader = preload("res://scripts/adapters/ai/bot_policy_data_loader.gd")
const BotWeaponClass = preload("res://scripts/domain/ai/bot_weapon_class.gd")
const SpreadSettingsLoader = preload("res://scripts/adapters/weapons/spread_settings_loader.gd")
const RouteStep = preload("res://scripts/gameplay/ai/bot_route_step.gd")
const SightGeometry = preload("res://scripts/domain/ai/sight_geometry.gd")

const PAIN_AWARENESS_MS: int = 2000
## The server does not tell a bot client its cone: it keeps the default until given `--bot-view-cone=`.
var sight_cone_degrees: float = ViewCone.DEFAULT_DEGREES
var sight_cos_half_angle: float = ViewCone.cosine(ViewCone.DEFAULT_DEGREES)
const TARGET_HEIGHT: float = SightGeometry.POINT_HEIGHT_M
var _body_height_standing: float = MovementSettingsLoader.profile().standing_height
var _body_height_crouched: float = MovementSettingsLoader.profile().crouching_height
const SIGHT_COLLISION_MASK: int = CollisionLayers.SIGHT_MASK
## A shape query against a body added this frame answers nothing, and the grid is thousands.
const NAVIGATION_WARMUP_TICKS: int = 6
const RESPAWN_REQUEST_INTERVAL_MS: int = 500
const DOOR_PRESS_INTERVAL_MS: int = 1000
const DOOR_RECHECK_FROM_BODY: bool = false

## Shared by every bot client brain of the process; null when the table does not load.
static var _shared_stances: RefCounted = null

const SEAT_METHODS: Array[StringName] = [&"proxy_replica", &"proxy_body", &"match_replica", &"request_respawn"]
const SEAT_PROPERTIES: Array[StringName] = [
	&"welcomed", &"roster", &"slot", &"own", &"own_alive", &"own_ammo", &"own_reserve",
	&"own_reloading", &"own_replica", &"gametype", &"map_arena", &"map_interactions",
]
const SEAT_SIGNALS: Array[StringName] = [&"combat_event"]

var client: Node3D = null
var actor_id: String = ""
var difficulty: String = "normal"
var seed: int = 0
var bot_stances: bool = true

var policy := Policy.new()
var memory := PolicyState.new()
var selector := Selector.new()
var follower := Follower.new()
var reason: String = "idle"
var last_observation: RefCounted = null
var configuration_errors: Array[String] = []
var reasons: Dictionary = {}
var counters: Dictionary = {
	"decisions": 0, "sight_rays": 0, "visible_ticks": 0, "fire": 0,
	"route_ticks": 0, "navigation_queries": 0, "noises_heard": 0,
	"glimpse_contacts": 0, "respawn_requests": 0, "target_switches": 0,
	"navigation_build_us": 0, "decision_us_total": 0, "invalid_observations": 0,
	"stale_navigation_goals": 0,
}

var _ready_for_navigation: bool = false
var _tick: int = 0
var _prepare_ticks: int = 0
var _time_ms: int = 0
var _aim: Vector2 = Vector2.ZERO
var _life: int = -1
var _last_respawn_request_ms: int = -RESPAWN_REQUEST_INTERVAL_MS
var _awareness: Dictionary = {}
var _recent_noises: Dictionary = {}
var _recent_attackers: Dictionary = {}
var _packets: Array[Dictionary] = []
var _roam_random := RandomNumberGenerator.new()
var door_presses: int = 0
var _next_door_press_ms: int = 0
var _clip_sizes: Dictionary = {}
var _recipes: Array[Dictionary] = []
var _standing_spread: Dictionary = {}
var _eye: Vector3 = Vector3.ZERO


## The roster is unknown until the welcome, so identity and memory are settled on the first tick after it.
func configure(host: Node3D, profile_id: String = "normal", random_seed: int = 0, cone_degrees: float = ViewCone.DEFAULT_DEGREES, stances: bool = true) -> String:
	if not is_instance_valid(host):
		return "bot_client_host_invalid"
	client = host
	difficulty = profile_id
	seed = random_seed
	configuration_errors.clear()
	if not ViewCone.error(cone_degrees).is_empty():
		configuration_errors.append("Bot view cone %.1f out of range; using %.0f." % [cone_degrees, ViewCone.DEFAULT_DEGREES])
		cone_degrees = ViewCone.DEFAULT_DEGREES
	sight_cone_degrees = cone_degrees
	sight_cos_half_angle = ViewCone.cosine(sight_cone_degrees)
	var loader := Config.new()
	var profile: RefCounted = loader.load_profile(difficulty)
	configuration_errors.append_array(loader.errors)
	if profile == null:
		configuration_errors.append("Unknown bot difficulty '%s'; using normal." % difficulty)
		profile = Difficulty.preset("normal")
	if stances:
		profile.search_with_fight_rates(_stance_table())
	policy.profile = profile
	_recipes = ArsenalCatalogue.recipes()
	_clip_sizes = ArsenalCatalogue.clip_sizes(_recipes)
	_standing_spread.clear()
	bot_stances = stances
	# The policy's state keeps its table through `reset`, so attaching it once here holds for every life.
	memory.stances = _stance_table() if bot_stances else null
	if not client.combat_event.is_connected(_on_combat_event):
		client.combat_event.connect(_on_combat_event)
	return ""


## A table that does not load is reported, not refused: a bot client cannot refuse a server's match.
func _stance_table() -> RefCounted:
	if _shared_stances == null:
		var table := FightStance.new()
		var table_error: String = BotPolicyDataLoader.load_fight_stances(table)
		if not table_error.is_empty():
			configuration_errors.append("Bot stance table did not load (%s); fighting the legacy way." % table_error)
			return null
		_shared_stances = table
	return _shared_stances


## Called before MSG_READY. True once the build has been tried, so a map without a graph cannot hold the join forever.
func prepare() -> bool:
	_prepare_ticks += 1
	_maybe_build_navigation()
	return _ready_for_navigation or follower.configured


## Never null: the server freezes a player it has no command for.
func next_command(elapsed_ms: int) -> RefCounted:
	var elapsed: int = clampi(elapsed_ms, 1, 1000)
	_tick += 1
	_time_ms += elapsed
	if not bool(client.welcomed):
		return Command.new()
	if actor_id.is_empty():
		var roster: PackedStringArray = client.roster
		var index: int = int(client.slot)
		if index < 0 or index >= roster.size():
			return Command.new()
		actor_id = roster[index]
		memory.reset(actor_id, seed if seed != 0 else absi(hash(actor_id)) % 100000 + 1)
		_roam_random.seed = hash(actor_id + ":roam") + seed
		selector.actor_id = actor_id
	_maybe_build_navigation()
	_watch_own_life()
	_forget_stale_contacts()
	if not bool(client.own_alive):
		_request_respawn()
	var started_us: int = Time.get_ticks_usec()
	var observation: RefCounted = _observation(elapsed)
	last_observation = observation
	var decision: RefCounted = policy.decide(observation, memory)
	counters.decision_us_total = int(counters.decision_us_total) + (Time.get_ticks_usec() - started_us)
	counters.decisions = int(counters.decisions) + 1
	reason = str(decision.reason)
	reasons[reason] = int(reasons.get(reason, 0)) + 1
	if reason == "invalid_observation":
		counters.invalid_observations = int(counters.invalid_observations) + 1
	elif reason == "invalid_navigation_goal":
		counters.stale_navigation_goals = int(counters.stale_navigation_goals) + 1
	if reason == "fire":
		counters.fire = int(counters.fire) + 1
	var command: RefCounted = decision.command
	_aim = Vector2(command.aim_yaw, command.aim_pitch)
	command.use_held = bool(command.use_held) or _presses_activate(command)
	return command


func _observation(elapsed: int) -> RefCounted:
	var observation := Observation.new()
	var self_position: Vector3 = _self_position()
	observation.actor_id = actor_id
	observation.host_tick = _tick
	observation.host_time_ms = _time_ms
	observation.delta_ms = elapsed
	observation.self_position = self_position
	observation.self_alive = bool(client.own_alive)
	observation.self_aim_yaw = _aim.x
	observation.self_aim_pitch = _aim.y
	# Zero before the first snapshot, which the policy reads as "cannot shoot or reload".
	observation.ammo_loaded = int(client.own_ammo)
	observation.ammo_reserve = int(client.own_reserve)
	observation.reloading = bool(client.own_reloading)
	var own: Variant = client.get("own_replica")
	observation.dual_wield = own != null and bool(own.dual_wield)
	if own != null:
		observation.weapon_class = BotWeaponClass.of(str(own.weapon_id))
		observation.weapon_spread = _standing_spread_of(str(own.weapon_id))
	if observation.dual_wield:
		var left: Variant = own.dual.get("left", {})
		var right: Variant = own.dual.get("right", {})
		if left is Dictionary and right is Dictionary and not (right as Dictionary).is_empty():
			observation.alternate_loaded = maxi(0, int((right as Dictionary).get("loaded", 0)))
			observation.primary_ready = str((left as Dictionary).get("action_state", "ready")) == "ready"
			observation.ammo_capacity = int(_clip_sizes.get(str((left as Dictionary).get("weapon_id", "")), 0))
	elif own != null:
		observation.ammo_capacity = int(_clip_sizes.get(str(own.weapon_id), 0))
	if not observation.self_alive:
		return observation
	var perceivable: Array[Dictionary] = _perceivable(self_position)
	var glimpse: Dictionary = {}
	var noticed: Array[Dictionary] = _advance_awareness(perceivable, self_position, elapsed, glimpse)
	if not glimpse.is_empty():
		observation.contact = true
		observation.contact_kind = "glimpse"
		observation.contact_position = glimpse.position
		observation.contact_strength = float(glimpse.strength)
		observation.contact_observed_tick = _tick
		counters.glimpse_contacts = int(counters.glimpse_contacts) + 1
	else:
		var noise: Dictionary = _loudest_audible_noise(self_position)
		if not noise.is_empty():
			observation.contact = true
			observation.contact_kind = "noise"
			observation.contact_position = noise.position
			observation.contact_strength = float(noise.loudness)
			observation.contact_observed_tick = _tick
			counters.noises_heard = int(counters.noises_heard) + 1
	var choice: Dictionary = selector.select(noticed, memory)
	if bool(choice.changed):
		follower.reset()
		counters.target_switches = int(counters.target_switches) + 1
	if bool(choice.visible):
		var packet: Dictionary = choice.packet
		observation.visible_enemy = true
		observation.visible_enemy_id = str(packet.id)
		observation.visible_enemy_position = packet.position
		observation.visible_enemy_distance = float(packet.distance)
		observation.visible_enemy_aim_yaw = float(packet.aim_yaw)
		observation.visible_enemy_aim_pitch = float(packet.aim_pitch)
		observation.visible_enemy_observed_tick = _tick
		_fill_enemy_inputs(observation, str(packet.id))
		counters.visible_ticks = int(counters.visible_ticks) + 1
	_route(observation, choice, self_position)
	return observation


## Only to somewhere the policy is already entitled to know about.
func _route(observation: RefCounted, choice: Dictionary, self_position: Vector3) -> void:
	var roaming: bool = not bool(choice.visible) and not memory.has_location and memory.roaming
	if not follower.configured or not ((bool(choice.valid) and (bool(choice.visible) or memory.has_location)) or roaming):
		follower.reset()
		_offer_roam_point(observation, bool(choice.visible), self_position)
		return
	var goal: Vector3 = observation.visible_enemy_position if bool(choice.visible) else (memory.last_seen_position if memory.has_location else memory.roam_goal)
	var seen_tick: int = _tick if bool(choice.visible) or roaming else int(memory.last_seen_tick)
	var previous_request: int = int(follower.request_id)
	var doors: bool = follower.navigation.has_method("segment_clear")
	if doors:
		_recheck_doors(goal, seen_tick, self_position, previous_request)
	var route: Dictionary = follower.follow(self_position, goal, _time_ms, seen_tick, _tick)
	if int(follower.request_id) != previous_request:
		counters.navigation_queries = int(counters.navigation_queries) + 1
	if doors and str(route.get("status", "none")) == "arrived" and str(follower.query_reason) == "approach_dynamic_obstacle":
		# Stopped short of a closed door: lean on toward the goal while `_presses_activate` opens it.
		var toward: Vector3 = goal - self_position
		toward.y = 0.0
		route["status"] = "route"
		route["direction"] = toward.normalized() * 0.3 if toward.length_squared() > 0.0001 else Vector3.ZERO
	var status: String = str(route.get("status", "none"))
	if status == "none":
		return
	if status == "route":
		counters.route_ticks = int(counters.route_ticks) + 1
	# `apply_aim` only ever writes rotation.y, so the aim's basis is the actor's.
	RouteStep.fill_route(observation, route, Basis(Vector3.UP, _aim.x), follower)


func _offer_roam_point(observation: RefCounted, visible: bool, self_position: Vector3) -> void:
	if visible or not observation.self_alive or not memory.wants_roam_point(observation.host_time_ms) or not follower.configured:
		return
	if not follower.navigation.has_method("roam_point"):
		return
	var point: Vector3 = follower.navigation.call("roam_point", self_position, _roam_random)
	if point.is_finite():
		observation.roam_available = true
		observation.roam_point = point


## A route a door now blocks is requeried, and one that failed at a shut door recovers once it opens.
func _recheck_doors(goal: Vector3, seen_tick: int, self_position: Vector3, previous_request: int) -> void:
	var navigation: RefCounted = follower.navigation
	if follower.active and _time_ms >= int(follower.next_query_ms):
		var stale: bool = RouteStep.status_stale(follower)
		if int(follower.waypoint) < follower.path.size():
			stale = stale or not RouteStep.leg_clear(navigation, self_position, follower.path[follower.waypoint], DOOR_RECHECK_FROM_BODY)
		if stale:
			follower.needs_query = true
	if not RouteStep.requery_unreachable(follower, goal, self_position, _time_ms, seen_tick, _tick):
		return
	var recovery: Vector3 = RouteStep.recovery_motion(follower, navigation, self_position, previous_request, DOOR_RECHECK_FROM_BODY)
	var body: CharacterBody3D = client.own as CharacterBody3D
	if recovery.is_finite() and is_instance_valid(body) and not body.test_move(body.global_transform, recovery):
		follower.last_progress_ms = _time_ms
		follower.status = "route"


## `sided` is a real gate (`BotSameTeam`, `ai_dmq3.c:3003`): in free-for-all every slot reads TEAM_FREE
## and a raw compare would make everybody a teammate.
func _team_sides() -> Dictionary:
	var sided: bool = Gametype.is_team_gametype(int(client.gametype))
	var teams: Dictionary = {}
	var own_team: int = TeamState.TEAM_NONE
	if sided:
		var view: MatchReplica = client.match_replica()
		teams = view.teams
		var own_slot: int = int(client.slot)
		if own_slot >= 0 and own_slot < client.roster.size():
			own_team = int(teams.get(own_slot, TeamState.TEAM_FREE))
	return {"sided": sided, "own_team": own_team, "teams": teams}


## As `TeamState.same_session_team`: two unnamed TEAM_FREE players are teammates on the server too.
func _is_teammate(sides: Dictionary, index: int) -> bool:
	if not bool(sides.sided) or int(sides.own_team) == TeamState.TEAM_NONE:
		return false
	if index < 0 or index >= client.roster.size():
		return false
	return int(sides.own_team) == int((sides.teams as Dictionary).get(index, TeamState.TEAM_FREE))


func _perceivable(self_position: Vector3) -> Array[Dictionary]:
	_packets.clear()
	var roster: PackedStringArray = client.roster
	var own_slot: int = int(client.slot)
	var body: CharacterBody3D = client.own as CharacterBody3D
	if not is_instance_valid(body) or body.get_world_3d() == null:
		return _packets
	var origin: Vector3 = body.eye_position() if body.has_method("eye_position") else SightGeometry.sight_point(self_position)
	var facing: Vector3 = SightGeometry.facing(_aim.x)
	var space: PhysicsDirectSpaceState3D = body.get_world_3d().direct_space_state
	var exclude: Array[RID] = [body.get_rid()]
	_eye = origin
	var sides: Dictionary = _team_sides()
	for index: int in roster.size():
		if index == own_slot:
			continue
		var replica: ParticipantReplica = client.proxy_replica(index)
		if replica == null or not replica.alive or not replica.spawned or replica.vacant:
			continue
		# `BotFindEnemy` skips a teammate (`ai_dmq3.c:3386`) before its visibility test (`:3393`).
		if _is_teammate(sides, index):
			continue
		var point: Vector3 = SightGeometry.sight_point(replica.position)
		var direction: Vector3 = point - origin
		if not SightGeometry.within_cone(facing, direction, sight_cos_half_angle) and not _recently_hurt_by(replica.id):
			continue
		var ray := PhysicsRayQueryParameters3D.create(origin, point, SIGHT_COLLISION_MASK, exclude)
		counters.sight_rays = int(counters.sight_rays) + 1
		var hit: Dictionary = space.intersect_ray(ray)
		# Meeting nothing counts as seeing the target: the ray ends inside their box, and bodies lead the drawn players.
		var target_body: Object = client.proxy_body(index) if client.has_method("proxy_body") else null
		if not hit.is_empty() and (target_body == null or hit.get("collider") != target_body):
			continue
		var aim_direction: Vector3 = _aim_point_of(replica) - origin
		var flat := Vector2(aim_direction.x, aim_direction.z)
		_packets.append({
			"id": replica.id,
			"life": maxi(0, int(replica.life)),
			"position": replica.position,
			"distance": direction.length(),
			"aim_yaw": atan2(-aim_direction.x, -aim_direction.z),
			"aim_pitch": clampf(atan2(aim_direction.y, flat.length()), -Command.MAX_AIM_PITCH, Command.MAX_AIM_PITCH),
		})
	return _packets


func _aim_point_of(replica: ParticipantReplica) -> Vector3:
	var height: float = _body_height_crouched if replica.crouched else _body_height_standing
	return replica.position + Vector3.UP * (Observation.AIM_HEIGHT_FRACTION * height)


func _body_height_of(replica: ParticipantReplica) -> float:
	return _body_height_crouched if replica.crouched else _body_height_standing


## A client cannot know `strafe_clear_*`, so Skirmish stands for its shots here instead of sidestepping.
func _fill_enemy_inputs(observation: RefCounted, enemy_id: String) -> void:
	var enemy: ParticipantReplica = _replica_named(enemy_id)
	if enemy == null:
		return
	observation.visible_enemy_velocity = enemy.velocity
	observation.visible_enemy_height = _body_height_of(enemy)
	observation.visible_enemy_aim_point = _aim_point_of(enemy)
	observation.self_eye_position = _eye
	observation.visible_enemy_facing = SightGeometry.enemy_faces(enemy.yaw, enemy.position, _self_position())
	var since: Variant = _recent_attackers.get(enemy_id)
	if since != null:
		observation.hurt_by_visible_enemy_ms = maxi(0, _time_ms - int(since))


func _standing_spread_of(weapon_id: String) -> float:
	var profile: int = SpreadSettingsLoader.shared().profile_for_gametype(int(client.gametype))
	var key: String = "%d:%s" % [profile, weapon_id]
	if not _standing_spread.has(key):
		var recipe: Dictionary = {}
		for candidate: Dictionary in _recipes:
			if str(candidate.get("id", "")) == weapon_id:
				recipe = candidate
				break
		_standing_spread[key] = BotWeaponClass.standing_spread(weapon_id, recipe, profile)
	return float(_standing_spread[key])


func _advance_awareness(perceivable: Array[Dictionary], self_position: Vector3, elapsed: int, glimpse: Dictionary) -> Array[Dictionary]:
	if elapsed <= 0:
		return perceivable
	var noticed: Array[Dictionary] = []
	var delta_seconds: float = float(elapsed) / 1000.0
	var facing: Vector3 = SightGeometry.facing(_aim.x)
	var origin: Vector3 = SightGeometry.sight_point(self_position)
	var best_strength: float = 0.0
	var touched: Dictionary = {}
	for entry: Dictionary in perceivable:
		var other: String = str(entry.id)
		touched[other] = true
		var current: float = float(_awareness.get(other, 0.0))
		if _recently_hurt_by(other):
			current = Awareness.ALERTED
		else:
			var cosine: float = SightGeometry.off_axis_cosine(facing, SightGeometry.sight_point(entry.position as Vector3) - origin)
			var target: ParticipantReplica = _replica_named(other)
			var moving: bool = target != null and Vector2(target.velocity.x, target.velocity.z).length() > 0.1
			var walking: bool = target != null and target.walking
			var crouched: bool = target != null and target.crouched
			current = Awareness.advance(current, Awareness.gain_per_second(
				float(entry.distance), cosine, sight_cos_half_angle, moving, walking, crouched), true, delta_seconds)
		_awareness[other] = current
		if current >= Awareness.ALERTED:
			noticed.append(entry)
		elif current >= Awareness.SUSPICIOUS and current > best_strength:
			best_strength = current
			glimpse["position"] = entry.position
			glimpse["strength"] = current
	for other: String in _awareness.keys():
		if touched.has(other):
			continue
		var decayed: float = Awareness.advance(float(_awareness[other]), 0.0, false, delta_seconds)
		if decayed <= 0.0:
			_awareness.erase(other)
		else:
			_awareness[other] = decayed
	return noticed


## A teammate's noise is skipped at read time, not when recorded, because sides change during a match.
func _loudest_audible_noise(self_position: Vector3) -> Dictionary:
	var best: Dictionary = {}
	var best_perceived: float = 0.0
	var sides: Dictionary = {}
	if not _recent_noises.is_empty():
		sides = _team_sides()
	for source: String in _recent_noises:
		var noise: Dictionary = _recent_noises[source]
		if not Hearing.is_current(int(noise.time_ms), _time_ms):
			continue
		if _is_teammate(sides, client.roster.find(source)):
			continue
		var perceived: float = Hearing.perceived_loudness(float(noise.loudness), self_position.distance_to(noise.position as Vector3))
		if perceived < Hearing.HEARING_THRESHOLD or perceived <= best_perceived:
			continue
		best_perceived = perceived
		best = {"position": noise.position, "loudness": perceived, "source_id": source}
	return best


func _on_combat_event(event: Dictionary) -> void:
	var kind: String = str(event.get("kind", ""))
	var source: String = str(event.get("actor_id", ""))
	match kind:
		"weapon":
			if source.is_empty() or source == actor_id:
				return
			var carried: Variant = event.get("event", {})
			var weapon_event: Dictionary = carried as Dictionary if carried is Dictionary else {}
			var weapon_kind: String = str(weapon_event.get("kind", ""))
			var at: Vector3 = event.get("position", Vector3.ZERO)
			if weapon_kind == "shot":
				_record_noise(source, at, Hearing.LOUDNESS_GUNSHOT)
			elif weapon_kind == "reload_started":
				_record_noise(source, at, Hearing.LOUDNESS_RELOAD)
		"stride":
			if source.is_empty() or source == actor_id:
				return
			var walker: ParticipantReplica = _replica_named(source)
			if walker == null:
				return
			_record_noise(source, event.get("position", Vector3.ZERO), Hearing.step_loudness(walker.crouched, walker.walking))
		"shot", "melee":
			if str(event.get("victim_id", "")) != actor_id or source.is_empty() or source == actor_id:
				return
			_recent_attackers[source] = _time_ms
		"restart":
			_awareness.clear()
			_recent_noises.clear()
			_recent_attackers.clear()
			selector.reset(memory)
			follower.reset()
			memory.reset(actor_id, memory.seed)


func _record_noise(source: String, position: Vector3, loudness: float) -> void:
	if loudness <= 0.0 or not position.is_finite():
		return
	var existing: Variant = _recent_noises.get(source)
	if existing != null:
		var previous: Dictionary = existing
		# A gunshot is not masked by the footstep that follows it.
		if Hearing.is_current(int(previous.time_ms), _time_ms) and float(previous.loudness) > loudness:
			return
	_recent_noises[source] = {"position": position, "loudness": loudness, "time_ms": _time_ms}


func _self_position() -> Vector3:
	var body: CharacterBody3D = client.own as CharacterBody3D
	# The report is written from `_exit_tree`, when the body has no global transform.
	if is_instance_valid(body) and body.is_inside_tree():
		return body.global_position
	var replica: ParticipantReplica = client.own_replica
	return replica.position if replica != null else Vector3.ZERO


func _replica_named(id: String) -> ParticipantReplica:
	var roster: PackedStringArray = client.roster
	var index: int = roster.find(id)
	if index < 0 or index == int(client.slot):
		return null
	return client.proxy_replica(index)


func _recently_hurt_by(attacker: String) -> bool:
	var since: Variant = _recent_attackers.get(attacker)
	if since == null:
		return false
	return _time_ms - int(since) <= PAIN_AWARENESS_MS


func _forget_stale_contacts() -> void:
	for attacker: String in _recent_attackers.keys():
		if not _recently_hurt_by(attacker):
			_recent_attackers.erase(attacker)
	for source: String in _recent_noises.keys():
		if not Hearing.is_current(int((_recent_noises[source] as Dictionary).time_ms), _time_ms):
			_recent_noises.erase(source)


func _watch_own_life() -> void:
	var replica: ParticipantReplica = client.own_replica
	if replica == null:
		return
	if int(replica.life) == _life:
		return
	_life = int(replica.life)
	# The spawn's facing from the replica; this bot's aim is otherwise its last life's command.
	if replica.alive and is_finite(replica.yaw) and is_finite(replica.pitch):
		_aim = Vector2(replica.yaw, replica.pitch)
	memory.reset(actor_id, memory.seed)
	selector.reset(memory)
	follower.reset()
	_awareness.clear()


func _request_respawn() -> void:
	if _time_ms - _last_respawn_request_ms < RESPAWN_REQUEST_INTERVAL_MS:
		return
	_last_respawn_request_ms = _time_ms
	counters.respawn_requests = int(counters.respawn_requests) + 1
	client.request_respawn(actor_id)


func _maybe_build_navigation() -> void:
	if follower.configured or _ready_for_navigation:
		return
	if maxi(_tick, _prepare_ticks) < NAVIGATION_WARMUP_TICKS:
		return
	var body: CharacterBody3D = client.own as CharacterBody3D
	if not is_instance_valid(body) or body.get_world_3d() == null:
		return
	_ready_for_navigation = true
	var started_us: int = Time.get_ticks_usec()
	var map_arena: Variant = client.get("map_arena")
	if map_arena is RefCounted and (map_arena as RefCounted).has_method("build_navigation"):
		follower.navigation = (map_arena as RefCounted).call("build_navigation", body.get_world_3d())
		follower.configured = true
	else:
		follower.configure(body.get_world_3d())
	counters.navigation_build_us = Time.get_ticks_usec() - started_us


func diagnostics() -> Dictionary:
	var decisions: int = maxi(1, int(counters.decisions))
	return {
		"actor_id": actor_id, "reason": reason, "difficulty": difficulty,
		"navigation_ready": follower.configured, "target_id": selector.target_id,
		"has_location": memory.has_location, "awareness": _awareness.size(),
		"noises": _recent_noises.size(),
		"position": _self_position(), "alive": bool(client.own_alive),
		"reasons": reasons.duplicate(),
		"decision_us_mean": float(counters.decision_us_total) / float(decisions),
		"counters": counters.duplicate(true),
	}


## A server opens doors only for its own bots (SVF_BOT, g_active.c:397-402), so a bot client presses Activate,
## once: its copy may still show the door closed while the server's opens, and a second press would shut it.
func _presses_activate(command: RefCounted) -> bool:
	if _time_ms < _next_door_press_ms or not bool(client.own_alive):
		return false
	if command.move == Vector2.ZERO and str(follower.query_reason) != "approach_dynamic_obstacle":
		return false
	var doors: Node = client.get("map_interactions") as Node
	var body: CharacterBody3D = client.get("own") as CharacterBody3D
	if not is_instance_valid(doors) or not is_instance_valid(body) or not doors.has_method("closed_door_in_reach"):
		return false
	body.apply_aim(command.aim_yaw, command.aim_pitch)
	if str(doors.call("closed_door_in_reach", body)).is_empty():
		return false
	_next_door_press_ms = _time_ms + DOOR_PRESS_INTERVAL_MS
	door_presses += 1
	return true
