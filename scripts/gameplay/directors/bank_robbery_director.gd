extends RefCounted
## The robbers' Bank Robbery plans, `go_bag` and `escape`. They are a port invention, because the original bots have
## no Bank Robbery objective play (it is commented out of 1.1's bot code). Nothing here reads where an enemy is.

const DirectorHost = preload("res://scripts/gameplay/contracts/director_host.gd")
const Facts = preload("res://scripts/gameplay/directors/bank_robbery_facts.gd")
const Go = preload("res://scripts/domain/ai/behaviours/go_behaviour.gd")
const DestroyBehaviour = preload("res://scripts/domain/ai/behaviours/destroy_behaviour.gd")
const TeamBagKnowledge = preload("res://scripts/domain/ai/team_bag_knowledge.gd")
const TeamBagEscape = preload("res://scripts/domain/ai/team_bag_escape.gd")
const TeamPositions = preload("res://scripts/domain/ai/team_positions.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const ItemRules = preload("res://scripts/domain/items/inventory_item_rules.gd")
const BotBrain = preload("res://scripts/gameplay/ai/bot_brain.gd")
const NavReach = preload("res://scripts/gameplay/directors/reach/nav_reach.gd")
const IslandReach = preload("res://scripts/gameplay/directors/reach/island_reach.gd")
const Geometry = preload("res://scripts/domain/ai/bag_push_geometry.gd")
const GoalPoints = preload("res://scripts/domain/ai/bag_goal_points.gd")
const RefusalRecords = preload("res://scripts/domain/ai/bag_refusal_records.gd")
const NearestOrder = preload("res://scripts/domain/ai/bag_nearest_order.gd")

const PLAN_GO_BAG: String = "go_bag"
const PLAN_ESCAPE: String = "escape"
const PLAN_DEFEND: String = "defend"
const ROBBER: String = "robber"
const DEFENDER: String = "defender"

## One of `NavigationObservation.OFFERED_GOAL_KINDS`: a place the game mode announces to everyone.
const KIND_MODE_FACT: String = "mode_fact"
## A goal the bot walks onto, not one it stops 2 m short of.
const KIND_EXACT: String = Go.EXACT_GOAL_KIND

const KEEP_OUT_M: float = DestroyBehaviour.BLAST_RADIUS_M + DestroyBehaviour.TEAMMATE_MARGIN_M + 1.0
const STAGE_NEAR: String = "near"
const STAGE_SEARCH: String = "search"
const STAGE_DESTROY: String = "destroy"
const STAGE_SETTLE: String = "settle"
const STAGE_APPROACH: String = "approach"
const STAGE_CLOSE: String = "close"

const RUNNING: String = ""
const DONE: String = "done"
const FAILED: String = "failed"

## An escape's push candidates: the zone's graph points nearest its midpoint.
const PUSH_ZONE_NODES: int = 12
## A bot further than this from the bag walks to a stand point again instead of being pushed. An escape pushes from anywhere.
const PUSH_MAX_FROM_M: float = 6.0
const MAX_PUSHES: int = 4
## An abandoned goal (the 45 s the policy gives an offer) is offered again this many times.
const MAX_RETRIES: int = 3
## A flat distance. Destroy searches its throwing spot within a bounded walk, so a farther bot first walks beside the breakable.
const ASSIGN_NEAR_M: float = 6.0
## Points one plan tries before it gives the bag up; an unroutable one ends "unreachable" without a route query.
const STAND_QUERIES: int = 4
## Per call, because a route on a big map costs milliseconds.
const QUERIES_PER_THINK: int = 2
## Failed Destroy outcomes per breakable per round, whoever the bot, before the team gives the bag up.
const MAX_DESTROY_FAILURES: int = 3
## `pedestal_has_exit`: how many nodes of each zone it asks about, and the floor round a pedestal it asks from.
const EXIT_ZONE_SAMPLES: int = 8
const EXIT_FLOOR_SAMPLES: Array[Vector3] = [
	Vector3(1.5, -0.8, 0.0), Vector3(-1.5, -0.8, 0.0), Vector3(0.0, -0.8, 1.5), Vector3(0.0, -0.8, -1.5),
	Vector3(3.0, -0.8, 0.0), Vector3(-3.0, -0.8, 0.0), Vector3(0.0, -0.8, 3.0), Vector3(0.0, -0.8, -3.0),
]
## After a safe breaks, the physics server needs a few ticks before the grab ray sees through it.
const SETTLE_MS: int = 300
const SETTLE_TRIES: int = 5
const CARRY_REPORT_MS: int = 500
const LOOK_MS: int = 250
const REPORT_AGAIN_MS: int = 2000
const LOOSE_SAME_M: float = 0.5
## Metres on x a retried offer moves, because the policy ignores an offer identical to the one it last finished.
const NUDGE_M: float = 0.05
const RETARGET_M: float = 1.5
const TEAM_SAFE_WORK: bool = true
const BAG_STOP_EXACT: bool = true
const BAG_FOCUS: bool = true
## Each exact point checked costs two sight-gate rays.
const EXACT_CHECKS: int = 24
const CONDITIONAL_BLOCKERS: bool = true
## Off by default, because the island test counts a one-way drop as a join.
const DIRECTED_JOIN: bool = false

## A lab trace of why `begin_go_bag` refused; no decision reads it. The reasons are listed in the design document.
const REFUSAL_INACTIVE: String = "inactive_or_carrying"
const REFUSAL_NO_TARGET: String = "no_target"
const REFUSAL_NO_STANDS: String = "no_stands"
const REFUSAL_STANDS_NOT_JOINED: String = "stands_not_joined"
const REFUSAL_STANDS_EXHAUSTED: String = "stands_exhausted"
const REFUSAL_BLOCKER_CLAIMED: String = "blocker_claimed"
const REFUSAL_BLOCKER_FAILED: String = "blocker_failed"
const REFUSAL_DESTROY_MISSING: String = "destroy_missing"
const REFUSAL_DESTROY_NO_INFO: String = "destroy_no_info"
const REFUSAL_APPROACH_MISSING: String = "approach_missing"
const REFUSAL_OFFER_REFUSED: String = "offer_refused"
const REFUSAL_DESTROY_REFUSED: String = "destroy_refused"
const REFUSAL_UNEXPLAINED: String = "unexplained"
const REFUSAL_STEP_FAILED: String = "step_failed"
const REFUSAL_KEEP: int = 200

var host: DirectorHost = null
var destroy_director: Object = null
var facts: Facts = Facts.new()
var active: bool = false
var synced: bool = false
var route_queries: int = 0
## Only for a zone node off the graph's largest component, or after "unreachable".
var zone_start_lookups: int = 0
var peak_queries: int = 0
var looks: int = 0
var look_rays: int = 0
var _bots: Dictionary = {}
## breakable entity id -> the bot that is assigned it. A claim lives while its holder does and runs `go_bag`.
var _claims: Dictionary = {}
## Made again by `attach` and when `directed_join` changes; its caches show through the read-only members below.
var _reach: IslandReach = NavReach.make(DIRECTED_JOIN, SETTLE_MS)
var _islands: Dictionary:
	get: return _reach.islands
var _waypoints: Dictionary:
	get: return _reach.waypoints
var _waypoints_nav_id: int:
	get: return _reach.waypoints_nav_id
var _dcond_edges: Dictionary:
	get: return _reach.get("dcond_edges") as Dictionary if _reach.get("dcond_edges") is Dictionary else {}
var _cond_nav_id: int:
	get: return _reach.cond_nav_id
var _cond_edges: Dictionary:
	get: return _reach.cond_edges
var _cond_entities: Array[PackedStringArray]:
	get: return _reach.cond_entities
var _failures: Dictionary = {}
## Set before the round is synced.
var team_safe_work: bool = TEAM_SAFE_WORK
## Read at every offer.
var bag_focus: bool = BAG_FOCUS
## Moves when a claim gets a new holder or is given back with its breakable standing; 0 while `team_safe_work` is off.
var claim_epoch: int = 0
var bag_stop_exact: bool = BAG_STOP_EXACT
var exact_offers: int = 0
var exact_checks: int = 0
var refusals: Array[Dictionary] = []
var refusal_count: int = 0
var refusal_reasons: Dictionary = {}
## Read at every `_enclose`.
var conditional_blockers: bool = CONDITIONAL_BLOCKERS
var directed_join: bool = DIRECTED_JOIN:
	set(value):
		if value != directed_join:
			var previous: IslandReach = _reach
			_reach = NavReach.make(value, SETTLE_MS)
			_reach.adopt(previous)
		directed_join = value


class BankBot:
	extends RefCounted
	var life: int = -1
	var carrying: bool = false
	var last_position: Vector3 = Vector3.ZERO
	var carry_report_ms: int = -1000000
	var look_ms: int = -1000000
	var staggered: bool = false
	var own_empty: Dictionary = {}
	var seen_enemy_report_ms: int = -1000000
	var loose_at: Vector3 = Vector3.INF
	var loose_ms: int = -1000000
	var plan: String = ""
	var stage: String = ""
	var goal: Vector3 = Vector3.INF
	var goal_offered: bool = false
	var goal_kind: String = KIND_MODE_FACT
	var target_index: int = -1
	var target: Vector3 = Vector3.ZERO
	var stands: Array[Vector3] = []
	var stand_blocked: Dictionary = {}
	var pushes: int = 0
	var push_tried: Dictionary = {}
	var push_queue: Array[Vector3] = []
	var retries: int = 0
	var claim: String = ""
	var near_goal: Vector3 = Vector3.INF
	var near_blocked: Dictionary = {}
	var zone: int = -1
	var ordered_zone: int = -1
	var zone_blocked: Dictionary = {}
	var zone_goal: Vector3 = Vector3.INF
	var zone_goal_blocked: Dictionary = {}
	var roll: float = 0.0
	var settle_until_ms: int = 0
	var settle_tries: int = 0
	## As of the plan's start: a bot redraws when the team's bag belief moves.
	var bag_state: String = ""
	var epoch: int = 0
	var claim_epoch: int = 0


func attach(director_host: DirectorHost, destroy: Object) -> void:
	host = director_host
	destroy_director = destroy
	active = false
	synced = false
	_bots.clear()
	_claims.clear()
	_failures.clear()
	claim_epoch = 0
	refusals.clear()
	refusal_count = 0
	refusal_reasons.clear()
	_reach = NavReach.make(directed_join, SETTLE_MS)
	facts = Facts.new()
	facts.host = director_host
	facts.destroy_director = destroy


## A new round, the first one met, or a restarted match. Returns whether the mode is Bank Robbery.
func sync(round_number: int) -> bool:
	synced = true
	var state: Variant = host.bookkeeping()
	active = state != null and Gametype.catalogue_id_for(int((state as RefCounted).call("gametype"))) == MapCatalogue.GAMETYPE_BANK_ROBBERY
	_bots.clear()
	_claims.clear()
	_failures.clear()
	claim_epoch = 0
	_reach.forget_round()
	if active:
		facts.load_round(host, round_number)
	else:
		facts.pedestals.clear()
	return active


## "robber" or "defender" for the bot at roster index `index`; "" outside Bank Robbery or for a bot on no side.
func role_of(index: int) -> String:
	if not active or index < 0:
		return ""
	var teams: Variant = host.team_state()
	if teams == null:
		return ""
	var side: int = int((teams as TeamState).team_of(index))
	if not TeamState.is_side(side):
		return ""
	return ROBBER if side == _robber_side() else DEFENDER


## The robbing side the round was dealt (`PERS_ROBBER`'s snapshot at round start), not the live side, which the
## verdict rotates for the gap.
func _robber_side() -> int:
	var rules: Variant = host.round_rules()
	if rules == null:
		return 0
	if (rules as Object).has_method(&"round_robber_side"):
		return int((rules as Object).call(&"round_robber_side"))
	if (rules as Object).has_method(&"robber_side"):
		return int((rules as Object).call(&"robber_side"))
	return 0


## The economy's `PW_GOLD`. It is the bot's own state, so the bot may know it.
func carrying(id: String) -> bool:
	var economy: Variant = host.economy_service()
	return economy != null and bool((economy as Object).call(&"carries_moneybag", id))


## True when it filed anything. The caller must then deliver again if the team's delay is 0.
func note(id: String, observation: RefCounted, bag: TeamBagKnowledge, now: int) -> bool:
	if not active:
		return false
	var bot: BankBot = _bot(id)
	var filed: bool = false
	var here: Vector3 = observation.self_position
	bot.last_position = here
	bot.carrying = carrying(id)
	if bot.carrying and (now - bot.carry_report_ms >= CARRY_REPORT_MS or now < bot.carry_report_ms):
		bot.carry_report_ms = now
		filed = bag.report_carrier(id, id, here, true, now) or filed
	# A carrier's bag is drawn on their back, so a bot that sees the carrier knows they have it.
	if bool(observation.visible_enemy) and (now - bot.seen_enemy_report_ms >= CARRY_REPORT_MS or now < bot.seen_enemy_report_ms):
		var enemy: String = str(observation.visible_enemy_id)
		if carrying(enemy):
			bot.seen_enemy_report_ms = now
			filed = bag.report_carrier(id, enemy, observation.visible_enemy_position, false, now) or filed
	if not bot.staggered:
		bot.staggered = true
		bot.look_ms = now - LOOK_MS + (hash(id) & 0xff) % LOOK_MS
	if now - bot.look_ms >= LOOK_MS or now < bot.look_ms:
		bot.look_ms = now
		filed = _look(id, bot, bag, here, now) or filed
	return filed


func _look(id: String, bot: BankBot, bag: TeamBagKnowledge, here: Vector3, now: int) -> bool:
	var actor: CharacterBody3D = host.actor_table().get(id) as CharacterBody3D
	if actor == null:
		return false
	looks += 1
	var filed: bool = false
	for index: int in facts.pedestals.size():
		var point: Vector3 = facts.pedestals[index].point
		if Vector2(point.x - here.x, point.z - here.z).length() > Facts.SIGHT_RANGE_M:
			continue
		look_rays += 1
		if not facts.sees(actor, point):
			continue
		var present: bool = facts.bag_present(index)
		if present:
			bot.own_empty.erase(index)
		else:
			bot.own_empty[index] = true
		filed = bag.report_pedestal(id, index, present, now) or filed
	for loose: Vector3 in facts.loose_bags(now):
		if Vector2(loose.x - here.x, loose.z - here.z).length() > Facts.SIGHT_RANGE_M:
			continue
		if bot.loose_at.is_finite() and bot.loose_at.distance_to(loose) < LOOSE_SAME_M and now - bot.loose_ms < REPORT_AGAIN_MS:
			continue
		look_rays += 1
		if facts.sees(actor, loose):
			bot.loose_at = loose
			bot.loose_ms = now
			filed = bag.report_loose(id, loose, now) or filed
	return filed


## If the dead bot carried the bag, the team learns once where it fell. That is a public fact, not a sighting.
func on_dead(id: String, bag: TeamBagKnowledge, now: int) -> void:
	var bot: BankBot = _bots.get(id) as BankBot
	if bot != null and team_safe_work:
		_release_dead(id, bot)
	if bot == null or not bot.carrying:
		return
	bot.carrying = false
	bag.report_lost(id, bot.last_position, now)


## Called on every plan-director think before any plan is judged. A dead bot does not think, so `on_dead` alone
## would leave its claim standing until `_holder` happened to be asked.
func release_dead_claims() -> void:
	if not active or not team_safe_work or _claims.is_empty():
		return
	var alive: Dictionary = host.alive_table()
	for entity: Variant in _claims.keys():
		var holder: String = str(_claims[entity])
		if bool(alive.get(holder, false)):
			continue
		var bot: BankBot = _bots.get(holder) as BankBot
		if bot != null and bot.claim == str(entity):
			_release_dead(holder, bot)
		else:
			_claims.erase(entity)
			claim_epoch += 1


## The plan itself ends at the bot's next life, or with the round.
func _release_dead(id: String, bot: BankBot) -> void:
	if bot.claim.is_empty() or str(_claims.get(bot.claim, "")) != id:
		return
	var destroy: Object = destroy_director
	if destroy != null:
		destroy.call("cancel", id)
	_release(bot)


## The teammate whose DELAYED position is nearest the team's believed bag place; "" (a uniform draw) with no belief.
func leader_for(candidates: Array[String], positions: TeamPositions, bag: TeamBagKnowledge, from: Vector3) -> String:
	if not active:
		return ""
	var target: Vector3 = bag.believed_position(from)
	if not target.is_finite():
		return ""
	return NearestOrder.nearest_teammate(candidates, positions, target)


## Whether a route could end at `point`. True when no navigation can say.
func is_route_place(point: Vector3) -> bool:
	var nav: Object = facts._navigation()
	return nav == null or not nav.has_method(&"nearest_place_point") or int(nav.call(&"nearest_place_point", point)) >= 0


## `DestroyBehaviour` holds the stick while a teammate is near the target, so a follower waiting in the blast would
## stop the safe from ever breaking.
func clear_of_blast(point: Vector3) -> Vector3:
	if not active:
		return point
	var destroy: Object = destroy_director
	if destroy == null:
		return point
	var out: Vector3 = point
	for entity: Variant in _claims.keys():
		var holder: BankBot = _bots.get(str(_claims[entity])) as BankBot
		if holder == null or (holder.stage != STAGE_DESTROY and holder.stage != STAGE_SETTLE):
			continue
		var info: Dictionary = destroy.call("target_info", str(entity)) as Dictionary
		if info.is_empty():
			continue
		var centre: Vector3 = info.point as Vector3
		out = GoalPoints.out_of_blast(out, centre, KEEP_OUT_M)
	return out


## The living teammate holding the claim of a breakable that walls in the bag go_bag would try first, or "".
func safe_worker(id: String, bag: TeamBagKnowledge, here: Vector3) -> String:
	if not active or not team_safe_work or _claims.is_empty():
		return ""
	var bot: BankBot = _bots.get(id) as BankBot
	var ids: Array = host.roster_ids()
	if bot == null or bot.carrying or role_of(ids.find(id)) != ROBBER:
		return ""
	var targets: Array[Dictionary] = _bag_targets(bot, bag, here)
	if targets.is_empty():
		return ""
	var aim: Dictionary = targets[0]
	var enclosure: Dictionary = facts.enclosure(int(aim.index)) if int(aim.index) >= 0 else facts.stands_at(SourceSpace.point(aim.point as Vector3))
	for entity: String in enclosure.blockers as Array[String]:
		var holder: String = _holder(entity)
		if not holder.is_empty() and holder != id and role_of(ids.find(holder)) == ROBBER:
			return holder
	return ""


## Called for every plan started, so that `wants_redraw` can tell a change from a standing condition.
func stamp(id: String, bag: TeamBagKnowledge) -> void:
	if not active:
		return
	var bot: BankBot = _bot(id)
	bot.bag_state = bag.state()
	bot.epoch = facts.epoch
	bot.claim_epoch = claim_epoch


func wants_redraw(id: String, plan: String, committed: bool, bag: TeamBagKnowledge) -> bool:
	if not active:
		return false
	var bot: BankBot = _bots.get(id) as BankBot
	if bot == null:
		return false
	if bot.carrying and plan != PLAN_ESCAPE:
		return true
	if not bot.carrying and plan == PLAN_ESCAPE:
		return true
	# A claim was freed or taken. Draw now, committed or not, to take it at once or to cover the claimant.
	if team_safe_work and bot.claim_epoch != claim_epoch and plan != PLAN_GO_BAG and plan != PLAN_ESCAPE and plan != PLAN_DEFEND \
			and role_of(host.roster_ids().find(id)) == ROBBER:
		return true
	# go_bag, escape and defend follow the world themselves (`step`); the other plans notice a mode event only once
	# committed, as they do a round phase change.
	if committed and plan != PLAN_GO_BAG and plan != PLAN_ESCAPE and plan != PLAN_DEFEND:
		return bot.bag_state != bag.state() or bot.epoch != facts.epoch
	return false


## A running Destroy cannot be interrupted by its plan's duration running out.
func busy(id: String) -> bool:
	var bot: BankBot = _bots.get(id) as BankBot
	return bot != null and (bot.stage == STAGE_DESTROY or bot.stage == STAGE_SETTLE)


## False, changing nothing, when go_bag cannot start (see `REFUSAL_*`). `ordered`: a pedestal point the team planner
## ordered, tried ahead of the nearest; null, or no target now, leaves the order as it is.
func begin_go_bag(id: String, observation: RefCounted, brain: BotBrain, bag: TeamBagKnowledge, now: int, ordered: Variant = null) -> bool:
	var began: int = route_queries
	var started: bool = _begin_go_bag(id, observation, brain, bag, now, ordered)
	peak_queries = maxi(peak_queries, route_queries - began)
	return started


func _begin_go_bag(id: String, observation: RefCounted, brain: BotBrain, bag: TeamBagKnowledge, now: int, ordered: Variant = null) -> bool:
	if not active or carrying(id):
		_note_refusal(id, now, REFUSAL_INACTIVE, -1, Vector3.INF, "", {})
		return false
	var bot: BankBot = _bot(id)
	_clear_plan(bot)
	facts.poll(now)
	var targets: Array[Dictionary] = _bag_targets(bot, bag, observation.self_position)
	if ordered is Vector3:
		GoalPoints.put_first(targets, ordered as Vector3)
	if targets.is_empty():
		_note_refusal(id, now, REFUSAL_NO_TARGET, -1, Vector3.INF, bag.state(), {})
	for aim: Dictionary in targets:
		bot.target_index = int(aim.index)
		bot.target = aim.point
		bot.plan = PLAN_GO_BAG
		var why: Dictionary = {"trace": true}
		if _enclose(id, bot, observation, brain, now, why):
			return true
		_note_refusal(id, now, str(why.get("reason", REFUSAL_UNEXPLAINED)), bot.target_index, bot.target, bag.state(), why)
		if team_safe_work:
			# No teammate's plan was drawn while this claim stood, so `claim_epoch` does not move.
			_release(bot, false)
		_clear_plan(bot)
	return false


func target_index_of(id: String) -> int:
	var bot: BankBot = _bots.get(id) as BankBot
	return bot.target_index if bot != null and bot.plan == PLAN_GO_BAG else -1


## Whether `blockers` ([{entity, broken}], the team planner's reading of a pedestal) holds nothing the director would
## still try, at least one of them having failed.
func gave_up_on(blockers: Array) -> bool:
	var failed: bool = false
	for blocker: Dictionary in blockers:
		if bool(blocker.broken):
			continue
		if int(_failures.get(str(blocker.entity), 0)) < MAX_DESTROY_FAILURES:
			return false
		failed = true
	return failed


## True when the navigation cannot say, so the test leaves out only a bag known to be bad. The floor round the pedestal is
## sampled because a pedestal's own point is often an isolated cell.
func pedestal_has_exit(index: int) -> bool:
	return pedestal_reaches(index, exit_zone_points())


## Route points rather than labels, because a label is renumbered when a conditional link moves.
func exit_zone_points() -> PackedInt32Array:
	var out := PackedInt32Array()
	var nav: Object = facts._navigation()
	if nav == null or not nav.has_method(&"nearest_route_point") or not NavReach.has_labels(nav) or facts.zone_count() == 0:
		return out
	if nav.has_method(&"sync_conditional"):
		nav.call(&"sync_conditional")
	for zone: int in facts.zone_count():
		var nodes: Array = Array(facts.zone_nodes(zone)).slice(0, EXIT_ZONE_SAMPLES)
		for node: Vector3 in nodes:
			var id: int = int(nav.call(&"nearest_route_point", node))
			if id >= 0:
				out.append(id)
	return out


func pedestal_reaches(index: int, zone_points: PackedInt32Array) -> bool:
	var nav: Object = facts._navigation()
	if zone_points.is_empty() or nav == null or not nav.has_method(&"nearest_route_point") or not NavReach.has_labels(nav):
		return true
	NavReach.refresh_labels(nav)
	var zones: Dictionary = NavReach.labels_of(nav, zone_points)
	if zones.is_empty():
		return true
	var point: Vector3 = facts.pedestals[index].point
	var sampled: bool = false
	for offset: Vector3 in EXIT_FLOOR_SAMPLES:
		var id: int = int(nav.call(&"nearest_route_point", point + offset))
		if NavReach.label_of_point(nav, id) < 0:
			continue
		sampled = true
		var reach: PackedInt32Array = NavReach.reach_of_point(nav, id)
		for label: Variant in zones:
			if reach.has(int(label)):
				return true
	return not sampled


## [the zone node nearest `here`, the nearest unblocked node `start` reaches by directed label, or INF]. The nearest may
## sit where no link enters, such as a wall top, so a walk to it always comes back "unreachable".
func _zone_goals(bot: BankBot, zone: int, start: int, here: Vector3) -> Array[Vector3]:
	var nodes: Array[Vector3] = facts.zone_nodes(zone)
	var nav: Object = facts._navigation()
	var ids := PackedInt32Array()
	var reach := PackedInt32Array()
	var directed: bool = start >= 0 and nav != null and NavReach.has_labels(nav)
	if directed:
		ids = facts.zone_node_ids(zone)
		directed = ids.size() == nodes.size() and NavReach.label_of_point(nav, start) >= 0
	if directed:
		NavReach.refresh_labels(nav)
		reach = NavReach.reach_of_point(nav, start)
	var blocked: Dictionary = bot.zone_goal_blocked
	var reached: Dictionary = {}
	var nearest: Vector3 = Vector3.INF
	var nearest_gap: float = INF
	var best: Vector3 = Vector3.INF
	var best_gap: float = INF
	for index: int in nodes.size():
		var node: Vector3 = nodes[index]
		var gap: float = Vector2(node.x - here.x, node.z - here.z).length_squared()
		if gap < nearest_gap:
			nearest_gap = gap
			nearest = node
		if not directed or gap >= best_gap or (not blocked.is_empty() and blocked.has(node)):
			continue
		var label: int = NavReach.label_of_point(nav, ids[index])
		if label < 0:
			continue
		if not reached.has(label):
			reached[label] = reach.has(label)
		if reached[label]:
			best_gap = gap
			best = node
	var out: Array[Vector3] = [nearest, best]
	return out


## Asked of the navigation directly, not through `_waypoint_at`, whose cache rules belong to the directed join.
func _zone_start(here: Vector3) -> int:
	var nav: Object = facts._navigation()
	if nav == null or not nav.has_method(&"nearest_route_point") or not NavReach.has_labels(nav):
		return -1
	if nav.has_method(&"sync_conditional"):
		nav.call(&"sync_conditional")
	zone_start_lookups += 1
	return int(nav.call(&"nearest_route_point", here))


## A carrier's escape starts before the side has heard, so its zone is the draw's; the team planner's order is taken
## here when it comes, while the walk is still on its way. A zone this escape found blocked is not gone back to.
func take_ordered_zone(id: String, ordered: Vector3, observation: RefCounted) -> bool:
	var bot: BankBot = _bots.get(id) as BankBot
	if bot == null or bot.plan != PLAN_ESCAPE or bot.stage != STAGE_APPROACH:
		return false
	for index: int in facts.zone_count():
		if facts.zone_centre(index) != ordered:
			continue
		if bot.zone_blocked.has(index):
			return false
		bot.ordered_zone = index
		return index == bot.zone or _pick_zone(id, bot, observation)
	return false


func target_of(id: String) -> Vector3:
	var bot: BankBot = _bots.get(id) as BankBot
	return bot.target if bot != null and not bot.plan.is_empty() else Vector3.INF


## Nearest `here` first: `[{index, point}]`, index -1 for a bag on the floor.
func _bag_targets(bot: BankBot, bag: TeamBagKnowledge, here: Vector3) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	match bag.state():
		TeamBagKnowledge.HOME:
			for index: int in facts.pedestals.size():
				if bag.known_empty(index) or bot.own_empty.has(index):
					continue
				out.append(GoalPoints.pedestal_target(index, facts.pedestals[index].point, here))
			GoalPoints.sort_nearest_first(out)
		TeamBagKnowledge.DROPPED:
			var at: Vector3 = bag.believed_position(here)
			if at.is_finite():
				out.append({"index": -1, "point": at, "gap": 0.0})
	return out


func _enclose(id: String, bot: BankBot, observation: RefCounted, brain: BotBrain, now: int, why: Dictionary = {}) -> bool:
	var enclosure: Dictionary
	if bot.target_index >= 0:
		enclosure = facts.enclosure(bot.target_index)
	else:
		enclosure = facts.stands_at(SourceSpace.point(bot.target))
	var stands: Array[Vector3] = GoalPoints.open_points(enclosure.stands as Array[Vector3], bot.stand_blocked, NUDGE_M)
	var stands_open: int = stands.size()
	var open: Array[Vector3] = stands
	stands = _joined(observation.self_position, stands)
	if bot.stand_blocked.size() < STAND_QUERIES and not stands.is_empty():
		bot.stands = stands
		var walking: bool = _walk_to_stand(id, bot, observation, now)
		if not walking:
			_explain(why, REFUSAL_OFFER_REFUSED, enclosure, stands_open, stands.size(), bot, {})
		return walking
	var blockers: Array[String] = enclosure.blockers as Array[String]
	if conditional_blockers and blockers.is_empty() and stands_open > 0 and stands.is_empty():
		blockers = _conditional_blockers(observation.self_position, open, why)
	var last: String = ""
	var reasons: Dictionary = {}
	for entity: String in blockers:
		if int(_failures.get(entity, 0)) >= MAX_DESTROY_FAILURES:
			last = REFUSAL_BLOCKER_FAILED
			reasons[entity] = last
			continue
		var holder: String = _holder(entity)
		if not holder.is_empty() and holder != id:
			last = REFUSAL_BLOCKER_CLAIMED
			reasons[entity] = last
			continue
		var destroy: Object = destroy_director
		if destroy == null:
			last = REFUSAL_DESTROY_MISSING
			reasons[entity] = last
			continue
		var info: Dictionary = destroy.call("target_info", entity) as Dictionary
		if info.is_empty():
			last = REFUSAL_DESTROY_NO_INFO
			reasons[entity] = last
			continue
		var from: Vector3 = observation.self_position
		var flat: float = Vector2(float((info.point as Vector3).x) - from.x, float((info.point as Vector3).z) - from.z).length()
		var far: bool = flat > ASSIGN_NEAR_M
		if far:
			var approach: Vector3 = _approach_point(from, enclosure.near as Array[Vector3], bot.near_blocked)
			if approach.is_finite():
				var fresh: bool = str(_claims.get(entity, "")) != id
				_claims[entity] = id
				bot.claim = entity
				bot.stage = STAGE_NEAR
				bot.near_goal = approach
				if not _offer(id, bot, approach):
					reasons[entity] = REFUSAL_OFFER_REFUSED
					_explain(why, REFUSAL_OFFER_REFUSED, enclosure, stands_open, stands.size(), bot, reasons)
					return false
				_claim_taken(fresh)
				return true
		if _assign(id, bot, entity):
			return true
		last = REFUSAL_APPROACH_MISSING if far else REFUSAL_DESTROY_REFUSED
		reasons[entity] = last
	if last.is_empty():
		last = _stands_reason(enclosure, stands_open, stands.size())
	_explain(why, last, enclosure, stands_open, stands.size(), bot, reasons)
	return false


func _stands_reason(enclosure: Dictionary, stands_open: int, stands_joined: int) -> String:
	if (enclosure.stands as Array[Vector3]).is_empty():
		return REFUSAL_NO_STANDS
	if stands_open == 0 or stands_joined > 0:
		return REFUSAL_STANDS_EXHAUSTED
	return REFUSAL_STANDS_NOT_JOINED


func _explain(why: Dictionary, reason: String, enclosure: Dictionary, stands_open: int, stands_joined: int, bot: BankBot, reasons: Dictionary) -> void:
	if why.has("trace"):
		why.merge(RefusalRecords.enclosure_fields(reason, enclosure, stands_open, stands_joined, bot.stand_blocked.size(), reasons), true)


func _note_refusal(id: String, now: int, reason: String, index: int, point: Vector3, bag_state: String, detail: Dictionary) -> void:
	var entry: Dictionary = RefusalRecords.entry(now, id, reason, index, point, bag_state, detail)
	refusal_count += 1
	refusal_reasons[reason] = int(refusal_reasons.get(reason, 0)) + 1
	refusals.append(entry)
	if refusals.size() > REFUSAL_KEEP:
		refusals.remove_at(0)


func _assign(id: String, bot: BankBot, entity: String) -> bool:
	var destroy: Object = destroy_director
	if destroy == null or not bool(destroy.call("assign", host, id, entity)):
		return false
	var fresh: bool = str(_claims.get(entity, "")) != id
	_claims[entity] = id
	bot.claim = entity
	bot.stage = STAGE_DESTROY
	_claim_taken(fresh)
	return true


## A bot retaking its own claim, as when assigned Destroy beside the safe, changes nothing for its teammates.
func _claim_taken(fresh: bool) -> void:
	if team_safe_work and fresh:
		claim_epoch += 1


## Every route query the director makes goes through here.
func _route(nav: Object, from: Vector3, to: Vector3) -> Dictionary:
	route_queries += 1
	return nav.call(&"query", from, to) as Dictionary


## No route is asked: an unroutable point comes back "unreachable" and `_step_near` blocks it.
func _approach_point(from: Vector3, points: Array[Vector3], blocked: Dictionary) -> Vector3:
	if blocked.size() >= STAND_QUERIES:
		return Vector3.INF
	var joined: Array[Vector3] = _joined(from, GoalPoints.open_points(points, blocked, NUDGE_M))
	return joined[0] if not joined.is_empty() else Vector3.INF


func joined(from: Vector3, points: Array[Vector3]) -> Array[Vector3]:
	return _joined(from, points)


## In order. A navigation with no islands keeps every point, and so does a bot off the graph.
func _joined(from: Vector3, points: Array[Vector3]) -> Array[Vector3]:
	return _reach.joined(facts._navigation(), from, points)


func _waypoint_at(nav: Object, point: Vector3, keep: bool) -> int:
	return _reach.waypoint_at(nav, point, keep)


static func _settle_frames() -> int:
	return IslandReach.settle_frames(SETTLE_MS)


func _island_at(nav: Object, point: Vector3, keep: bool) -> int:
	return _reach.island_at(nav, point, keep)


## The first hop's breakables only, so the bot breaks what it can reach.
func _conditional_blockers(from: Vector3, stands: Array[Vector3], why: Dictionary) -> Array[String]:
	return _reach.blockers(facts._navigation(), from, stands, destroy_director, why)


func _holder(entity: String) -> String:
	var holder: String = str(_claims.get(entity, ""))
	if holder.is_empty():
		return ""
	var other: BankBot = _bots.get(holder) as BankBot
	var alive: Dictionary = host.alive_table()
	if other == null or other.claim != entity or other.plan != PLAN_GO_BAG or not bool(alive.get(holder, false)):
		_claims.erase(entity)
		if team_safe_work:
			# A stale claim counts as given back, like any other.
			claim_epoch += 1
		return ""
	return holder


func _walk_to_stand(id: String, bot: BankBot, observation: RefCounted, now: int) -> bool:
	var best: Vector3 = GoalPoints.nearest_open(bot.stands, bot.stand_blocked, observation.self_position, NUDGE_M)
	if not best.is_finite():
		return false
	bot.stage = STAGE_APPROACH
	bot.pushes = 0
	bot.push_tried = {}
	bot.push_queue = []
	return _offer(id, bot, best)


## `DONE` when the bot holds the bag, or someone else does.
func step(plan: String, id: String, observation: RefCounted, brain: BotBrain, bag: TeamBagKnowledge, now: int) -> String:
	var bot: BankBot = _bots.get(id) as BankBot
	if bot == null or bot.plan != plan:
		return FAILED
	facts.poll(now)
	var began: int = route_queries
	var answer: String
	if plan == PLAN_GO_BAG:
		var stage: String = bot.stage
		var stand: Vector3 = bot.goal
		var why: Dictionary = {"trace": true}
		answer = _step_go_bag(id, bot, observation, brain, bag, now, why)
		if answer == FAILED:
			_note_step_failure(id, bot, brain, bag, now, stage, stand, why)
	else:
		answer = _step_escape(id, bot, observation, brain, now)
	peak_queries = maxi(peak_queries, route_queries - began)
	return answer


func _note_step_failure(id: String, bot: BankBot, brain: BotBrain, bag: TeamBagKnowledge, now: int, stage: String, stand: Vector3, why: Dictionary) -> void:
	var outcome: String = ""
	var memory: Object = brain.memory
	if memory != null and stand.is_finite() and not bool(memory.get("goal_active")) and memory.get("goal_point") is Vector3 \
			and (memory.get("goal_point") as Vector3) == stand:
		outcome = str(memory.get("goal_outcome"))
	_note_refusal(id, now, REFUSAL_STEP_FAILED, bot.target_index, bot.target, bag.state(), RefusalRecords.step_failure_detail(why, stage, stand, outcome))


func _step_go_bag(id: String, bot: BankBot, observation: RefCounted, brain: BotBrain, bag: TeamBagKnowledge, now: int, why: Dictionary = {}) -> String:
	if carrying(id):
		return DONE
	var state: String = bag.state()
	if state != TeamBagKnowledge.HOME and state != TeamBagKnowledge.DROPPED:
		return DONE
	if bot.target_index >= 0 and bot.own_empty.has(bot.target_index):
		return FAILED
	if bot.target_index < 0 and bot.stage != STAGE_DESTROY and bot.stage != STAGE_SETTLE:
		var at: Vector3 = bag.believed_position(observation.self_position)
		if at.is_finite() and Vector2(at.x - bot.target.x, at.z - bot.target.z).length() > RETARGET_M:
			bot.target = at
			if not _enclose(id, bot, observation, brain, now, why):
				return FAILED
			return RUNNING
	match bot.stage:
		STAGE_NEAR:
			return _step_near(id, bot, observation, brain, now)
		STAGE_DESTROY:
			return _step_destroy(id, bot, observation, brain, now)
		STAGE_SEARCH:
			return _step_search(id, bot, observation, false)
		STAGE_SETTLE:
			if now < bot.settle_until_ms:
				return RUNNING
			facts.forget()
			if _enclose(id, bot, observation, brain, now, why):
				return RUNNING
			bot.settle_tries += 1
			if bot.settle_tries >= SETTLE_TRIES:
				return FAILED
			bot.settle_until_ms = now + SETTLE_MS
			return RUNNING
	return _step_walk(id, bot, observation, brain, now, false, why)


## A goal that does not take counts against the breakable.
func _step_near(id: String, bot: BankBot, observation: RefCounted, brain: BotBrain, now: int) -> String:
	var memory: RefCounted = brain.memory
	var entity: String = bot.claim
	if not bot.goal_offered:
		return _near_failed(bot, entity)
	var ended: bool = not bool(memory.goal_active) and str(memory.goal_outcome) != "" \
			and memory.goal_point == bot.goal and str(memory.goal_kind) == bot.goal_kind
	if not ended:
		if not bool(memory.goal_active) and brain.goal_offer == null:
			return RUNNING if _offer(id, bot, bot.goal) else _near_failed(bot, entity)
		return RUNNING
	bot.goal_offered = false
	if str(memory.goal_outcome) == "arrived":
		return RUNNING if _assign(id, bot, entity) else _near_failed(bot, entity)
	bot.near_blocked[bot.near_goal] = true
	var enclosure: Dictionary = facts.enclosure(bot.target_index) if bot.target_index >= 0 else facts.stands_at(SourceSpace.point(bot.target))
	var next: Vector3 = _approach_point(observation.self_position, enclosure.near as Array[Vector3], bot.near_blocked)
	if not next.is_finite():
		return _near_failed(bot, entity)
	bot.near_goal = next
	return RUNNING if _offer(id, bot, next) else _near_failed(bot, entity)


func _near_failed(bot: BankBot, entity: String) -> String:
	_failures[entity] = int(_failures.get(entity, 0)) + 1
	_release(bot)
	return FAILED


func _step_destroy(id: String, bot: BankBot, observation: RefCounted, brain: BotBrain, now: int) -> String:
	var destroy: Object = destroy_director
	var status: Dictionary = destroy.call("status", id) as Dictionary
	if bool(status.done):
		var entity: String = bot.claim
		_release(bot, str(status.outcome) != "broken")
		if str(status.outcome) == "broken":
			bot.stage = STAGE_SETTLE
			bot.settle_until_ms = now + SETTLE_MS
			bot.settle_tries = 0
			return RUNNING
		_failures[entity] = int(_failures.get(entity, 0)) + 1
		return FAILED
	if not bool(status.assigned):
		_release(bot)
		return FAILED
	return RUNNING


## `standing` is false only when the breakable has just broken, or for a claim no teammate's plan was drawn under.
func _release(bot: BankBot, standing: bool = true) -> void:
	if not bot.claim.is_empty():
		if team_safe_work and standing and _claims.has(bot.claim):
			claim_epoch += 1
		_claims.erase(bot.claim)
	bot.claim = ""


## `roll` is a `randf` of the bot's plan stream, spent by the caller even when `ordered`, a zone centre the team
## planner ordered, is taken ahead of the draw until it is blocked.
func begin_escape(id: String, observation: RefCounted, brain: BotBrain, now: int, roll: float, ordered: Variant = null) -> bool:
	var began: int = route_queries
	var started: bool = _begin_escape(id, observation, brain, now, roll, ordered)
	peak_queries = maxi(peak_queries, route_queries - began)
	return started


func _begin_escape(id: String, observation: RefCounted, brain: BotBrain, now: int, roll: float, ordered: Variant = null) -> bool:
	if not active or not carrying(id) or facts.zone_count() <= 0:
		return false
	var bot: BankBot = _bot(id)
	_clear_plan(bot)
	bot.plan = PLAN_ESCAPE
	bot.roll = roll
	bot.zone_blocked.clear()
	if ordered is Vector3:
		for index: int in facts.zone_count():
			if facts.zone_centre(index) == (ordered as Vector3):
				bot.ordered_zone = index
				break
	if _pick_zone(id, bot, observation):
		return true
	_clear_plan(bot)
	return false


func _pick_zone(id: String, bot: BankBot, observation: RefCounted) -> bool:
	var here: Vector3 = observation.self_position
	var distances := PackedFloat64Array()
	for index: int in facts.zone_count():
		if bot.zone_blocked.has(index):
			distances.append(NAN)
		else:
			var centre: Vector3 = facts.zone_centre(index)
			distances.append(Vector2(centre.x - here.x, centre.z - here.z).length())
	var picked: int = TeamBagEscape.pick(distances, bot.roll)
	if bot.ordered_zone >= 0 and not bot.zone_blocked.has(bot.ordered_zone):
		picked = bot.ordered_zone
	if picked < 0:
		return false
	bot.zone = picked
	bot.target = facts.zone_centre(picked)
	bot.pushes = 0
	bot.push_tried = {}
	bot.push_queue = []
	bot.stage = STAGE_APPROACH
	# On the graph's largest component the bot's route start is never looked up.
	var nodes: Array[Vector3] = facts.zone_nodes(picked)
	var at: int = NearestOrder.nearest_node(nodes, here)
	var goal: Vector3 = nodes[at] if at >= 0 else bot.target
	var main: PackedByteArray = facts.zone_node_main(picked)
	if at >= 0 and at < main.size() and main[at] == 0:
		var reached: Vector3 = _zone_goals(bot, picked, _zone_start(here), here)[1]
		if reached.is_finite():
			goal = reached
	bot.zone_goal = goal
	return _offer(id, bot, goal)


func _step_escape(id: String, bot: BankBot, observation: RefCounted, brain: BotBrain, now: int) -> String:
	if not carrying(id):
		return DONE
	if bot.stage == STAGE_SEARCH:
		return _step_search(id, bot, observation, true)
	return _step_walk(id, bot, observation, brain, now, true)


## `zones` is true for `escape`.
func _step_walk(id: String, bot: BankBot, observation: RefCounted, brain: BotBrain, now: int, zones: bool, why: Dictionary = {}) -> String:
	var memory: RefCounted = brain.memory
	if not bot.goal_offered:
		return FAILED
	var ended: bool = not bool(memory.goal_active) and str(memory.goal_outcome) != "" \
			and memory.goal_point == bot.goal and str(memory.goal_kind) == bot.goal_kind
	if not ended:
		# An offer somebody took back (Explore's drop, a withdrawn goal) is offered again.
		if not bool(memory.goal_active) and brain.goal_offer == null:
			return RUNNING if _offer(id, bot, bot.goal, bot.goal_kind) else FAILED
		return RUNNING
	bot.goal_offered = false
	if bot.goal_kind == KIND_EXACT and str(memory.goal_outcome) != "arrived":
		bot.pushes += 1
		if bot.pushes >= MAX_PUSHES:
			return _give_up_here(id, bot, observation, zones)
		return RUNNING if _push_exact(id, bot, observation) or _push(id, bot, observation, zones) else _give_up_here(id, bot, observation, zones)
	match str(memory.goal_outcome):
		"arrived":
			var here: Vector3 = observation.self_position
			if bot.stage == STAGE_CLOSE:
				bot.pushes += 1
				if bot.pushes >= MAX_PUSHES:
					return _give_up_here(id, bot, observation, zones)
			if not zones and Vector2(bot.target.x - here.x, bot.target.z - here.z).length() > PUSH_MAX_FROM_M:
				return _restart(id, bot, observation, brain, now, zones, why)
			if not zones and bag_stop_exact and _push_exact(id, bot, observation):
				return RUNNING
			return RUNNING if _push(id, bot, observation, zones) else _give_up_here(id, bot, observation, zones)
		"unreachable":
			if zones:
				if bot.stage == STAGE_APPROACH and bot.zone_goal.is_finite():
					bot.zone_goal_blocked[bot.zone_goal] = true
					var here: Vector3 = observation.self_position
					var next: Vector3 = _zone_goals(bot, bot.zone, _zone_start(here), here)[1] \
							if bot.zone_goal_blocked.size() < STAND_QUERIES else Vector3.INF
					if next.is_finite():
						bot.zone_goal = next
						return RUNNING if _offer(id, bot, next) else FAILED
				bot.zone_blocked[bot.zone] = true
				return RUNNING if _pick_zone(id, bot, observation) else FAILED
			bot.stand_blocked[bot.goal] = true
			return RUNNING if _enclose(id, bot, observation, brain, now, why) else FAILED
	bot.retries += 1
	if bot.retries > MAX_RETRIES:
		return FAILED
	return RUNNING if _offer(id, bot, bot.goal, bot.goal_kind) else FAILED


func _give_up_here(id: String, bot: BankBot, observation: RefCounted, zones: bool) -> String:
	if zones:
		bot.zone_blocked[bot.zone] = true
		return RUNNING if _pick_zone(id, bot, observation) else FAILED
	return FAILED


func _restart(id: String, bot: BankBot, observation: RefCounted, brain: BotBrain, now: int, zones: bool, why: Dictionary = {}) -> String:
	bot.retries += 1
	if bot.retries > MAX_RETRIES:
		return FAILED
	if zones:
		return RUNNING if _pick_zone(id, bot, observation) else FAILED
	bot.stand_blocked[bot.goal] = true
	return RUNNING if _enclose(id, bot, observation, brain, now, why) else FAILED


## Offers a goal past the place, since `GoBehaviour` stops a bot 2 m short and the touch box reaches only 1.56 m.
func _push(id: String, bot: BankBot, observation: RefCounted, zones: bool) -> bool:
	var nav: Object = facts._navigation()
	if nav == null or not nav.has_method(&"query"):
		return false
	bot.push_queue = _push_candidates(bot, observation.self_position, zones)
	return _search(id, bot, observation, zones)


func _push_exact(id: String, bot: BankBot, observation: RefCounted) -> bool:
	if not bag_stop_exact:
		return false
	var point: Vector3 = _exact_point(bot, observation.self_position)
	if not point.is_finite():
		return false
	bot.push_tried[point] = true
	bot.push_queue = []
	bot.stage = STAGE_CLOSE
	if not _offer(id, bot, point, KIND_EXACT):
		return false
	exact_offers += 1
	return true


## A point inside a wall fails the sight gate, since its ray starts solid.
func _exact_point(bot: BankBot, here: Vector3) -> Vector3:
	var level: float = bot.goal.y if bot.goal.is_finite() else here.y
	var bag_source: Vector3 = SourceSpace.point(bot.target)
	var ranked: Array[Dictionary] = []
	for entry: Dictionary in Geometry.lattice(bot.target, level, here, bot.push_tried):
		var point: Vector3 = entry.point
		if not ItemRules.player_touches_item(SourceSpace.actor_origin(point), bag_source):
			continue
		if not ItemRules.player_touches_item(SourceSpace.actor_origin(Geometry.toward(point, here, Geometry.EXACT_INSET_M)), bag_source):
			continue
		ranked.append(entry)
	Geometry.sort_nearest_first(ranked)
	for index: int in mini(EXACT_CHECKS, ranked.size()):
		var point: Vector3 = ranked[index].point
		exact_checks += 1
		if facts.grabs_from(point, bag_source) and facts.grabs_from(Geometry.toward(point, here, Geometry.EXACT_INSET_M), bag_source):
			return point
	return Vector3.INF


func _push_candidates(bot: BankBot, here: Vector3, zones: bool) -> Array[Vector3]:
	var level: float = bot.goal.y if bot.goal.is_finite() else here.y
	var candidates: Array[Vector3] = []
	if zones:
		candidates = NearestOrder.zone_candidates(facts.zone_nodes(bot.zone), bot.target, PUSH_ZONE_NODES)
	else:
		candidates = Geometry.ring_candidates(bot.target, level)
	var bag_source: Vector3 = SourceSpace.point(bot.target)
	var ranked: Array[Dictionary] = []
	for goal: Vector3 in candidates:
		if bot.push_tried.has(goal):
			continue
		var guess: Vector3 = Geometry.estimate(here, goal)
		var right: bool = facts.in_zone(bot.zone, guess) if zones else facts.grabs_from(guess, bag_source)
		var key: float = Vector2(guess.x - bot.target.x, guess.z - bot.target.z).length() if right else 1000.0 + Vector2(goal.x - here.x, goal.z - here.z).length()
		ranked.append({"goal": goal, "key": key})
	return NearestOrder.goals_by_key(ranked)


## True when the push is offered or the search goes on next think.
func _search(id: String, bot: BankBot, observation: RefCounted, zones: bool) -> bool:
	var here: Vector3 = observation.self_position
	var nav: Object = facts._navigation()
	var bag_source: Vector3 = SourceSpace.point(bot.target)
	var asked: int = 0
	while not bot.push_queue.is_empty() and asked < QUERIES_PER_THINK:
		var goal: Vector3 = bot.push_queue.pop_front()
		asked += 1
		var route: Dictionary = _route(nav, here, goal)
		if not bool(route.get("reachable", false)):
			continue
		var stops: Array[Vector3] = Geometry.stops(route.get("path", PackedVector3Array()) as PackedVector3Array, goal)
		if stops.is_empty():
			continue
		var good: bool = true
		for stop: Vector3 in stops:
			if not (facts.in_zone(bot.zone, stop) if zones else facts.grabs_from(stop, bag_source)):
				good = false
				break
		if good:
			bot.push_queue = []
			bot.push_tried[goal] = true
			bot.stage = STAGE_CLOSE
			return _offer(id, bot, goal)
	if bot.push_queue.is_empty():
		return false
	bot.stage = STAGE_SEARCH
	return true


func _step_search(id: String, bot: BankBot, observation: RefCounted, zones: bool) -> String:
	if _search(id, bot, observation, zones):
		return RUNNING
	bot.stage = STAGE_CLOSE
	return _give_up_here(id, bot, observation, zones)


func _offer(id: String, bot: BankBot, point: Vector3, kind: String = KIND_MODE_FACT) -> bool:
	var at: Vector3 = GoalPoints.nudged(point, bot.goal, bot.goal_offered, NUDGE_M)
	var taken: bool = host.offer_goal(id, at, kind, false, true) if bag_focus else host.offer_goal(id, at, kind, false)
	if not taken:
		return false
	bot.goal = at
	bot.goal_kind = kind
	bot.goal_offered = true
	return true


## Safe to call twice.
func end(id: String, _brain: BotBrain) -> void:
	var bot: BankBot = _bots.get(id) as BankBot
	if bot == null or bot.plan.is_empty():
		return
	if bot.goal_offered:
		host.withdraw_goal_if(id, bot.goal_kind, bot.goal)
	if not bot.claim.is_empty():
		var destroy: Object = destroy_director
		if destroy != null:
			destroy.call("cancel", id)
		_release(bot)
	_clear_plan(bot)


func _clear_plan(bot: BankBot) -> void:
	bot.plan = ""
	bot.stage = ""
	bot.goal = Vector3.INF
	bot.goal_offered = false
	bot.goal_kind = KIND_MODE_FACT
	bot.target_index = -1
	bot.stands = []
	bot.stand_blocked = {}
	bot.near_goal = Vector3.INF
	bot.near_blocked = {}
	bot.pushes = 0
	bot.push_tried = {}
	bot.push_queue = []
	bot.retries = 0
	bot.zone = -1
	bot.ordered_zone = -1
	bot.zone_blocked = {}
	bot.zone_goal = Vector3.INF
	bot.zone_goal_blocked = {}
	bot.settle_tries = 0


## The whole entry is forgotten when the bot's life ends.
func _bot(id: String) -> BankBot:
	var bot: BankBot = _bots.get(id) as BankBot
	var life: int = host.life_generation(id)
	if bot == null:
		bot = BankBot.new()
		bot.life = life
		_bots[id] = bot
	elif bot.life != life:
		_release(bot)
		var fresh := BankBot.new()
		fresh.life = life
		fresh.staggered = bot.staggered
		fresh.look_ms = bot.look_ms
		_bots[id] = fresh
		bot = fresh
	return bot
