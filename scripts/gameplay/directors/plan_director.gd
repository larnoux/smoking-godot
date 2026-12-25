extends RefCounted
## Idle bots draw seeded plans using their own observations and public facts. Team reports
## arrive only through the delayed channel. Disabled planning falls back to Explore.

const DirectorHost = preload("res://scripts/gameplay/contracts/director_host.gd")
const PlanTable = preload("res://scripts/domain/ai/plan_table.gd")
const BotPolicyDataLoader = preload("res://scripts/adapters/ai/bot_policy_data_loader.gd")
const PlanDraw = preload("res://scripts/domain/ai/plan_draw.gd")
const Temperament = preload("res://scripts/domain/ai/bot_temperament.gd")
const ExploreDirector = preload("res://scripts/gameplay/directors/explore_director.gd")
const ExplorePlanner = preload("res://scripts/domain/ai/explore_planner.gd")
const ExploreCellGraph = preload("res://scripts/domain/ai/explore_cell_graph.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const RoundState = preload("res://scripts/domain/modes/round_state.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const WorldItemRegistry = preload("res://scripts/domain/items/world_item_registry.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const FollowPoint = preload("res://scripts/domain/ai/follow_point.gd")
const TeamSightings = preload("res://scripts/domain/ai/team_sightings.gd")
const TeamPositions = preload("res://scripts/domain/ai/team_positions.gd")
const GoBehaviour = preload("res://scripts/domain/ai/behaviours/go_behaviour.gd")
const BankRobberyDirector = preload("res://scripts/gameplay/directors/bank_robbery_director.gd")
const BankDefendDirector = preload("res://scripts/gameplay/directors/bank_defend_director.gd")
const TeamBagKnowledge = preload("res://scripts/domain/ai/team_bag_knowledge.gd")
const TeamPlannerHost = preload("res://scripts/gameplay/directors/team_planner_host.gd")
const BotBrain = preload("res://scripts/gameplay/ai/bot_brain.gd")
const GoalOffer = preload("res://scripts/gameplay/ai/goal_offer.gd")
const HoldSpots = preload("res://scripts/domain/ai/hold_spots.gd")
const PlanOptions = preload("res://scripts/domain/ai/plan_options.gd")
const PlanOrders = preload("res://scripts/domain/ai/plan_orders.gd")

const DEFAULT_ENABLED: bool = PlanOptions.DEFAULT_ENABLED
const TEAM_PLANNER: bool = false
const TEAM_PLANNER_ORDERS: bool = false
const TEAM_PLANNER_DEFEND: bool = false
## On: the living bots' thinks note the others' deaths, since a dead bot never thinks.
const DEATHS_NOTED_BY_SWEEP: bool = true

const PLAN_EXPLORE: String = "explore"
const PLAN_HUNT: String = "hunt"
const PLAN_HOLD: String = "hold"
const PLAN_FOLLOW: String = "follow"
const PLAN_GO_BAG: String = BankRobberyDirector.PLAN_GO_BAG
const PLAN_ESCAPE: String = BankRobberyDirector.PLAN_ESCAPE
const PLAN_DEFEND: String = BankRobberyDirector.PLAN_DEFEND

## The goal kinds the plans offer (`NavigationObservation.OFFERED_GOAL_KINDS`).
const KIND_CONTACT: String = "contact"
const KIND_HOLD: String = "map_fact"
const KIND_TEAM_REPORT: String = "team_report"

const HUNT_MEMORY_MS: int = 30000
const HUNT_RADIUS_M: float = 20.0
const HUNT_ARRIVED_M: float = 2.0
## Aged from the moment the teammate SAW the enemy, not from delivery.
const SHARED_SIGHTING_MAX_AGE_MS: int = HUNT_MEMORY_MS
const SIGHTING_REPORT_MS: int = 500
const POSITION_REPORT_MS: int = 200

const FOLLOW_SPACING_MIN_M: float = 3.0
const FOLLOW_SPACING_MAX_M: float = 8.0
## Go's arrival radius inside the band, so a bot that stops anywhere within it of its goal is still in the band.
const FOLLOW_CHOOSE_MIN_M: float = FOLLOW_SPACING_MIN_M + GoBehaviour.ARRIVAL_METRES
const FOLLOW_CHOOSE_MAX_M: float = FOLLOW_SPACING_MAX_M - GoBehaviour.ARRIVAL_METRES
## One route query each.
const FOLLOW_REPLAN_MS: int = 2000
const FOLLOW_KEEP_M: float = 1.0
const FOLLOW_PULLS: Array[float] = [0.0, 0.34, 0.67, 1.0]
const FOLLOW_RECKON_MPS: float = 5.0
const FOLLOW_RECKON_MAX_S: float = 3.0

const HOLD_RANGE_M: float = 60.0
const HOLD_BLOCK_MS: int = ExplorePlanner.UNREACHABLE_BLOCK_MS

const ORDER_DEFENDER_PREFIX: String = PlanOrders.ORDER_DEFENDER_PREFIX
const ORDER_REFUSAL_CANNOT_START: String = "cannot_start"
const ORDER_REFUSAL_GOAL_FAILED: String = "goal_failed"
const ORDER_REFUSAL_TARGET_NOT_TAKEN: String = "target_not_taken"
const ORDER_REFUSAL_LEADER_HUMAN: String = "leader_human"
const ORDER_REFUSAL_LEADER_UNHEARD: String = "leader_unheard"

const FALLBACK_DURATION_MS: int = 30000
const FALLBACK_COMMIT_MS: int = 5000
## Redraws after the first plan, each without the plans that could not start.
const MAX_START_ATTEMPTS: int = 3

const LATE_SECONDS: float = 30.0
const HEALTH_LOW_BELOW: float = 35.0
const AMMO_LOW_FRACTION: float = 0.25
const HISTORY_SIZE: int = 64

var enabled: bool = DEFAULT_ENABLED
## May be set at any time.
var deaths_noted_by_sweep: bool = DEATHS_NOTED_BY_SWEEP
var deaths_noted: int = 0
var table: PlanTable = PlanTable.new()
## "ready", or why the table is not usable ("unattached", or the loader's refusal).
var status: String = "unattached"

var host: DirectorHost = null
var explore: ExploreDirector = null
var bank: BankRobberyDirector = BankRobberyDirector.new()
var defend: BankDefendDirector = BankDefendDirector.new()
var team_planner_on: bool = TEAM_PLANNER
var team_planner_orders: bool = TEAM_PLANNER_ORDERS
var team_planner_defend: bool = TEAM_PLANNER_DEFEND
## "" off, "random", or a doctrine of `TeamPlanner.ROBBER_DOCTRINES` / `DEFENDER_DOCTRINES`.
var team_planner_doctrine_robber: String = ""
var team_planner_doctrine_defender: String = ""
var team_planner: TeamPlannerHost = TeamPlannerHost.new()
var _bots: Dictionary = {}
var _round: int = -1
var _clock_ms: int = 0
## island -> {cell: true}, built the first time a hold is drawn on it.
var _hubs: Dictionary = {}
## So a draw does not copy the table.
var _rows: Dictionary = {}
var _phase_now: int = -1
var _phase: Dictionary = {}
var _teams: Dictionary = {}
## The channels are configured and delivered once per tick, not once per think.
var _stamp_tick: int = -1
var _stamp_ms: int = -1
var _stamp_delay: int = -1


## `serial` moves on every delivery of enemy sightings.
class TeamChannels:
	var positions: TeamPositions = null
	var sightings: TeamSightings = null
	var bag: TeamBagKnowledge = null
	var serial: int = 0


## What a bot keeps for the match. Its plan is not here between lives: a new life ends it.
class BotPlan:
	var temperament: Dictionary = {}
	var has_temperament: bool = false
	var rng := RandomNumberGenerator.new()
	var life: int = -1
	var plan: String = ""
	var started_ms: int = 0
	var duration_ms: int = 0
	var commit_ms: int = 0
	var phase: String = ""
	var history: Array[Dictionary] = []
	var hold_spot: Vector3 = Vector3.ZERO
	var hold_cell: Vector2i = ExploreCellGraph.NO_CELL
	var hold_offered: bool = false
	## {cell: until_ms}: cells whose hold goal failed.
	var hold_blocked: Dictionary = {}
	var has_point: bool = false
	var point: Vector3 = Vector3.ZERO
	var point_ms: int = 0
	var point_serial: int = 0
	var worked_serial: int = -1
	var offer_active: bool = false
	var offered_point: Vector3 = Vector3.ZERO
	var offered_serial: int = -1
	var focused: bool = false
	var point_kind: String = "contact"
	var offered_kind: String = "contact"
	var shared_enemy: String = ""
	var shared_ms: int = -1
	var shared_serial: int = -1
	var leader: String = ""
	var follow_point: Vector3 = Vector3.ZERO
	## Differs from `follow_point` only with orders on.
	var follow_wanted: Vector3 = Vector3.ZERO
	var follow_offered: bool = false
	var follow_replan_ms: int = 0
	## The safe worker when this draw began: set at the top of every `_replace`, read only by its follow.
	var cover: String = ""
	## Written at the top of a tick and read by this bot's own think; `order_serial` moves when the plan, target or
	## leader changes.
	var order: Dictionary = {}
	var order_serial: int = 0
	var order_answered: int = 0
	## `target` is a Vector3, a leader's id or null.
	var order_refused: Dictionary = {}
	## The ordered target a teammate's claim sent this go_bag past: not a refusal, and the same order again does not
	## make it draw.
	var order_fell_from: Vector3 = Vector3.INF
	## On the bot's own record so that a think on a worker may write them.
	var order_counts: Dictionary = {}
	var order_refusals: Array[Dictionary] = []
	var index: int = -1
	var position_report_ms: int = -1000000
	var sighting_report_ms: int = -1000000
	var dead_noted: bool = false
	## A bot that dies again before it has thought has another life number, so the sweep notes that death too.
	var dead_life: int = -1
	## The most rounds (loaded plus reserve) seen per weapon: "a full load" for the ammunition fact.
	var full_load: Dictionary = {}
	var draws: int = 0
	var failures: int = 0


static func config_error(value: Variant) -> String:
	return PlanOptions.config_error(value)


func configure(value: bool) -> void:
	enabled = value


## A refusal leaves the director inactive and the bots as Explore has them.
func attach(director_host: DirectorHost, explore_director: ExploreDirector, destroy: Object) -> String:
	host = director_host
	explore = explore_director
	_bots.clear()
	_hubs.clear()
	_rows.clear()
	_teams.clear()
	_stamp_tick = -1
	_round = -1
	_clock_ms = 0
	_phase_now = -1
	bank.attach(director_host, destroy)
	defend.attach(director_host, bank)
	team_planner.attach(director_host, self, destroy)
	var refusal: String = BotPolicyDataLoader.load_plan_table(table)
	status = refusal if not refusal.is_empty() else "ready"
	if not refusal.is_empty():
		push_warning("Bot plans are off for this match (%s)" % refusal)
	return refusal


func mode_id() -> String:
	var state: Variant = host.bookkeeping() if host != null else null
	if state == null:
		return ""
	return Gametype.catalogue_id_for(int((state as RefCounted).call("gametype")))


func is_active() -> bool:
	return enabled and status == "ready" and explore != null and explore.is_active() and table.has_mode(mode_id())


func plan_of(id: String) -> String:
	var bot: BotPlan = _bots.get(id) as BotPlan
	return bot.plan if bot != null else ""


func temperament_of(id: String) -> Dictionary:
	var bot: BotPlan = _bots.get(id) as BotPlan
	return bot.temperament.duplicate() if bot != null else {}


func history_of(id: String) -> Array[Dictionary]:
	var bot: BotPlan = _bots.get(id) as BotPlan
	return bot.history.duplicate(true) if bot != null else ([] as Array[Dictionary])


func rng_seed_of(id: String) -> int:
	return _bot(id).rng.seed


func info(id: String) -> Dictionary:
	var bot: BotPlan = _bots.get(id) as BotPlan
	if bot == null:
		return {}
	return {
		"plan": bot.plan, "started_ms": bot.started_ms, "duration_ms": bot.duration_ms, "commit_ms": bot.commit_ms,
		"phase": bot.phase, "draws": bot.draws, "failures": bot.failures,
		"hold_spot": bot.hold_spot, "hold_offered": bot.hold_offered,
		"has_point": bot.has_point, "point": bot.point, "point_ms": bot.point_ms,
		"worked": bot.point_serial == bot.worked_serial, "offer_active": bot.offer_active, "focused": bot.focused,
		"point_kind": bot.point_kind, "offered_kind": bot.offered_kind, "offered_point": bot.offered_point,
		"leader": bot.leader, "follow_point": bot.follow_point, "follow_offered": bot.follow_offered,
		"quota_role": defend.role_of(id), "defend": defend.info(id),
	}


func team_positions_of(id: String) -> TeamPositions:
	var team: TeamChannels = _team_for(_bot(id))
	if team == null:
		return null
	_configure_team(team)
	return team.positions


func team_sightings_of(id: String) -> TeamSightings:
	var team: TeamChannels = _team_for(_bot(id))
	if team == null:
		return null
	_configure_team(team)
	return team.sightings


## A worker's think reads these fields; the one caller writes them after `_think_batch.settle()`, with no batch in
## flight, so a plain write is safe. A seat with no record (a human, a bot before its first think) gets no order.
func set_order(id: String, order: Dictionary, now: int, expires_ms: int) -> void:
	var bot: BotPlan = _bots.get(id) as BotPlan
	if bot == null:
		return
	if order.is_empty():
		bot.order = {}
		return
	var same: bool = not bot.order.is_empty() and now < int(bot.order.expires_ms) and PlanOrders.same_order(bot.order, order)
	if same:
		bot.order.expires_ms = expires_ms
		bot.order.role = str(order.role)
		bot.order.why = str(order.why)
		return
	bot.order = PlanOrders.kept_order(order, now, expires_ms)
	bot.order_serial += 1
	_order_count(bot, "issued", str(order.plan))


static func _same_target(a: Variant, b: Variant) -> bool:
	return PlanOrders.same_target(a, b)


func order_of(id: String) -> Dictionary:
	var bot: BotPlan = _bots.get(id) as BotPlan
	return _live_order(bot, _clock_ms).duplicate() if bot != null else {}


func order_figures() -> Dictionary:
	return PlanOrders.figures(_bots)


## Empty with the switches off or past `expires_ms`: the bot then draws as if it had none.
func _live_order(bot: BotPlan, now: int) -> Dictionary:
	if not (team_planner_orders or team_planner_defend) or not team_planner_on or bot.order.is_empty() or now >= int(bot.order.expires_ms):
		return {}
	return bot.order


func _order_for(bot: BotPlan, plan: String, now: int) -> Dictionary:
	var order: Dictionary = _live_order(bot, now)
	return order if not order.is_empty() and str(order.plan) == plan else {}


func _order_count(bot: BotPlan, what: String, plan: String) -> void:
	var key: String = what + ":" + plan
	if team_planner_defend and bank.role_of(bot.index) == BankRobberyDirector.DEFENDER:
		key = ORDER_DEFENDER_PREFIX + key
	bot.order_counts[key] = int(bot.order_counts.get(key, 0)) + 1


## The plan goes on as it would have with no order.
func _refuse_order(bot: BotPlan, order: Dictionary, reason: String, now: int) -> void:
	var plan: String = str(order.plan)
	bot.order_refused = {"plan": plan, "target": order.leader if plan == PLAN_FOLLOW else order.target, "refusal": reason, "ms": now, "side": bank.role_of(bot.index)}
	_order_count(bot, "refused", plan + ":" + reason)
	PlanOrders.keep_refusal(bot.order_refusals, bot.order_refused)


## Never for an order already answered or being done, which would have the bot draw every period. A bot that cannot
## be interrupted yet is asked again on its next think.
func _order_wants_redraw(id: String, bot: BotPlan, observation: RefCounted, brain: BotBrain, sighting: bool, now: int) -> bool:
	if bot.order_answered == bot.order_serial:
		return false
	var order: Dictionary = _live_order(bot, now)
	if order.is_empty() or now < bot.started_ms + bot.commit_ms or bank.busy(id) or bank.carrying(id):
		return false
	if sighting or bool(observation.contact) or bool(brain.memory.has_location):
		return false
	if _doing_order(id, bot, order):
		bot.order_answered = bot.order_serial
		return false
	_order_count(bot, "redraw", str(order.plan))
	return true


## A carrier cannot be asked to draw, and its escape began before any order could reach it, so a new escape order
## moves the walk to its zone with no draw, answered once.
func _answer_escape_order(id: String, bot: BotPlan, observation: RefCounted, now: int) -> void:
	if bot.order_answered == bot.order_serial:
		return
	var order: Dictionary = _order_for(bot, PLAN_ESCAPE, now)
	if order.is_empty() or not (order.target is Vector3):
		return
	bot.order_answered = bot.order_serial
	if bank.take_ordered_zone(id, order.target as Vector3, observation):
		_order_count(bot, "taken", PLAN_ESCAPE)
	else:
		_refuse_order(bot, order, ORDER_REFUSAL_TARGET_NOT_TAKEN, now)


func _doing_order(id: String, bot: BotPlan, order: Dictionary) -> bool:
	if bot.plan != str(order.plan):
		return false
	match bot.plan:
		PLAN_GO_BAG:
			return not (order.target is Vector3) or _same_target(bank.target_of(id), order.target) or _same_target(bot.order_fell_from, order.target)
		PLAN_FOLLOW:
			return bot.leader == str(order.leader)
		PLAN_HUNT:
			return not (order.target is Vector3) or _same_target(bot.point, order.target)
		PLAN_DEFEND:
			return not (order.target is Vector3) or _same_target(defend.zone_centre_of(id), order.target)
	return true


## In place of `ExploreDirector.update`, before the driver hands the observation's goal fields over.
func update(id: String, observation: RefCounted, brain: BotBrain, sighting: bool) -> void:
	if not is_active():
		var stale: BotPlan = _bots.get(id) as BotPlan
		if stale != null and not stale.plan.is_empty():
			_end_plan(id, stale, brain)
			stale.plan = ""
			stale.life = -1
		brain.clear_plan()
		if explore != null:
			explore.update(id, observation, brain, sighting)
		return
	if not bool(observation.self_alive):
		_note_dead(id)
		explore.update(id, observation, brain, sighting)
		return
	FrameProfiler.begin(&"bots/plans")
	var choose: bool = _step(id, observation, brain, sighting)
	FrameProfiler.end(&"bots/plans")
	explore.update(id, observation, brain, sighting, choose)


## Returns whether Explore may choose a cell this think.
func _step(id: String, observation: RefCounted, brain: BotBrain, sighting: bool) -> bool:
	var now: int = int(observation.host_time_ms)
	_sync_clock(now)
	var bot: BotPlan = _bot(id)
	if not bot.has_temperament:
		var stream := RandomNumberGenerator.new()
		stream.seed = PlanDraw.stream_seed(host.match_seed(), id, "temperament")
		bot.temperament = Temperament.draw(stream)
		bot.has_temperament = true
	var life: int = host.life_generation(id)
	if life != bot.life:
		bot.life = life
		_end_plan(id, bot, brain)
		bot.plan = ""
		bot.has_point = false
		bot.worked_serial = -1
		bot.shared_serial = -1
		bot.hold_blocked.clear()
	# After the life's own reset, so that what the bot perceives on its very first think is kept.
	_note_perception(bot, observation, now)
	var team: TeamChannels = _team_for(bot)
	if team != null and deaths_noted_by_sweep:
		_sweep_deaths()
	if team != null:
		_share(id, bot, team, observation, now)
		_note_shared(bot, team, id, now)
	var failed: String = ""
	var bank_done: bool = false
	if team != null and bank.active:
		defend.tick(int(observation.host_tick))
		defend.prepare(int(observation.host_tick))
		bank.release_dead_claims()
	if not bot.plan.is_empty():
		failed = _failed(bot, brain, now)
		if team != null and bank.active and (bot.plan == PLAN_GO_BAG or bot.plan == PLAN_ESCAPE):
			var outcome: String = bank.step(bot.plan, id, observation, brain, team.bag, now)
			if outcome == BankRobberyDirector.FAILED:
				failed = bot.plan
			elif outcome == BankRobberyDirector.DONE:
				bank_done = true
		elif team != null and bank.active and bot.plan == PLAN_DEFEND:
			var held: String = defend.step(id, observation, brain, team.bag, now, sighting, bot.temperament, not _order_for(bot, PLAN_DEFEND, now).is_empty())
			if held == BankDefendDirector.FAILED:
				failed = bot.plan
			elif held == BankDefendDirector.DONE:
				bank_done = true
	var redraw: bool = bot.plan.is_empty() or not failed.is_empty() or bank_done
	if not redraw and bot.plan == PLAN_ESCAPE:
		_answer_escape_order(id, bot, observation, now)
	if not redraw:
		if now >= bot.started_ms + bot.duration_ms and not (bank.active and bank.busy(id)):
			redraw = true
		elif bot.plan == PLAN_FOLLOW and _leader_gone(bot):
			redraw = true
		elif now >= bot.started_ms + bot.commit_ms and _phase_at(now).phase != bot.phase:
			redraw = true
		elif team != null and bank.active and bank.wants_redraw(id, bot.plan, now >= bot.started_ms + bot.commit_ms, team.bag):
			redraw = true
		elif bank.active and defend.wants_redraw(id):
			redraw = true
		elif bank.active and _order_wants_redraw(id, bot, observation, brain, sighting, now):
			redraw = true
	if redraw:
		if not failed.is_empty():
			bot.failures += 1
			var refused: Dictionary = _order_for(bot, failed, now)
			if not refused.is_empty():
				_refuse_order(bot, refused, BankRobberyDirector.REFUSAL_STEP_FAILED if failed == PLAN_GO_BAG else ORDER_REFUSAL_GOAL_FAILED, now)
		_replace(id, bot, observation, brain, sighting, now, failed)
	brain.set_plan(bot.plan, bot.temperament)
	match bot.plan:
		PLAN_HOLD:
			return false
		PLAN_HUNT:
			return _hunt(id, bot, observation, brain, sighting, now)
		PLAN_FOLLOW:
			return _follow(id, bot, observation, brain, sighting, now, team)
		PLAN_GO_BAG, PLAN_ESCAPE, PLAN_DEFEND:
			return false
	return true


func _replace(id: String, bot: BotPlan, observation: RefCounted, brain: BotBrain, sighting: bool, now: int, failed: String) -> void:
	# First, so a hold's withdrawal cannot take the offer the next plan has just made.
	_end_plan(id, bot, brain)
	bot.cover = ""
	var order: Dictionary = _live_order(bot, now)
	bot.order_answered = bot.order_serial
	var excluded: Array[String] = []
	if not failed.is_empty():
		excluded.append(failed)
	if bank.active and bank.team_safe_work:
		# A row is left out, not a generator call, so the stream moves alike.
		var side: TeamChannels = _team_for(bot)
		if side != null:
			bot.cover = bank.safe_worker(id, side.bag, observation.self_position)
		if not bot.cover.is_empty() and not excluded.has(PLAN_EXPLORE):
			excluded.append(PLAN_EXPLORE)
	var facts: Dictionary = facts_for(id, observation, brain, sighting)
	var rows: Array[Dictionary] = _rows_for_bot(bot)
	for attempt: int in MAX_START_ATTEMPTS:
		var picked: Dictionary = PlanDraw.draw(_without(rows, excluded), facts, bot.temperament, bot.rng)
		bot.draws += 1
		if picked.is_empty():
			break
		if not order.is_empty() and attempt == 0:
			_order_count(bot, "drawn", str(order.plan))
			if str(picked.plan) == str(order.plan):
				_order_count(bot, "followed", str(order.plan))
		var refused_before: int = bank.refusal_count
		if _start(id, bot, observation, brain, picked, now):
			return
		if not order.is_empty() and str(picked.plan) == str(order.plan):
			# Sound because thinks run one at a time.
			var named: bool = bank.refusal_count != refused_before and not bank.refusals.is_empty()
			_refuse_order(bot, order, str(bank.refusals.back().reason) if named else ORDER_REFUSAL_CANNOT_START, now)
		excluded.append(str(picked.plan))
	_start(id, bot, observation, brain, _fallback(), now)


static func _fallback() -> Dictionary:
	return {"plan": PLAN_EXPLORE, "duration_ms": FALLBACK_DURATION_MS, "commit_ms": FALLBACK_COMMIT_MS}


func _start(id: String, bot: BotPlan, observation: RefCounted, brain: BotBrain, picked: Dictionary, now: int) -> bool:
	var plan: String = str(picked.plan)
	if plan == PLAN_HOLD and not _begin_hold(id, bot, observation, brain, now):
		return false
	if plan == PLAN_FOLLOW and not _begin_follow(id, bot, observation, brain, now):
		return false
	if (plan == PLAN_GO_BAG or plan == PLAN_ESCAPE) and not _begin_bank(id, bot, observation, brain, plan, now):
		return false
	if plan == PLAN_DEFEND and not _begin_defend(id, bot, observation, brain, now):
		return false
	if plan == PLAN_HUNT:
		_take_ordered_point(bot, now)
	if plan == PLAN_HUNT and _fresh_unworked(bot, now):
		explore.drop_offer(id)
	bot.plan = plan
	bot.started_ms = now
	bot.duration_ms = int(picked.duration_ms)
	bot.commit_ms = int(picked.commit_ms)
	bot.phase = str(_phase_at(now).phase)
	bot.history.append({"plan": plan, "start_ms": now, "duration_ms": bot.duration_ms})
	if bot.history.size() > HISTORY_SIZE:
		bot.history.pop_front()
	if bank.active:
		var side: TeamChannels = _team_for(bot)
		if side != null:
			bank.stamp(id, side.bag)
		defend.stamp(id)
	return true


## Safe to call twice.
func _end_plan(id: String, bot: BotPlan, brain: BotBrain) -> void:
	match bot.plan:
		PLAN_HOLD:
			if bot.hold_offered:
				_withdraw_if(id, brain, KIND_HOLD, bot.hold_spot)
			bot.hold_offered = false
		PLAN_HUNT:
			if bot.offer_active:
				_withdraw_if(id, brain, bot.offered_kind, bot.offered_point)
			bot.offer_active = false
			if bot.focused:
				explore.clear_focus(id)
			bot.focused = false
		PLAN_FOLLOW:
			if bot.follow_offered:
				_withdraw_if(id, brain, KIND_TEAM_REPORT, bot.follow_point)
			bot.follow_offered = false
			bot.leader = ""
		PLAN_GO_BAG, PLAN_ESCAPE:
			bank.end(id, brain)
		PLAN_DEFEND:
			defend.end(id, brain)


func _withdraw_if(id: String, _brain: BotBrain, kind: String, point: Vector3) -> void:
	host.withdraw_goal_if(id, kind, point)


func _failed(bot: BotPlan, brain: BotBrain, now: int) -> String:
	var memory: RefCounted = brain.memory
	var ended: bool = not bool(memory.goal_active) and str(memory.goal_outcome) != ""
	match bot.plan:
		PLAN_HOLD:
			if bot.hold_offered and ended and str(memory.goal_kind) == KIND_HOLD and memory.goal_point == bot.hold_spot \
					and str(memory.goal_outcome) in ["unreachable", "abandoned"]:
				bot.hold_blocked[bot.hold_cell] = now + HOLD_BLOCK_MS
				return PLAN_HOLD
		PLAN_HUNT:
			if bot.offer_active and ended and str(memory.goal_kind) == bot.offered_kind and memory.goal_point == bot.offered_point \
					and str(memory.goal_outcome) == "unreachable":
				# Worked all the same: the point is not offered again.
				if bot.point_serial == bot.offered_serial:
					bot.worked_serial = bot.offered_serial
				bot.offer_active = false
				return PLAN_HUNT
		PLAN_FOLLOW:
			if bot.follow_offered and ended and str(memory.goal_kind) == KIND_TEAM_REPORT and memory.goal_point == bot.follow_point \
					and str(memory.goal_outcome) in ["unreachable", "abandoned"]:
				bot.follow_offered = false
				return PLAN_FOLLOW
	return ""


func _rows_for_bot(bot: BotPlan) -> Array[Dictionary]:
	var key: String = table.key_for(mode_id(), bank.role_of(bot.index) if bank.active else "")
	if not _rows.has(key):
		_rows[key] = table.rows_for(key)
	return _rows[key]


static func _without(rows: Array[Dictionary], excluded: Array[String]) -> Array[Dictionary]:
	if excluded.is_empty():
		return rows
	var out: Array[Dictionary] = []
	for row: Dictionary in rows:
		if str(row.plan) not in excluded:
			out.append(row)
	return out


## Each fact from what bot `id` may know; `enemies_known` is the bot's own perception only.
func facts_for(id: String, observation: RefCounted, brain: BotBrain, sighting: bool) -> Dictionary:
	var phase: Dictionary = _phase_at(int(observation.host_time_ms))
	var role: String = ""
	var bag_state: String = "unknown"
	var carrying: bool = false
	var quota: String = ""
	var order: Dictionary = {}
	if bank.active:
		var bot: BotPlan = _bot(id)
		role = bank.role_of(bot.index)
		carrying = bank.carrying(id)
		quota = defend.role_of(id)
		var side: TeamChannels = _team_for(bot)
		if side != null:
			bag_state = side.bag.state()
		order = _live_order(bot, int(observation.host_time_ms))
	return {
		"round_phase": str(phase.phase),
		"time_left_s": float(phase.time_left_s),
		"role": role,
		"bag_known_state": bag_state,
		"carrying": carrying,
		"quota_role": quota,
		"ammo_low": _ammo_low(id, observation),
		"health_low": _health_low(id),
		"teammates_alive": _teammates_alive(id),
		"enemies_known": 1 if (sighting or bool(brain.memory.has_location)) else 0,
		"order": str(order.get("plan", "")),
		"order_role": str(order.get("role", "")),
		"order_age_s": float(int(observation.host_time_ms) - int(order.issued_ms)) / 1000.0 if not order.is_empty() else 0.0,
	}


func _phase_at(now: int) -> Dictionary:
	if now == _phase_now and not _phase.is_empty():
		return _phase
	_phase = phase_now(now)
	_phase_now = now
	return _phase


## Touches no cache: the team planner's snapshot asks it, and must change nothing a bot's think reads.
func phase_now(now: int) -> Dictionary:
	var state: RefCounted = host.bookkeeping()
	var left: float = -1.0
	var limit_ms: int = int(state.get("time_limit_ms"))
	if limit_ms > 0:
		left = maxf(0.0, float(limit_ms - now) / 1000.0)
	var phase: String = "open"
	var rounds: Variant = host.round_rules()
	if rounds != null:
		var round_rules: RefCounted = rounds as RefCounted
		if int(round_rules.call("round_end_ms")) != RoundState.NO_ROUND_CLOCK and int(round_rules.call("next_round_start_ms")) == RoundState.NO_NEXT_ROUND:
			left = maxf(0.0, float(int(round_rules.call("round_end_ms")) - now) / 1000.0)
		if host.in_freeze_time():
			phase = "freeze"
		elif left >= 0.0 and left <= LATE_SECONDS:
			phase = "late"
	return {"phase": phase, "time_left_s": left}


func _ammo_low(id: String, observation: RefCounted) -> bool:
	var capacity: int = int(observation.ammo_capacity)
	if capacity <= 0:
		return false
	var bot: BotPlan = _bot(id)
	var participants: Dictionary = host.participant_table()
	var loadout: Variant = (participants[id] as RefCounted).get("loadout") if participants.has(id) else null
	var weapon: String = str((loadout as RefCounted).get("selected_weapon")) if loadout != null else ""
	var total: int = int(observation.ammo_loaded) + int(observation.ammo_reserve)
	var full: int = maxi(int(bot.full_load.get(weapon, capacity)), maxi(total, capacity))
	bot.full_load[weapon] = full
	return float(total) < AMMO_LOW_FRACTION * float(full)


func _health_low(id: String) -> bool:
	var participants: Dictionary = host.participant_table()
	if not participants.has(id):
		return false
	var target: Variant = (participants[id] as RefCounted).get("target")
	return target != null and float((target as RefCounted).get("health")) < HEALTH_LOW_BELOW


func _teammates_alive(id: String) -> int:
	var teams: Variant = host.team_state()
	if teams == null:
		return 0
	var ids: Array = host.roster_ids()
	var index: int = ids.find(id)
	if index < 0 or not TeamState.is_side((teams as TeamState).team_of(index)):
		return 0
	var state: RefCounted = host.bookkeeping()
	var alive: Dictionary = state.get("alive") as Dictionary
	var count: int = 0
	for other_index: int in ids.size():
		var other: String = ids[other_index]
		if other_index == index or not bool(alive.get(other, false)) or bool(state.call("is_held_out", other)):
			continue
		if (teams as TeamState).same_session_team(index, other_index):
			count += 1
	return count


## Only the bot's own perception, the fields the policy is handed.
func _note_perception(bot: BotPlan, observation: RefCounted, now: int) -> void:
	var point: Vector3 = Vector3.ZERO
	if bool(observation.visible_enemy):
		point = observation.visible_enemy_position
	elif bool(observation.contact):
		point = observation.contact_position
	else:
		return
	if not point.is_finite():
		return
	bot.has_point = true
	bot.point = point
	bot.point_ms = now
	bot.point_kind = KIND_CONTACT
	bot.point_serial += 1


func _fresh_unworked(bot: BotPlan, now: int) -> bool:
	return bot.has_point and bot.point_serial != bot.worked_serial and now - bot.point_ms < HUNT_MEMORY_MS


func _hunt(id: String, bot: BotPlan, observation: RefCounted, brain: BotBrain, sighting: bool, now: int) -> bool:
	var memory: RefCounted = brain.memory
	if bot.offer_active:
		var ended: bool = not bool(memory.goal_active) and str(memory.goal_outcome) != "" \
				and str(memory.goal_kind) == bot.offered_kind and memory.goal_point == bot.offered_point
		var lost: bool = not ended and not bool(memory.goal_active) and brain.goal_offer == null
		if ended or lost:
			if bot.point_serial == bot.offered_serial:
				bot.worked_serial = bot.offered_serial
			bot.offer_active = false
			_focus_on_worked_point(id, bot)
	var idle: bool = not sighting and not bool(observation.contact) and not bool(memory.has_location) and not bool(memory.goal_active)
	if _fresh_unworked(bot, now):
		if idle and not bot.offer_active and _no_foreign_offer(brain, memory):
			var here: Vector3 = observation.self_position
			if Vector2(bot.point.x - here.x, bot.point.z - here.z).length() < HUNT_ARRIVED_M:
				bot.worked_serial = bot.point_serial
				_focus_on_worked_point(id, bot)
			elif host.offer_goal(id, bot.point, bot.point_kind, false):
				bot.offer_active = true
				bot.offered_point = bot.point
				bot.offered_kind = bot.point_kind
				bot.offered_serial = bot.point_serial
	if not bot.focused and bot.has_point and bot.point_serial == bot.worked_serial and now - bot.point_ms < HUNT_MEMORY_MS:
		_focus_on_worked_point(id, bot)
	return not bot.offer_active


## False while a standing offer has not been finished: it is not the bot's to replace.
func _no_foreign_offer(brain: BotBrain, memory: RefCounted) -> bool:
	var offer: GoalOffer = brain.goal_offer
	if offer == null:
		return true
	if offer.finished_by(memory):
		brain.goal_offer = null
		return true
	return false


func _take_ordered_point(bot: BotPlan, now: int) -> void:
	var order: Dictionary = _order_for(bot, PLAN_HUNT, now)
	if order.is_empty() or not (order.target is Vector3):
		return
	bot.has_point = true
	bot.point = order.target
	bot.point_ms = now
	bot.point_kind = KIND_TEAM_REPORT
	bot.point_serial += 1
	_order_count(bot, "taken", PLAN_HUNT)


func _focus_on_worked_point(id: String, bot: BotPlan) -> void:
	if bot.point_serial != bot.worked_serial:
		return
	explore.set_focus(id, bot.point, HUNT_RADIUS_M)
	bot.focused = true


## One `randf` of the bot's plans stream is spent whatever happens.
func _begin_hold(id: String, bot: BotPlan, observation: RefCounted, brain: BotBrain, now: int) -> bool:
	var roll: float = bot.rng.randf()
	var graph: ExploreCellGraph = explore.graph
	var position: Vector3 = observation.self_position
	var island: int = explore.island_of_position(position)
	if graph == null or island < 0:
		return false
	var from_cell: Vector2i = graph.resolve_cell(island, position)
	if from_cell == ExploreCellGraph.NO_CELL:
		return false
	var wanted: Dictionary = _hold_cells(graph, island)
	var reach: Dictionary = graph.distances_from(from_cell, island, HOLD_RANGE_M)
	var memory: RefCounted = brain.memory
	var list: Array = []
	for cell: Variant in wanted:
		if not reach.has(cell):
			continue
		if bot.hold_blocked.has(cell) and int(bot.hold_blocked[cell]) > now:
			continue
		# The policy ignores an offer identical to the goal it has just finished.
		var spot: Vector3 = graph.anchor(cell as Vector2i, island)
		if str(memory.goal_outcome) != "" and str(memory.goal_kind) == KIND_HOLD and memory.goal_point == spot:
			continue
		list.append([float(reach[cell]), cell])
	if list.is_empty():
		return false
	HoldSpots.sort_nearest_first(list)
	var cell_picked: Vector2i = HoldSpots.pick(list, roll)
	var anchor: Vector3 = graph.anchor(cell_picked, island)
	explore.drop_offer(id)
	if not host.offer_goal(id, anchor, KIND_HOLD, true):
		return false
	bot.hold_spot = anchor
	bot.hold_cell = cell_picked
	bot.hold_offered = true
	return true


## Authored map item cells count even when taken (the spot is where the map put it); a dropped weapon's never does.
func _hold_cells(graph: ExploreCellGraph, island: int) -> Dictionary:
	var out: Dictionary = _hubs_of(graph, island).duplicate()
	var items: Variant = host.item_service()
	if items != null:
		var registry: Variant = (items as Object).get("registry")
		if registry != null:
			for record: Dictionary in (registry as RefCounted).call("all"):
				if str(record.origin_kind) != WorldItemRegistry.ORIGIN_MAP:
					continue
				var at: Vector3 = SourceSpace.godot_point(record.origin as Vector3)
				var cell: Vector2i = HoldSpots.item_cell(at, graph.cell_size)
				if graph.has_cell(cell, island):
					out[cell] = true
	return out


func _hubs_of(graph: ExploreCellGraph, island: int) -> Dictionary:
	if _hubs.has(island):
		return _hubs[island]
	var ranked: Array = []
	for cell: Vector2i in graph.cells_on_island(island):
		ranked.append([graph.neighbours(cell, island).size(), cell])
	var hubs: Dictionary = HoldSpots.hubs(ranked)
	_hubs[island] = hubs
	return hubs


## One `randf` is spent whatever happens, so the stream moves alike whatever the roster.
func _begin_follow(id: String, bot: BotPlan, observation: RefCounted, brain: BotBrain, now: int) -> bool:
	var roll: float = bot.rng.randf()
	var team: TeamChannels = _team_for(bot)
	if team == null:
		return false
	var positions: TeamPositions = team.positions
	var ids: Array = host.roster_ids()
	var teams: TeamState = host.team_state()
	var state: RefCounted = host.bookkeeping()
	var alive: Dictionary = state.get("alive") as Dictionary
	var candidates: Array[String] = []
	for other_index: int in ids.size():
		var other: String = ids[other_index]
		if other_index == bot.index or not bool(alive.get(other, false)) or bool(state.call("is_held_out", other)):
			continue
		if teams.same_session_team(bot.index, other_index) and positions.has(other):
			candidates.append(other)
	if candidates.is_empty():
		return false
	bot.leader = candidates[mini(int(roll * float(candidates.size())), candidates.size() - 1)]
	var order: Dictionary = _order_for(bot, PLAN_FOLLOW, now)
	var ordered: String = str(order.get("leader", ""))
	if not ordered.is_empty() and host.human_roster().has(ordered):
		# A human files no position on the channels, so a human cannot lead.
		_refuse_order(bot, order, ORDER_REFUSAL_LEADER_HUMAN, now)
		ordered = ""
	elif not ordered.is_empty() and not candidates.has(ordered):
		_refuse_order(bot, order, ORDER_REFUSAL_LEADER_UNHEARD, now)
		ordered = ""
	if not ordered.is_empty():
		bot.leader = ordered
		_order_count(bot, "taken", PLAN_FOLLOW)
	elif not bot.cover.is_empty():
		if not candidates.has(bot.cover):
			bot.leader = ""
			return false
		bot.leader = bot.cover
	elif bank.active and bank.role_of(bot.index) == BankRobberyDirector.ROBBER:
		var nearest: String = bank.leader_for(candidates, positions, team.bag, observation.self_position)
		if not nearest.is_empty():
			bot.leader = nearest
	bot.follow_offered = false
	bot.follow_replan_ms = now
	explore.drop_offer(id)
	_choose_follow_point(id, bot, observation, brain, team)
	if not bot.follow_offered:
		bot.leader = ""
		return false
	return true


func _follow(id: String, bot: BotPlan, observation: RefCounted, brain: BotBrain, sighting: bool, now: int, team: TeamChannels) -> bool:
	if now - bot.follow_replan_ms >= FOLLOW_REPLAN_MS or now < bot.follow_replan_ms:
		var memory: RefCounted = brain.memory
		if not sighting and not bool(observation.contact) and not bool(memory.has_location):
			bot.follow_replan_ms = now
			_choose_follow_point(id, bot, observation, brain, team)
	return false


## From the leader's DELAYED position only, nothing live.
func _choose_follow_point(id: String, bot: BotPlan, observation: RefCounted, brain: BotBrain, team: TeamChannels) -> void:
	if team == null:
		return
	var seen: Dictionary = team.positions.latest(bot.leader)
	if seen.is_empty():
		return
	var here: Vector3 = observation.self_position
	var leader_at: Vector3 = seen.position
	if team_planner_orders and team_planner_on and bank.active and team.bag.carrier_id() == bot.leader:
		leader_at = _carrier_by_now(seen)
	var target: Vector3 = FollowPoint.choose(leader_at, float(seen.yaw), here, FOLLOW_CHOOSE_MIN_M, FOLLOW_CHOOSE_MAX_M)
	if bank.active:
		target = bank.clear_of_blast(target)
	if bot.follow_offered:
		var standing: GoalOffer = brain.goal_offer
		if standing != null and standing.is_offer(KIND_TEAM_REPORT, bot.follow_point):
			var placed: bool = Vector2(target.x - here.x, target.z - here.z).length() < 0.01
			if placed or Vector2(target.x - bot.follow_wanted.x, target.z - bot.follow_wanted.z).length() < FOLLOW_KEEP_M:
				return
	var goal: Vector3 = target
	if bank.active:
		goal = _follow_place(bot, target, seen.position as Vector3)
	if host.offer_goal(id, goal, KIND_TEAM_REPORT, true):
		bot.follow_point = goal
		bot.follow_wanted = target
		bot.follow_offered = true


## A carrier's last report is `delay_ms` old, a whole escort band at a run, so it is reckoned on along its facing.
## A stopped carrier is overshot until the next report.
func _carrier_by_now(seen: Dictionary) -> Vector3:
	var yaw: float = float(seen.yaw)
	var age_s: float = minf(float(_clock_ms - int(seen.time_ms)) / 1000.0, FOLLOW_RECKON_MAX_S)
	return (seen.position as Vector3) + Vector3(-sin(yaw), 0.0, -cos(yaw)) * FOLLOW_RECKON_MPS * maxf(age_s, 0.0)


## `FollowPoint.choose` asks nothing of the map, and many of its points are where no route can end, so the point is
## pulled towards the leader until one can.
func _follow_place(bot: BotPlan, wanted: Vector3, leader: Vector3) -> Vector3:
	var counting: bool = team_planner_orders and team_planner_on
	for share: float in FOLLOW_PULLS:
		var place: Vector3 = bank.clear_of_blast(wanted.lerp(leader, share))
		if bank.is_route_place(place):
			if share > 0.0 and counting:
				_order_count(bot, "moved", PLAN_FOLLOW)
			return place
	if counting:
		_order_count(bot, "no_place", PLAN_FOLLOW)
	return wanted


## That a teammate died is a public match fact, like the score.
func _leader_gone(bot: BotPlan) -> bool:
	var state: RefCounted = host.bookkeeping()
	return not bool((state.get("alive") as Dictionary).get(bot.leader, false)) or bool(state.call("is_held_out", bot.leader))


## An escape spends one `randf` (the zone draw) even when it cannot start; go_bag draws nothing.
func _begin_bank(id: String, bot: BotPlan, observation: RefCounted, brain: BotBrain, plan: String, now: int) -> bool:
	var roll: float = bot.rng.randf() if plan == PLAN_ESCAPE else 0.0
	var side: TeamChannels = _team_for(bot)
	if side == null or not bank.active:
		return false
	explore.drop_offer(id)
	var order: Dictionary = _order_for(bot, plan, now)
	var ordered: Variant = order.get("target")
	var refused_before: int = bank.refusal_count
	bot.order_fell_from = Vector3.INF
	if plan == PLAN_GO_BAG:
		if not bank.begin_go_bag(id, observation, brain, side.bag, now, ordered):
			return false
	elif not bank.begin_escape(id, observation, brain, now, roll, ordered):
		return false
	if ordered is Vector3:
		if _same_target(bank.target_of(id), ordered):
			_order_count(bot, "taken", plan)
		elif plan == PLAN_GO_BAG and _fell_through_a_claim(refused_before):
			bot.order_fell_from = ordered
			_order_count(bot, "fell_through", plan)
		else:
			_refuse_order(bot, order, ORDER_REFUSAL_TARGET_NOT_TAKEN, now)
	return true


func _fell_through_a_claim(refused_before: int) -> bool:
	var moved: int = bank.refusal_count - refused_before
	if moved <= 0 or moved > bank.refusals.size():
		return false
	return str(bank.refusals[bank.refusals.size() - moved].reason) == BankRobberyDirector.REFUSAL_BLOCKER_CLAIMED


## One `randf` (the first post) is spent even when the plan cannot start.
func _begin_defend(id: String, bot: BotPlan, observation: RefCounted, brain: BotBrain, now: int) -> bool:
	var roll: float = bot.rng.randf()
	var side: TeamChannels = _team_for(bot)
	if side == null or not bank.active:
		return false
	explore.drop_offer(id)
	var order: Dictionary = _order_for(bot, PLAN_DEFEND, now)
	var ordered: Variant = order.get("target")
	if not defend.begin(id, observation, brain, side.bag, now, roll, ordered):
		return false
	if ordered is Vector3:
		if _same_target(defend.zone_centre_of(id), ordered):
			_order_count(bot, "taken", PLAN_DEFEND)
		else:
			_refuse_order(bot, order, ORDER_REFUSAL_TARGET_NOT_TAKEN, now)
	return true


func _team_for(bot: BotPlan) -> TeamChannels:
	var teams: Variant = host.team_state()
	if teams == null or bot.index < 0:
		return null
	var side: int = (teams as TeamState).team_of(bot.index)
	var record: TeamChannels = _teams.get(side) as TeamChannels
	if record == null:
		if not TeamState.is_side(side):
			return null
		var delay: int = explore.delay_ms if explore != null else TeamPositions.DEFAULT_DELAY_MS
		record = TeamChannels.new()
		record.positions = TeamPositions.new(delay)
		record.sightings = TeamSightings.new(delay)
		record.bag = TeamBagKnowledge.new(delay)
		record.bag.reset(bank.facts.pedestal_points())
		_teams[side] = record
		_configure_team(record)
	return record


func _configure_team(team: TeamChannels) -> void:
	var delay: int = explore.delay_ms if explore != null else TeamPositions.DEFAULT_DELAY_MS
	team.positions.delay_ms = delay
	team.sightings.delay_ms = delay
	team.bag.delay_ms = delay
	var share: bool = table.shares_enemy_sightings(mode_id())
	if team.sightings.enabled != share:
		team.sightings.set_enabled(share)


## Delivers once per session tick: a second delivery of the same instant hands over nothing new. A report due at once
## (a delay of 0) makes the next think deliver again.
func _share(id: String, bot: BotPlan, team: TeamChannels, observation: RefCounted, now: int) -> void:
	var tick: int = int(observation.host_tick)
	var delay: int = explore.delay_ms if explore != null else TeamPositions.DEFAULT_DELAY_MS
	var stamped: bool = tick == _stamp_tick and now == _stamp_ms and delay == _stamp_delay
	if not stamped:
		for side: Variant in _teams:
			_configure_team(_teams[side] as TeamChannels)
	if bot.dead_noted:
		bot.dead_noted = false
		team.sightings.mark_alive(id)
		team.bag.mark_alive(id)
	if now - bot.position_report_ms >= POSITION_REPORT_MS or now < bot.position_report_ms:
		bot.position_report_ms = now
		team.positions.report(id, observation.self_position, float(observation.self_aim_yaw), now)
		stamped = stamped and delay > 0
	if bool(observation.visible_enemy) and (now - bot.sighting_report_ms >= SIGHTING_REPORT_MS or now < bot.sighting_report_ms):
		bot.sighting_report_ms = now
		team.sightings.report(id, str(observation.visible_enemy_id), observation.visible_enemy_position, now)
		stamped = stamped and delay > 0
	if bank.active and bank.note(id, observation, team.bag, now):
		stamped = stamped and delay > 0
	if stamped:
		return
	_stamp_tick = tick
	_stamp_ms = now
	_stamp_delay = delay
	for side: Variant in _teams:
		var record: TeamChannels = _teams[side]
		record.positions.deliver(now)
		if not record.sightings.deliver(now).is_empty():
			record.serial += 1
		record.bag.deliver(now)


## Skipped until the side delivers again: the answer changes only then, or on a reset.
func _note_shared(bot: BotPlan, team: TeamChannels, id: String, now: int) -> void:
	if bot.shared_serial == team.serial:
		return
	bot.shared_serial = team.serial
	var report: Dictionary = team.sightings.freshest(now, SHARED_SIGHTING_MAX_AGE_MS, id)
	if report.is_empty():
		return
	var seen_ms: int = int(report.time_ms)
	if bot.has_point and seen_ms <= bot.point_ms:
		return
	if str(report.enemy) == bot.shared_enemy and seen_ms == bot.shared_ms:
		return
	bot.shared_enemy = str(report.enemy)
	bot.shared_ms = seen_ms
	bot.has_point = true
	bot.point = report.position
	bot.point_ms = seen_ms
	bot.point_kind = KIND_TEAM_REPORT
	bot.point_serial += 1


func _sweep_deaths() -> void:
	var alive: Dictionary = host.alive_table()
	var lives: Dictionary = host.life_generation_table()
	for id: String in _bots:
		if bool(alive.get(id, false)):
			continue
		var bot: BotPlan = _bots[id]
		if bot.dead_noted and bot.dead_life == int(lives.get(id, 0)):
			continue
		_note_dead(id)


## Once per death; with `deaths_noted_by_sweep`, once per life, so a death in a life the bot never thought in counts.
func _note_dead(id: String) -> void:
	var bot: BotPlan = _bot(id)
	var life: int = host.life_generation(id)
	if bot.dead_noted and (not deaths_noted_by_sweep or bot.dead_life == life):
		return
	var team: TeamChannels = _team_for(bot)
	if team == null:
		return
	bot.dead_noted = true
	bot.dead_life = life
	deaths_noted += 1
	team.sightings.mark_dead(id)
	team.positions.forget(id)
	team.bag.mark_dead(id)
	if bank.active:
		bank.on_dead(id, team.bag, host.elapsed_ms())
		defend.on_dead(id)


## A new round, or a restarted match (the clock ran backwards), draws every plan afresh.
func _sync_clock(now: int) -> void:
	var rewound: bool = now < _clock_ms
	_clock_ms = now
	var rounds: Variant = host.round_rules()
	var round_index: int = int((rounds as RefCounted).call("round_index")) if rounds != null else -1
	if rewound or round_index != _round or not bank.synced:
		_round = round_index
		var brains: Dictionary = host.brain_table()
		for id: String in _bots:
			var bot: BotPlan = _bots[id]
			# Ending reads nothing of the brain, so a bot whose brain is gone is ended all the same.
			var brain: Variant = brains.get(id)
			_end_plan(id, bot, brain as BotBrain if brain is BotBrain else BotBrain.new())
			bot.plan = ""
			bot.has_point = false
			bot.worked_serial = -1
			bot.shared_serial = -1
			bot.shared_ms = -1
			bot.position_report_ms = -1000000
			bot.sighting_report_ms = -1000000
			bot.hold_blocked.clear()
			bot.order = {}
			bot.order_refused = {}
			bot.order_answered = bot.order_serial
		# After the plans have given back what they hold.
		bank.sync(round_index)
		defend.sync(round_index)
		for side: Variant in _teams:
			(_teams[side] as TeamChannels).positions.clear()
			(_teams[side] as TeamChannels).sightings.clear()
			(_teams[side] as TeamChannels).bag.reset(bank.facts.pedestal_points())


func _bot(id: String) -> BotPlan:
	var bot: BotPlan = _bots.get(id) as BotPlan
	if bot == null:
		bot = BotPlan.new()
		bot.rng.seed = PlanDraw.stream_seed(host.match_seed(), id, "plans")
		bot.index = host.roster_ids().find(id)
		_bots[id] = bot
	return bot
