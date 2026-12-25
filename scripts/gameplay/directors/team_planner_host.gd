extends RefCounted
## The port's robbery planner advises unless orders or defence are enabled. Its rolls
## leave bot streams untouched. Only waiting mode, restart and teardown join the task.

const DirectorHost = preload("res://scripts/gameplay/contracts/director_host.gd")
const TeamPlanner = preload("res://scripts/domain/ai/team_planner.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const PlanDraw = preload("res://scripts/domain/ai/plan_draw.gd")
const TeamBagKnowledge = preload("res://scripts/domain/ai/team_bag_knowledge.gd")
const TeamPositions = preload("res://scripts/domain/ai/team_positions.gd")
const TeamPlannerRows = preload("res://scripts/domain/ai/team_planner_rows.gd")
const BankRobberyDirector = preload("res://scripts/gameplay/directors/bank_robbery_director.gd")

const PLANNER_WORKER: int = 0
const PLANNER_INLINE: int = 1
const PLANNER_WORKER_WAITING: int = 2
const MODE_NAMES: Dictionary = {"worker": PLANNER_WORKER, "inline": PLANNER_INLINE, "worker_waiting": PLANNER_WORKER_WAITING}

const PERIOD_MS: int = 1500
## A tenth of a second at 60 Hz, ample for a worker on an idle machine, and the same for every mode so that they
## apply at the same tick.
const APPLY_DELAY_TICKS: int = 6
const LOG_KEEP: int = 256
## `PlanDirector.SHARED_SIGHTING_MAX_AGE_MS`, restated since the plan director preloads this file.
const SIGHTING_MAX_AGE_MS: int = 30000
const SIDES: Array[int] = [TeamState.TEAM_RED, TeamState.TEAM_BLUE]
const ORDER_EXPIRES_PERIODS: int = 4
## The nearest an event brings a side's snapshot after its last (half a second at 60 Hz).
const EVENT_SPACING_TICKS: int = 30
const DOCTRINE_RANDOM: String = "random"

var mode: int = PLANNER_WORKER
## A test seam in place of `TeamPlanner.decide`, on whatever thread `decide` would run on.
var decide_seam: Callable = Callable()
## Since this object was made, across restarts; timed by the clock, so they read the same with the profiler off.
## The keys are described in the design document.
var figures: Dictionary = {
	"snapshots": 0, "applied": 0, "late_results": 0, "skipped_periods": 0, "main_us": 0, "worker_us": 0,
	"not_ready_periods": 0, "stale_dropped": 0, "waits": 0, "wait_us": 0, "teardown_waits": 0,
	"main_us_peak": 0, "worker_us_peak": 0, "event_periods": 0, "map_reads": 0, "map_us_peak": 0,
}

var host: DirectorHost = null
var _period: int = 90
## The lab's ablation: strategy names whose orders reach the bots, `[]` for all of them.
var orders_only: Array = []

## side -> Job
var _jobs: Dictionary = {}
## A large number while no job is due, so most ticks are one comparison.
var _next_due: int = 0x7FFFFFFFFFFFFFFF
var _applied: Dictionary = {}
var _applied_round: Dictionary = {}
var _log: Array[Dictionary] = []
## Pedestal index -> {entity: true}: an enclosure is dropped when a breakable breaks, and the planner still has to
## know what was there.
var _blockers: Dictionary = {}
var _blockers_round: int = -2
## Per slot of `SIDES`; -1 until the first tick sets them.
var _clock: Array[int] = [-1, -1]
var _last_snapshot: Array[int] = [-1000000, -1000000]
var _snapshots_of: Dictionary = {}
var _snapshots_round: int = -2
var _map_round: int = -2
var _points := PackedVector3Array()
var _zones: Array = []
## Orders only. They outlast a round, since every round starts the map alike; `_exit_next` is 0 for the points, then
## 1 + a pedestal.
var _exits := PackedByteArray()
var _exit_points := PackedInt32Array()
var _exit_next: int = 0
var _plans: Object = null
## A test hands a stand-in.
var _owner: Object = null
var _destroy_director: Object = null
var _bank: BankRobberyDirector = null
## What events watch; `_event_slot` is -1 until a snapshot has said which side robs.
var _event_slot: int = -1
var _event_bag: TeamBagKnowledge = null
var _seen_epoch: int = 0
var _seen_state: String = ""
var _seen_dead: String = ""
## `_doctrine_recent` is role -> its last two rounds' doctrines, whichever side played them; `_doctrines` stays across
## a reset as the log does.
var _doctrine_round: Dictionary = {}
var _doctrine_now: Dictionary = {}
var _doctrine_recent: Dictionary = {}
var _doctrines: Array[Dictionary] = []
## Vector2i(round, side) -> the newest `read_switches`.
var _read_switches: Dictionary = {}


## The task touches this object and nothing else.
class Job:
	extends RefCounted
	var side: int = 0
	var round_index: int = -1
	var from_tick: int = 0
	var due_tick: int = 0
	var task: int = -1
	var snapshot: Dictionary = {}
	var previous: Dictionary = {}
	var roll_seed: int = 0
	var seam: Callable = Callable()
	var result: Dictionary = {}
	var worker_us: int = 0

	func run() -> void:
		var began: int = Time.get_ticks_usec()
		if seam.is_valid():
			result = seam.call(snapshot, previous, roll_seed) as Dictionary
		else:
			result = TeamPlanner.decide(snapshot, previous, roll_seed)
		worker_us = Time.get_ticks_usec() - began


## The period is read here, once.
func attach(director_host: DirectorHost, plans: Object, destroy: Object) -> void:
	reset()
	host = director_host
	_owner = plans
	_destroy_director = destroy
	_period = maxi(roundi(float(PERIOD_MS) * float(Engine.physics_ticks_per_second) / 1000.0), 2 * (APPLY_DELAY_TICKS + 1))


## Waits for what is running and forgets the match; the figures and the log stay.
func reset() -> void:
	for side: Variant in _jobs:
		var job: Job = _jobs[side]
		if job.task >= 0:
			if not WorkerThreadPool.is_task_completed(job.task):
				figures.teardown_waits += 1
			WorkerThreadPool.wait_for_task_completion(job.task)
	_jobs.clear()
	_next_due = 0x7FFFFFFFFFFFFFFF
	_applied.clear()
	_applied_round.clear()
	_blockers.clear()
	_blockers_round = -2
	_clock = [-1, -1]
	_last_snapshot = [-1000000, -1000000]
	_snapshots_of.clear()
	_snapshots_round = -2
	_map_round = -2
	_exits = PackedByteArray()
	_plans = null
	_bank = null
	_event_slot = -1
	_event_bag = null
	_doctrine_round.clear()
	_doctrine_now.clear()
	_doctrine_recent.clear()


## The session may be freed in ways that skip its own teardown, and a job dies with this object, so a running task is
## waited for here whatever the way. Inline: a RefCounted has no `self` to call a method on once it is being deleted.
func _notification(what: int) -> void:
	if what != NOTIFICATION_PREDELETE:
		return
	for side: Variant in _jobs:
		var job: Job = _jobs[side]
		if job.task >= 0:
			WorkerThreadPool.wait_for_task_completion(job.task)


## At the top of a tick, main thread, while `team_planner_on`.
func on_tick() -> void:
	if host == null:
		return
	var tick: int = int(host.counter_table().ticks)
	if _clock[0] < 0:
		_start_clock(tick)
	if _event_slot >= 0 and bool(_plans.get(&"team_planner_orders")):
		_check_events(tick)
	# One snapshot a tick: the side that also wants this tick finds its clock still due on the next.
	var slot: int = -1
	if tick >= _clock[0]:
		slot = 0
	elif tick >= _clock[1]:
		slot = 1
	if slot < 0 and tick < _next_due:
		return
	FrameProfiler.begin(&"bots/planner")
	var began: int = Time.get_ticks_usec()
	if tick >= _next_due:
		_apply_due(tick)
	if slot >= 0:
		_clock[slot] = tick + _period
		if _start_period(slot, tick):
			_last_snapshot[slot] = tick
	var spent: int = Time.get_ticks_usec() - began
	figures.main_us += spent
	figures.main_us_peak = maxi(int(figures.main_us_peak), spent)
	FrameProfiler.end(&"bots/planner")


## Each side's first snapshot, on the multiples of the period and half a period past them.
func _start_clock(tick: int) -> void:
	_plans = _owner
	_bank = _plans.get(&"bank") as BankRobberyDirector
	_clock[0] = tick + (_period - tick % _period) % _period
	_clock[1] = tick + (_period + _period / 2 - tick % _period) % _period


## An event moves the robbing side's clock nearer, and is then seen; most ticks it is only the comparisons.
func _check_events(tick: int) -> void:
	var state: String = _event_bag.state()
	var carrier: String = _event_bag.carrier_id()
	var dead: String = ""
	if not carrier.is_empty() and not bool(host.alive_table().get(carrier, false)):
		dead = carrier
	if _bank.claim_epoch == _seen_epoch and state == _seen_state and dead == _seen_dead:
		return
	_seen_epoch = _bank.claim_epoch
	_seen_state = state
	_seen_dead = dead
	var soonest: int = maxi(tick, _last_snapshot[_event_slot] + EVENT_SPACING_TICKS)
	if soonest < _clock[_event_slot]:
		_clock[_event_slot] = soonest
		figures.event_periods += 1


## Whether a snapshot was taken.
func _start_period(slot: int, tick: int) -> bool:
	var side: int = SIDES[slot]
	var plans: Object = _plans
	var bank: BankRobberyDirector = _bank
	# The planner is inactive outside Bank Robbery, and for a table that is off.
	if not bank.active or not bool(plans.call(&"is_active")):
		return false
	if _jobs.has(side):
		figures.skipped_periods += 1
		return false
	var round_now: int = _round_index()
	var team: Variant = (plans.get(&"_teams") as Dictionary).get(side)
	if team == null or int(plans.get(&"_round")) != round_now:
		figures.not_ready_periods += 1
		return false
	var job := Job.new()
	job.side = side
	job.round_index = round_now
	job.from_tick = tick
	job.due_tick = tick + APPLY_DELAY_TICKS
	job.snapshot = take_snapshot(side, tick)
	if _applied.has(side) and int(_applied_round[side]) == round_now:
		job.previous = (_applied[side] as Dictionary).duplicate(true)
	job.roll_seed = _roll_seed(side, round_now, _count_snapshot(side, round_now))
	if str(job.snapshot.role) == BankRobberyDirector.ROBBER:
		_event_slot = slot
		_event_bag = (team as RefCounted).get(&"bag") as TeamBagKnowledge
		_seen_epoch = bank.claim_epoch
		_seen_state = str(job.snapshot.bag.state)
		var carrier: String = str(job.snapshot.bag.carrier)
		var gone: bool = not carrier.is_empty() and not bool(host.alive_table().get(carrier, false))
		_seen_dead = carrier if gone else ""
	elif _event_slot == slot:
		_event_slot = -1
	job.seam = decide_seam
	figures.snapshots += 1
	_jobs[side] = job
	_next_due = mini(_next_due, job.due_tick)
	if mode == PLANNER_INLINE:
		job.run()
	else:
		job.task = WorkerThreadPool.add_task(Callable(job, "run"), false, "team planner")
	return true


## Before this one.
func _count_snapshot(side: int, round_index: int) -> int:
	if _snapshots_round != round_index:
		_snapshots_round = round_index
		_snapshots_of.clear()
	var count: int = int(_snapshots_of.get(side, 0))
	_snapshots_of[side] = count + 1
	return count


## The stream of one side's one period: nothing else draws from it, and no bot's stream moves.
func _roll_seed(side: int, round_index: int, period: int) -> int:
	return PlanDraw.stream_seed(host.match_seed(), "team_planner:%d:%d:%d" % [side, round_index, period], "roll")


func _apply_due(tick: int) -> void:
	var next: int = 0x7FFFFFFFFFFFFFFF
	for side: int in SIDES:
		var job: Job = _jobs.get(side) as Job
		if job == null:
			continue
		if tick >= job.due_tick and _take_result(job):
			_jobs.erase(side)
			_finish(job, tick)
		elif tick >= job.due_tick:
			# Still running: ask again next tick.
			next = mini(next, tick + 1)
		else:
			next = mini(next, job.due_tick)
	_next_due = next


## Whether the job's result is in hand now. Waits only in PLANNER_WORKER_WAITING.
func _take_result(job: Job) -> bool:
	if job.task < 0:
		return true
	if mode == PLANNER_WORKER_WAITING and not WorkerThreadPool.is_task_completed(job.task):
		var began: int = Time.get_ticks_usec()
		WorkerThreadPool.wait_for_task_completion(job.task)
		figures.waits += 1
		figures.wait_us += Time.get_ticks_usec() - began
		job.task = -1
		return true
	if not WorkerThreadPool.is_task_completed(job.task):
		figures.late_results += 1
		return false
	# A finished task's wait does not block; it is what hands the pool's record back.
	WorkerThreadPool.wait_for_task_completion(job.task)
	job.task = -1
	return true


func _finish(job: Job, tick: int) -> void:
	figures.worker_us += job.worker_us
	figures.worker_us_peak = maxi(int(figures.worker_us_peak), job.worker_us)
	if job.round_index != _round_index():
		figures.stale_dropped += 1
		return
	_applied[job.side] = job.result
	_applied_round[job.side] = job.round_index
	figures.applied += 1
	_log.append({
		"tick": tick, "snapshot_tick": job.from_tick, "side": job.side, "round": job.round_index,
		"strategy": str(job.result.get("strategy", "")), "orders": job.result.get("orders", {}), "why": str(job.result.get("why", "")),
		"backoffs": (job.result.get("backoffs", []) as Array).size(), "doctrine": str(job.snapshot.get("doctrine", "")),
		"pedestal": int(job.result.get("pedestal", -1)), "zone": int(job.result.get("zone", -1)),
	})
	if job.result.has("read_switches"):
		_read_switches[Vector2i(job.round_index, job.side)] = int(job.result.read_switches)
	if not orders_only.is_empty():
		_log.back()["written"] = orders_only.has(str(job.result.get("strategy", "")))
	if _log.size() > LOG_KEEP:
		_log.pop_front()
	if bool(_plans.get(&"team_planner_orders")) or bool(_plans.get(&"team_planner_defend")):
		_write_orders(job)


## A member with no order now loses its old one. A worker's think reads this, but at the top of a tick, after
## `_think_batch.settle()`, no batch is in flight, so a plain write is safe.
func _write_orders(job: Job) -> void:
	var now: int = host.elapsed_ms()
	var expires: int = now + ORDER_EXPIRES_PERIODS * PERIOD_MS
	var orders: Dictionary = job.result.get("orders", {}) as Dictionary
	if not orders_only.is_empty() and not orders_only.has(str(job.result.get("strategy", ""))):
		orders = {}
	var switch: StringName = &"team_planner_orders" if str(job.snapshot.role) == BankRobberyDirector.ROBBER else &"team_planner_defend"
	if not bool(_plans.get(switch)):
		orders = {}
	for member: Dictionary in job.snapshot.members:
		var id: String = str(member.id)
		_plans.call(&"set_order", id, orders.get(id, {}) as Dictionary, now, expires)


func _round_index() -> int:
	var rules: Variant = host.round_rules()
	return int((rules as RefCounted).call("round_index")) if rules != null else -1


## Deep plain data sharing no reference with a live object (keys in the design document). Only team knowledge, and
## no enemy's live state. Assumes the side's channels exist.
func take_snapshot(side: int, tick: int) -> Dictionary:
	var plans: Object = _owner
	var bank: BankRobberyDirector = plans.get(&"bank") as BankRobberyDirector
	var team: RefCounted = (plans.get(&"_teams") as Dictionary).get(side) as RefCounted
	var positions: TeamPositions = team.get(&"positions") as TeamPositions
	var state: RefCounted = host.bookkeeping()
	var now: int = int(state.get(&"elapsed_ms"))
	var phase: Dictionary = plans.call(&"phase_now", now) as Dictionary
	var bag: TeamBagKnowledge = team.get(&"bag") as TeamBagKnowledge
	var carrier: String = bag.carrier_id()
	var ids: Array = host.roster_ids()
	var teams: TeamState = host.team_state()
	var alive: Dictionary = state.get(&"alive") as Dictionary
	var humans: Array = host.human_roster()
	var bots: Dictionary = plans.get(&"_bots") as Dictionary
	var orders_on: bool = bool(plans.get(&"team_planner_orders"))
	var defend_on: bool = bool(plans.get(&"team_planner_defend"))
	var round_now: int = _round_index()
	_read_map(bank, round_now)
	var role: String = ""
	var members: Array = []
	for index: int in ids.size():
		if teams.team_of(index) != side:
			continue
		var id: String = ids[index]
		if role.is_empty():
			role = bank.role_of(index)
		var member: Dictionary = {
			"id": id, "alive": bool(alive.get(id, false)) and not bool(state.call(&"is_held_out", id)),
			"human": humans.has(id), "plan": "", "plan_age_ms": 0, "carrying": id == carrier,
			"has_position": false, "position": Vector3.ZERO, "yaw": 0.0, "position_ms": -1,
		}
		var heard: Dictionary = positions.latest(id)
		if not heard.is_empty():
			member.has_position = true
			member.position = heard.position
			member.yaw = float(heard.yaw)
			member.position_ms = int(heard.time_ms)
		var bot: Variant = bots.get(id)
		if bot != null:
			member.plan = str((bot as RefCounted).get(&"plan"))
			if not str(member.plan).is_empty():
				member.plan_age_ms = now - int((bot as RefCounted).get(&"started_ms"))
		if orders_on:
			_add_refusal(member, bot)
			member["go_bag_pedestal"] = bank.target_index_of(id)
		if defend_on and role == BankRobberyDirector.DEFENDER:
			if not orders_on:
				_add_refusal(member, bot)
			var quota: Object = plans.get(&"defend") as Object
			member["quota_role"] = str(quota.call(&"role_of", id))
			member["exit"] = int(quota.call(&"exit_of", id))
		members.append(member)
	var points: PackedVector3Array = _points
	var snapshot: Dictionary = {
		"tick": tick, "side": side, "round": round_now, "role": role, "now_ms": now,
		"phase": str(phase.phase), "time_left_s": float(phase.time_left_s),
		"members": members,
		"bag": TeamPlannerRows.bag_of(bag, points),
		"claims": _claims_of(bank, members, orders_on),
		"sightings": _sightings_of(team.get(&"sightings") as RefCounted, now),
		"pedestals": _pedestals_of(bank, bag, points, role, round_now, orders_on),
		"zones": _zones.duplicate(),
		"doctrine": doctrine_for(side, round_now, role),
	}
	if defend_on and role == BankRobberyDirector.DEFENDER:
		snapshot["defend"] = true
	return snapshot


## Fixed by the round's first call that names a role. "" with the side's switch or knob off, and for no role.
func doctrine_for(side: int, round_index: int, role: String) -> String:
	if int(_doctrine_round.get(side, -2)) == round_index:
		return str(_doctrine_now[side])
	if role.is_empty():
		return ""
	var plans: Object = _owner
	var robber: bool = role == BankRobberyDirector.ROBBER
	var switch: StringName = &"team_planner_orders" if robber else &"team_planner_defend"
	var knob: Variant = plans.get(&"team_planner_doctrine_robber" if robber else &"team_planner_doctrine_defender")
	var wanted: String = str(knob) if knob != null and bool(plans.get(switch)) else ""
	var doctrine: String = wanted
	if wanted == DOCTRINE_RANDOM:
		var menu: Array[String] = TeamPlanner.ROBBER_DOCTRINES if robber else TeamPlanner.DEFENDER_DOCTRINES
		doctrine = draw_doctrine(host.match_seed(), side, round_index, menu, _doctrine_recent.get(role, []) as Array)
	_doctrine_round[side] = round_index
	_doctrine_now[side] = doctrine
	var recent: Array = (_doctrine_recent.get(role, []) as Array).duplicate()
	recent.append(doctrine)
	_doctrine_recent[role] = recent.slice(maxi(0, recent.size() - 2))
	_doctrines.append({"round": round_index, "side": side, "role": role, "doctrine": doctrine})
	return doctrine


## Uniform over `menu`, from the side's own stream for the round; never a third round running of one doctrine
## (`recent`, oldest first).
static func draw_doctrine(seed_value: int, side: int, round_index: int, menu: Array[String], recent: Array) -> String:
	if menu.is_empty():
		return ""
	var rng := RandomNumberGenerator.new()
	rng.seed = PlanDraw.stream_seed(seed_value, "team_doctrine:%d:%d" % [side, round_index], "roll")
	var drawn: String = menu[rng.randi_range(0, menu.size() - 1)]
	if recent.size() >= 2 and str(recent[recent.size() - 1]) == drawn and str(recent[recent.size() - 2]) == drawn and menu.size() > 1:
		var others: Array[String] = []
		for doctrine: String in menu:
			if doctrine != drawn:
				others.append(doctrine)
		drawn = others[rng.randi_range(0, others.size() - 1)]
	return drawn


## Once a round, since they stand still.
func _read_map(bank: BankRobberyDirector, round_now: int) -> void:
	if _map_round == round_now:
		return
	_map_round = round_now
	_points = bank.facts.pedestal_points()
	_zones = []
	for index: int in bank.facts.zone_count():
		_zones.append(bank.facts.zone_centre(index))
	if _exits.size() != _points.size():
		_exit_next = 0
		_exit_points = PackedInt32Array()
		_exits.resize(_points.size())
		_exits.fill(1)


## A bot's record holds its newest refusal.
func _add_refusal(member: Dictionary, bot: Variant) -> void:
	var refused: Dictionary = (bot as RefCounted).get(&"order_refused") as Dictionary if bot != null else {}
	member["order_refused"] = not refused.is_empty()
	member["order_refusal"] = str(refused.get("refusal", ""))
	member["order_refused_plan"] = str(refused.get("plan", ""))
	member["order_refused_target"] = refused.get("target")
	member["order_refused_ms"] = int(refused.get("ms", -1))


## Read raw: `_holder` would give a stale claim back. Only this side's: the other side's claims are its own affair.
func _claims_of(bank: BankRobberyDirector, members: Array, orders_on: bool = false) -> Array:
	var ours: Dictionary = {}
	for member: Dictionary in members:
		ours[str(member.id)] = true
	var out: Array = []
	var claims: Dictionary = bank._claims
	var entities: Array = claims.keys()
	entities.sort()
	for entity: Variant in entities:
		var holder: String = str(claims[entity])
		if ours.has(holder):
			out.append({"entity": str(entity), "holder": holder})
			if orders_on:
				out.back()["pedestal"] = bank.target_index_of(holder)
	return out


## Delivered reports only. Fresh dictionaries: the channel's own are what its next `freshest` answers from.
func _sightings_of(sightings: RefCounted, now: int) -> Array:
	var known: Dictionary = sightings.get(&"_known") as Dictionary
	var enemies: Array = known.keys()
	enemies.sort()
	var out: Array = []
	for enemy: Variant in enemies:
		var report: Dictionary = known[enemy]
		var seen_ms: int = int(report.time_ms)
		if now - seen_ms > SIGHTING_MAX_AGE_MS:
			continue
		out.append({"enemy": str(report.enemy), "position": report.position, "time_ms": seen_ms, "reporter": str(report.reporter)})
	return out


## At most one read per robbing snapshot, once a match, so no snapshot pays for all of them; what is not read yet
## counts as a way out. Why once a match is enough is in the design document.
func _read_the_map_a_step(bank: BankRobberyDirector, pedestals: int) -> void:
	if _exit_next > pedestals:
		return
	var began: int = Time.get_ticks_usec()
	if _exit_next == 0:
		_exit_points = bank.exit_zone_points()
	else:
		_exits[_exit_next - 1] = 1 if bank.pedestal_reaches(_exit_next - 1, _exit_points) else 0
	_exit_next += 1
	figures.map_reads += 1
	figures.map_us_peak = maxi(int(figures.map_us_peak), Time.get_ticks_usec() - began)


## A defender's snapshot says where the pedestals are and nothing of the safe. The enclosure is never built here: that
## would cast rays and fill a cache a bot reads, so it is known only once a bot's look has asked.
func _pedestals_of(bank: BankRobberyDirector, bag: TeamBagKnowledge, points: PackedVector3Array, role: String, round_now: int, orders_on: bool = false) -> Array:
	if _blockers_round != round_now:
		_blockers_round = round_now
		_blockers.clear()
	var robber: bool = role == BankRobberyDirector.ROBBER
	var built: Dictionary = bank.facts.get(&"_enclosure") as Dictionary
	var destroy: Object = _destroy_director
	var out: Array = []
	if robber and orders_on:
		_read_the_map_a_step(bank, points.size())
	for index: int in points.size():
		var pedestal: Dictionary = {"index": index, "point": points[index], "known_empty": bag.known_empty(index), "enclosure_known": false, "blockers": []}
		if robber:
			var kept: Variant = built.get(index)
			if kept != null:
				pedestal.enclosure_known = true
				var named: Dictionary = _blockers.get_or_add(index, {})
				for entity: String in (kept as Dictionary).blockers as Array[String]:
					named[entity] = true
			if _blockers.has(index):
				pedestal.enclosure_known = true
				var entities: Array = (_blockers[index] as Dictionary).keys()
				entities.sort()
				for entity: Variant in entities:
					var info: Dictionary = destroy.call(&"target_info", str(entity)) as Dictionary if destroy != null else {}
					(pedestal.blockers as Array).append({"entity": str(entity), "broken": bool(info.get("broken", false))})
			if orders_on:
				pedestal["has_exit"] = _exits[index] != 0
				pedestal["given_up"] = bank.gave_up_on(pedestal.blockers as Array)
		out.append(pedestal)
	return out


## `{}` before any.
func result_of(side: int) -> Dictionary:
	return (_applied.get(side, {}) as Dictionary).duplicate(true)


## The PLANNER trace, oldest first; the row keys are in the design document.
func trace_log() -> Array[Dictionary]:
	return _log.duplicate(true)


func info() -> Dictionary:
	var out: Dictionary = figures.duplicate()
	out["mode"] = mode
	out["period_ticks"] = _period
	out["apply_delay_ticks"] = APPLY_DELAY_TICKS
	return out


func tasks_outstanding() -> int:
	var count: int = 0
	for side: Variant in _jobs:
		if (_jobs[side] as Job).task >= 0:
			count += 1
	return count


## JSON-ready, for the lab's run record: a Vector3 is an array, a null stays.
func record() -> Dictionary:
	var entries: Array = TeamPlannerRows.json_rows(_log)
	var switches: Array = []
	var keys: Array = _read_switches.keys()
	keys.sort_custom(func(a: Vector2i, b: Vector2i) -> bool: return a.x < b.x or (a.x == b.x and a.y < b.y))
	for key: Vector2i in keys:
		switches.append({"round": key.x, "side": key.y, "switches": int(_read_switches[key])})
	var out: Dictionary = {"info": info(), "PLANNER": entries, "doctrines": _doctrines.duplicate(true), "read_switches": switches}
	if host != null and (bool(_owner.get(&"team_planner_orders")) or bool(_owner.get(&"team_planner_defend"))):
		var refusals: Dictionary = _owner.call(&"order_figures") as Dictionary
		for row: Dictionary in refusals.refusals as Array:
			if row.target is Vector3:
				row.target = TeamPlannerRows.json_target(row.target as Vector3)
		out["orders"] = refusals
	return out
