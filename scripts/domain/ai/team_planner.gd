extends RefCounted
## The port plans robbery roles from a knowledge snapshot, previous decision and seed.
## Use horizontal straight-line distances so worker runs and replays agree.

const TeamBagKnowledge = preload("res://scripts/domain/ai/team_bag_knowledge.gd")
const TeamDoctrine = preload("res://scripts/domain/ai/team_doctrine.gd")
const TeamPlaces = preload("res://scripts/domain/ai/team_places.gd")

const ROLE_ROBBER: String = "robber"

const STRATEGY_ASSEMBLE: String = "assemble"
const STRATEGY_BREACH: String = "breach"
const STRATEGY_GRAB: String = "grab"
const STRATEGY_EXTRACT: String = "extract"
const STRATEGY_RECOVER: String = "recover"
const STRATEGY_SPREAD: String = "spread"
const STRATEGY_CONVERGE: String = "converge"
const STRATEGY_INTERCEPT: String = "intercept"
const STRATEGY_SWEEP: String = "sweep"
const STRATEGY_STACK: String = "stack"
const STRATEGY_HOLD_EXITS: String = "hold_exits"

const DOCTRINE_RUSH_A: String = TeamDoctrine.RUSH_A
const DOCTRINE_RUSH_B: String = TeamDoctrine.RUSH_B
const DOCTRINE_SPLIT: String = TeamDoctrine.SPLIT
const DOCTRINE_READ: String = TeamDoctrine.READ
const DOCTRINE_EXIT_FIRST: String = TeamDoctrine.EXIT_FIRST
const ROBBER_DOCTRINES: Array[String] = TeamDoctrine.ROBBER_MENU
const DOCTRINE_STACK_A: String = TeamDoctrine.STACK_A
const DOCTRINE_STACK_B: String = TeamDoctrine.STACK_B
const DOCTRINE_SPREAD: String = TeamDoctrine.SPREAD
const DOCTRINE_EXITS: String = TeamDoctrine.EXITS
const DEFENDER_DOCTRINES: Array[String] = TeamDoctrine.DEFENDER_MENU

const PLAN_GO_BAG: String = "go_bag"
const PLAN_ESCAPE: String = "escape"
const PLAN_FOLLOW: String = "follow"
const PLAN_HUNT: String = "hunt"
const PLAN_EXPLORE: String = "explore"
const PLAN_DEFEND: String = "defend"

const QUOTA_GUARD_BAG: String = "guard_bag"
const QUOTA_GUARD_EXIT: String = "guard_exit"
const QUOTA_HUNT: String = "hunt"

const ORDER_BREACHER: String = "breacher"
const ORDER_ESCORT: String = "escort"
const ORDER_GRABBER: String = "grabber"
const ORDER_CARRIER: String = "carrier"
const ORDER_RECOVERER: String = "recoverer"
const ORDER_HUNTER: String = "hunter"
const ORDER_SEARCHER: String = "searcher"
const ORDER_GUARD: String = "guard"
const ORDER_SWEEPER: String = "sweeper"

## A robber this close (flat metres) to a bag with nothing round it can take it: the grab is open.
const NEAR_PEDESTAL_M: float = 6.0
const ASSEMBLE_RUNNERS: int = 2
## Extract: a second escort once this many bots, carrier apart, are alive.
const SECOND_ESCORT_FROM: int = 3
## Extract: a sighting this close (flat metres) to a zone counts against it, by this many metres of walk.
const ZONE_GUARD_M: float = 15.0
const ZONE_GUARD_PENALTY_M: float = 30.0
## Extract: a carrier this close (flat metres) to a pedestal is taken to have that pedestal's bag.
const BAG_TAKEN_NEAR_M: float = 25.0
## Converge: a sighting this close to a bag and this recent calls the side; one SAME_M from the last point is that point still.
const CONVERGE_M: float = 20.0
const CONVERGE_SIGHTING_MS: int = 10000
const CONVERGE_SAME_M: float = 10.0
## Intercept: the exit chosen stands until another is this much nearer (flat metres) where the carrier was last seen.
const INTERCEPT_SWITCH_M: float = 25.0
## Two choices this close (metres) are a tie, and the side's own generator settles it.
const TIE_M: float = 0.5
## A refused bot and target are left alone this long (the snapshot's clock), and a target this close (metres) is that target.
const REFUSE_BACKOFF_MS: int = 15000
const REFUSE_SAME_TARGET_M: float = 3.0
## Read: a sighting this recent and this close to a pedestal is a defender at its vault; a bag is held at least HOLD_MS.
const READ_SIGHTING_MS: int = 15000
const READ_NEAR_M: float = 20.0
const READ_HOLD_MS: int = 10000
## Exit first: the exit group forms only with this many of the side alive, and in a grab the bots nearest the bag who still grab.
const EXIT_FIRST_MIN_ALIVE: int = 3
const EXIT_FIRST_GRABBERS: int = 2


## `{strategy, orders: {id: {plan, target, leader, role, why}}, why, pedestal, zone, backoffs}`; `pedestal`, `zone`
## and `backoffs` are what the side keeps between periods through `previous`. `snapshot` and `previous` are only read.
static func decide(snapshot: Dictionary, previous: Dictionary, roll_seed: int) -> Dictionary:
	var answer: Dictionary = _choose(snapshot, previous, roll_seed)
	var played: TeamDoctrine = TeamDoctrine.of(snapshot)
	if played.played:
		answer["doctrine"] = played.name
	var backoffs: Array = _backoffs_now(snapshot, previous)
	answer["backoffs"] = backoffs
	if not backoffs.is_empty():
		var orders: Dictionary = answer.orders
		for id: Variant in orders.keys():
			if _backed_off(backoffs, str(id), orders[id] as Dictionary):
				orders.erase(id)
	return answer


## A refusal stays on its member until a newer one, so one already kept is not kept twice.
static func _backoffs_now(snapshot: Dictionary, previous: Dictionary) -> Array:
	var now: int = int(snapshot.get("now_ms", 0))
	var out: Array = []
	for entry: Dictionary in previous.get("backoffs", []) as Array:
		if now < int(entry.until_ms):
			out.append(entry.duplicate())
	for member: Dictionary in snapshot.get("members", []) as Array:
		if not bool(member.get("order_refused", false)):
			continue
		var until: int = int(member.order_refused_ms) + REFUSE_BACKOFF_MS
		if now >= until:
			continue
		var kept: bool = false
		for entry: Dictionary in out:
			kept = kept or (str(entry.id) == str(member.id) and str(entry.plan) == str(member.order_refused_plan) and int(entry.until_ms) == until and _same_refused(entry.target, member.order_refused_target))
		if not kept:
			out.append({"id": str(member.id), "plan": str(member.order_refused_plan), "target": member.order_refused_target, "until_ms": until})
	return out


static func _backed_off(backoffs: Array, id: String, order: Dictionary) -> bool:
	var plan: String = str(order.plan)
	var target: Variant = order.leader if plan == PLAN_FOLLOW else order.target
	for entry: Dictionary in backoffs:
		if str(entry.id) == id and str(entry.plan) == plan and _same_refused(entry.target, target):
			return true
	return false


static func _same_refused(a: Variant, b: Variant) -> bool:
	if a is Vector3 and b is Vector3:
		return TeamPlaces.flat(a as Vector3, b as Vector3) <= REFUSE_SAME_TARGET_M
	return a == b


static func _choose(snapshot: Dictionary, previous: Dictionary, roll_seed: int) -> Dictionary:
	if str(snapshot.get("role", "")) != ROLE_ROBBER:
		if not bool(snapshot.get("defend", false)):
			return _answer(STRATEGY_SPREAD, {}, "defenders: the quota deals the roles until slice 3", -1, -1)
		return _choose_defence(snapshot, previous, roll_seed)
	var rng := RandomNumberGenerator.new()
	rng.seed = roll_seed
	var members: Array = snapshot.get("members", []) as Array
	var bag: Dictionary = snapshot.get("bag", {}) as Dictionary
	var state: String = str(bag.get("state", TeamBagKnowledge.UNKNOWN))
	var carrier: String = str(bag.get("carrier", ""))
	if state == TeamBagKnowledge.OURS and TeamPlaces.alive(members, carrier):
		return _extract(snapshot, previous, rng, carrier)
	if state == TeamBagKnowledge.DROPPED:
		return _recover(previous, members, bag.get("believed") as Vector3, "the bag is believed dropped")
	if state == TeamBagKnowledge.OURS:
		return _recover(previous, members, bag.get("believed") as Vector3, "the carrier is dead: the bag lies where the team last placed the carrier")
	if state != TeamBagKnowledge.HOME:
		return _search(members, "the team has no belief where the bag is (%s)" % state)
	var believed: Array = _believed(snapshot)
	if believed.is_empty():
		return _search(members, "the bag is believed home but no pedestal is left")
	var doctrine: TeamDoctrine = TeamDoctrine.of(snapshot)
	if not doctrine.played and believed.size() > 1 and _kept_pedestal(believed, previous).is_empty() and TeamPlaces.middle_of_known(members) == null:
		return _answer(STRATEGY_ASSEMBLE, {}, "nobody has been heard from, so there is no choosing a bag yet", -1, -1)
	var pedestal: Dictionary = _rushed(believed, doctrine)
	var read: Dictionary = {}
	if doctrine.reads_defence:
		read = _read_choice(believed, snapshot, previous, rng)
		pedestal = read.pedestal as Dictionary
	if pedestal.is_empty():
		pedestal = _choose_pedestal(believed, snapshot, previous, rng)
	var exit: Dictionary = _exit_plan(snapshot, previous, rng, doctrine, pedestal)
	var answer: Dictionary = _at_home(snapshot, previous, members, believed, pedestal, doctrine, exit)
	if not exit.is_empty():
		answer["zone"] = int(exit.zone)
	if not read.is_empty():
		answer["read_since_ms"] = _read_since(snapshot, previous, int(answer.pedestal))
		answer["read_switches"] = int(previous.get("read_switches", 0)) + (1 if bool(read.switched) else 0)
		answer["why"] = "%s; %s" % [str(answer.why), str(read.why)]
	return answer


## Grab, breach or assemble on the bag `pedestal`; `exit` is the exit group's job under exit_first, `{}` for none.
static func _at_home(snapshot: Dictionary, previous: Dictionary, members: Array, believed: Array, pedestal: Dictionary, doctrine: TeamDoctrine, exit: Dictionary) -> Dictionary:
	var holders: Array = _holders(snapshot, members, believed, pedestal)
	var opened: Dictionary = _opened(believed, pedestal)
	if not opened.is_empty():
		return _grab(members, holders, opened.point as Vector3, int(opened.index), "what walled in the bag is broken", exit)
	if not holders.is_empty():
		return _breach(previous, members, believed, holders, int(pedestal.index) if doctrine.one_bag else -1, exit)
	var at: Vector3 = pedestal.point as Vector3
	if bool(pedestal.get("enclosure_known", false)) and (pedestal.get("blockers", []) as Array).is_empty() and TeamPlaces.anyone_near(members, at, NEAR_PEDESTAL_M):
		return _grab(members, holders, at, int(pedestal.index), "nothing walls in the bag and a robber is near it", exit)
	return _assemble(previous, members, believed, pedestal, doctrine, exit)


static func _answer(strategy: String, orders: Dictionary, why: String, pedestal: int, zone: int) -> Dictionary:
	return {"strategy": strategy, "orders": orders, "why": why, "pedestal": pedestal, "zone": zone}


static func _order(plan: String, target: Variant, leader: String, role: String, why: String) -> Dictionary:
	return {"plan": plan, "target": target, "leader": leader, "role": role, "why": why}


static func _assemble(previous: Dictionary, members: Array, believed: Array, chosen: Dictionary, doctrine: TeamDoctrine, exit: Dictionary = {}) -> Dictionary:
	var aims: Array = [chosen] if doctrine.one_bag else _chosen_first(believed, chosen)
	var orders: Dictionary = {}
	var runners: Array = []
	var taken: Dictionary = {}
	for slot: int in maxi(ASSEMBLE_RUNNERS, aims.size()):
		var aim: Vector3 = (aims[slot % aims.size()] as Dictionary).point
		var runner: Dictionary = _runner_for(aim, members, previous, taken)
		if runner.is_empty():
			break
		taken[str(runner.id)] = true
		runners.append(runner)
		orders[str(runner.id)] = _order(PLAN_GO_BAG, aim, "", ORDER_BREACHER, "goes for this bag")
	var followers: Array = []
	for other: Dictionary in _bots_by_distance(members, chosen.point as Vector3, ""):
		if not taken.has(str(other.id)):
			followers.append(other)
	if doctrine.splits_followers:
		var shared: Dictionary = _shared_leaders(previous, followers, runners)
		for other: Dictionary in followers:
			orders[str(other.id)] = _order(PLAN_FOLLOW, null, str(shared[str(other.id)]), ORDER_ESCORT, "the side splits between the runners")
		return _answer(STRATEGY_ASSEMBLE, orders, "the bag is believed home and no claim is held: the side splits", int(chosen.index), -1)
	for other: Dictionary in followers:
		if not exit.is_empty():
			orders[str(other.id)] = _exit_order(exit)
			continue
		var leader: String = _kept_leader(previous, str(other.id), runners)
		if leader.is_empty():
			leader = TeamPlaces.nearest_of(runners, other)
		orders[str(other.id)] = _order(PLAN_FOLLOW, null, leader, ORDER_ESCORT, "stays with the nearer runner")
	var why: String = "the bag is believed home and no claim is held"
	if doctrine.fixed_pedestal >= 0:
		why += ": the side rushes this bag (%s)" % doctrine.name
	elif doctrine.reads_defence:
		why += ": the whole side goes for the bag it reads as least defended (read)"
	elif doctrine.exit_group:
		why += ": two runners go for this bag and the rest clear the exit (exit_first)" if not exit.is_empty() else ": the side rushes this bag (exit_first)"
	return _answer(STRATEGY_ASSEMBLE, orders, why, int(chosen.index), -1)


## Who each follower follows, the counts ending within one of each other; a follower keeps last period's leader if it can.
static func _shared_leaders(previous: Dictionary, followers: Array, runners: Array) -> Dictionary:
	var out: Dictionary = {}
	if runners.is_empty():
		for bot: Dictionary in followers:
			out[str(bot.id)] = ""
		return out
	var low: int = floori(float(followers.size()) / float(runners.size()))
	var high_left: int = followers.size() - low * runners.size()
	var counts: Dictionary = {}
	for runner: Dictionary in runners:
		counts[str(runner.id)] = 0
	var rest: Array = []
	for bot: Dictionary in followers:
		var kept: String = _kept_leader(previous, str(bot.id), runners)
		if not kept.is_empty() and int(counts[kept]) < low:
			counts[kept] = int(counts[kept]) + 1
			out[str(bot.id)] = kept
		elif not kept.is_empty() and int(counts[kept]) == low and high_left > 0:
			high_left -= 1
			counts[kept] = int(counts[kept]) + 1
			out[str(bot.id)] = kept
		else:
			rest.append(bot)
	for bot: Dictionary in rest:
		var leader: String = ""
		for runner: Dictionary in runners:
			if leader.is_empty() or int(counts[str(runner.id)]) < int(counts[leader]):
				leader = str(runner.id)
		counts[leader] = int(counts[leader]) + 1
		out[str(bot.id)] = leader
	return out


## The first of `holders` is the claim the side covers; with `only` (a rush's pedestal) no runner goes to another bag.
static func _breach(previous: Dictionary, members: Array, believed: Array, holders: Array, only: int = -1, exit: Dictionary = {}) -> Dictionary:
	var orders: Dictionary = {}
	var taken: Dictionary = {}
	var worked: Dictionary = {}
	for held: Dictionary in holders:
		taken[str(held.id)] = true
		worked[int(held.index)] = true
		if not bool(TeamPlaces.member(members, str(held.id)).get("human", false)):
			orders[str(held.id)] = _order(PLAN_GO_BAG, held.point, "", ORDER_BREACHER, "holds the claim")
	for pedestal: Dictionary in believed:
		if worked.has(int(pedestal.index)) or (only >= 0 and int(pedestal.index) != only):
			continue
		var runner: Dictionary = _runner_for(pedestal.point as Vector3, members, previous, taken)
		if not runner.is_empty():
			taken[str(runner.id)] = true
			orders[str(runner.id)] = _order(PLAN_GO_BAG, pedestal.point, "", ORDER_BREACHER, "goes for the bag nobody holds a claim on")
	var main: Dictionary = holders[0]
	var holder: String = str(main.id)
	var at: Vector3 = main.point
	var index: int = int(main.index)
	var holder_member: Dictionary = TeamPlaces.member(members, holder)
	var holder_at: Vector3 = holder_member.position as Vector3 if bool(holder_member.get("has_position", false)) else at
	var rest: Array = []
	for bot: Dictionary in _bots_by_distance(members, holder_at, holder):
		if not taken.has(str(bot.id)):
			rest.append(bot)
	var ranked: Array = _kept_first(rest, previous, STRATEGY_BREACH, PLAN_FOLLOW, holder)
	if not ranked.is_empty():
		orders[str((ranked[0] as Dictionary).id)] = _order(PLAN_FOLLOW, null, holder, ORDER_ESCORT, "covers the claimant")
	if not exit.is_empty():
		for rank: int in range(1, ranked.size()):
			orders[str((ranked[rank] as Dictionary).id)] = _exit_order(exit)
	return _answer(STRATEGY_BREACH, orders, "%s holds a claim" % holder, index, -1)


## With `exit` only the `EXIT_FIRST_GRABBERS` nearest the bag and any claimant at it grab; the rest hunt the exit target.
static func _grab(members: Array, holders: Array, at: Vector3, index: int, why: String, exit: Dictionary = {}) -> Dictionary:
	var orders: Dictionary = {}
	var nearest: Array = _bots_by_distance(members, at, "")
	for rank: int in nearest.size():
		var bot: Dictionary = nearest[rank]
		if exit.is_empty() or rank < EXIT_FIRST_GRABBERS:
			orders[str(bot.id)] = _order(PLAN_GO_BAG, at, "", ORDER_GRABBER, "the grab is open")
		else:
			orders[str(bot.id)] = _exit_order(exit)
	for held: Dictionary in holders:
		if orders.has(str(held.id)) and int(held.index) != index:
			orders[str(held.id)] = _order(PLAN_GO_BAG, held.point, "", ORDER_BREACHER, "holds a claim at another bag")
		elif orders.has(str(held.id)) and not exit.is_empty():
			orders[str(held.id)] = _order(PLAN_GO_BAG, at, "", ORDER_GRABBER, "the grab is open")
	return _answer(STRATEGY_GRAB, orders, why, index, -1)


static func _extract(snapshot: Dictionary, previous: Dictionary, rng: RandomNumberGenerator, carrier: String) -> Dictionary:
	var members: Array = snapshot.get("members", []) as Array
	var bag: Dictionary = snapshot.get("bag", {}) as Dictionary
	var sightings: Array = snapshot.get("sightings", []) as Array
	var carrier_member: Dictionary = TeamPlaces.member(members, carrier)
	var carrier_at: Vector3 = bag.get("believed") as Vector3
	var zone: int = _choose_zone(snapshot, previous, rng, carrier_at)
	var zones: Array = snapshot.get("zones", []) as Array
	var zone_at: Variant = zones[zone] if zone >= 0 else null
	var orders: Dictionary = {}
	if not bool(carrier_member.get("human", false)):
		orders[carrier] = _order(PLAN_ESCAPE, zone_at, "", ORDER_CARRIER, "carries the bag to the chosen zone")
	var taken_from: int = _pedestal_at(snapshot.get("pedestals", []) as Array, carrier_at)
	var free: Array = []
	for bot: Dictionary in _bots_by_distance(members, carrier_at, carrier):
		# It could not draw go_bag again now; but a bot going for the carrier's bag has nothing left to go for.
		if str(bot.get("plan", "")) != PLAN_GO_BAG or (taken_from >= 0 and int(bot.get("go_bag_pedestal", -1)) == taken_from):
			free.append(bot)
	var ranked: Array = _kept_first(free, previous, STRATEGY_EXTRACT, PLAN_FOLLOW, carrier)
	var escorts: int = 2 if ranked.size() >= SECOND_ESCORT_FROM else 1
	var hunted: Variant = TeamPlaces.sighting_on_the_way(sightings, carrier_at, zone_at)
	var clear: Variant = null
	if zone_at != null and TeamDoctrine.of(snapshot).exit_group:
		clear = _exit_target(sightings, zone_at as Vector3)
	for rank: int in ranked.size():
		var bot: Dictionary = ranked[rank]
		if rank < escorts:
			orders[str(bot.id)] = _order(PLAN_FOLLOW, null, carrier, ORDER_ESCORT, "stays with the carrier")
		elif clear != null:
			orders[str(bot.id)] = _order(PLAN_HUNT, clear, "", ORDER_HUNTER, "clears the exit the carrier is making for")
		elif hunted != null:
			orders[str(bot.id)] = _order(PLAN_HUNT, hunted, "", ORDER_HUNTER, "a sighting on the carrier's way")
	return _answer(STRATEGY_EXTRACT, orders, "%s carries the bag" % carrier, -1, zone)


static func _recover(previous: Dictionary, members: Array, at: Vector3, why: String) -> Dictionary:
	var ranked: Array = _kept_first(_kept_first(_bots_by_distance(members, at, ""), previous, STRATEGY_RECOVER, PLAN_FOLLOW, ""), previous, STRATEGY_RECOVER, PLAN_GO_BAG, "")
	var orders: Dictionary = {}
	if not ranked.is_empty():
		orders[str((ranked[0] as Dictionary).id)] = _order(PLAN_GO_BAG, at, "", ORDER_RECOVERER, "nearest to the bag")
	if ranked.size() > 1:
		var lead: String = str((ranked[0] as Dictionary).id)
		orders[str((ranked[1] as Dictionary).id)] = _order(PLAN_FOLLOW, null, lead, ORDER_ESCORT, "stays with the one going for it")
	return _answer(STRATEGY_RECOVER, orders, why, -1, -1)


## No belief to act on: the bots look, and the side stays where a round opens, the answer that asks least of anyone.
static func _search(members: Array, why: String) -> Dictionary:
	var orders: Dictionary = {}
	for bot: Dictionary in _bots_by_distance(members, Vector3.ZERO, ""):
		orders[str(bot.id)] = _order(PLAN_EXPLORE, null, "", ORDER_SEARCHER, "nobody knows where the bag is")
	return _answer(STRATEGY_ASSEMBLE, orders, why, -1, -1)


static func _choose_defence(snapshot: Dictionary, previous: Dictionary, roll_seed: int) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = roll_seed
	var bag: Dictionary = snapshot.get("bag", {}) as Dictionary
	var state: String = str(bag.get("state", TeamBagKnowledge.UNKNOWN))
	var believed: Variant = bag.get("believed", Vector3.INF)
	if state == TeamBagKnowledge.THEIRS and believed is Vector3 and (believed as Vector3).is_finite():
		return _intercept(snapshot, previous, rng, believed as Vector3)
	if state == TeamBagKnowledge.DROPPED and believed is Vector3 and (believed as Vector3).is_finite():
		return _sweep(snapshot, previous, rng, believed as Vector3)
	if state == TeamBagKnowledge.HOME:
		var aim: Variant = _converge_aim(snapshot, previous)
		if aim != null:
			return _converge(snapshot, previous, aim as Vector3)
		var doctrine: TeamDoctrine = TeamDoctrine.of(snapshot)
		if doctrine.guard_pedestal >= 0:
			return _stack(snapshot, doctrine.guard_pedestal)
		if doctrine.holds_exits:
			return _hold_exits(snapshot, previous, rng)
	return _answer(STRATEGY_SPREAD, {}, "the quota's deal stands", -1, -1)


## Every guard defends the bag `wanted`, or the first not known empty; spread when none is left.
static func _stack(snapshot: Dictionary, wanted: int) -> Dictionary:
	var pedestals: Array = snapshot.get("pedestals", []) as Array
	var at: Dictionary = {}
	for pedestal: Dictionary in pedestals:
		if int(pedestal.index) == wanted and not bool(pedestal.get("known_empty", false)):
			at = pedestal
	if at.is_empty():
		for pedestal: Dictionary in pedestals:
			if not bool(pedestal.get("known_empty", false)):
				at = pedestal
				break
	if at.is_empty():
		return _answer(STRATEGY_SPREAD, {}, "no pedestal is left to stack on", -1, -1)
	var orders: Dictionary = {}
	for bot: Dictionary in _bots_by_distance(snapshot.get("members", []) as Array, at.point as Vector3, ""):
		if _is_guard(bot):
			orders[str(bot.id)] = _order(PLAN_DEFEND, at.point, "", ORDER_GUARD, "the side stacks on this bag")
	return _answer(STRATEGY_STACK, orders, "the side stacks on one bag", int(at.index), -1)


## The exit in force is last period's, else the nearest the middle of the side's known places, else the first.
static func _hold_exits(snapshot: Dictionary, previous: Dictionary, rng: RandomNumberGenerator) -> Dictionary:
	var zones: Array = snapshot.get("zones", []) as Array
	var zone: int = int(previous.get("zone", -1))
	if str(previous.get("strategy", "")) != STRATEGY_HOLD_EXITS or zone < 0 or zone >= zones.size():
		zone = 0 if not zones.is_empty() else -1
		var middle: Variant = TeamPlaces.middle_of_known(snapshot.get("members", []) as Array)
		if middle != null and not zones.is_empty():
			var costs := PackedFloat64Array()
			for centre: Vector3 in zones:
				costs.append(TeamPlaces.flat(centre, middle as Vector3))
			zone = _pick_lowest(costs, rng)
	return _answer(STRATEGY_HOLD_EXITS, _exit_orders(snapshot, previous, zone, {}), "the side holds the exits from the start", -1, zone)


## Last period's point while a calling sighting is still near it, else the sighting nearest a bag; null with none.
static func _converge_aim(snapshot: Dictionary, previous: Dictionary) -> Variant:
	var now: int = int(snapshot.get("now_ms", 0))
	var near: Array = []
	var best: Variant = null
	var best_gap: float = INF
	for sighting: Dictionary in snapshot.get("sightings", []) as Array:
		if now - int(sighting.time_ms) > CONVERGE_SIGHTING_MS:
			continue
		var at: Vector3 = sighting.position
		for pedestal: Dictionary in snapshot.get("pedestals", []) as Array:
			if bool(pedestal.get("known_empty", false)):
				continue
			var gap: float = TeamPlaces.flat(pedestal.point as Vector3, at)
			if gap > CONVERGE_M:
				continue
			near.append(at)
			if gap < best_gap:
				best_gap = gap
				best = at
	if str(previous.get("strategy", "")) == STRATEGY_CONVERGE and previous.get("aim") is Vector3:
		for at: Vector3 in near:
			if TeamPlaces.flat(at, previous.aim as Vector3) <= CONVERGE_SAME_M:
				return previous.aim
	return best


static func _converge(snapshot: Dictionary, previous: Dictionary, aim: Vector3) -> Dictionary:
	var orders: Dictionary = {}
	var exit_guards: Array = []
	for bot: Dictionary in _bots_by_distance(snapshot.get("members", []) as Array, aim, ""):
		var role: String = str(bot.get("quota_role", ""))
		if role == QUOTA_HUNT:
			orders[str(bot.id)] = _order(PLAN_HUNT, aim, "", ORDER_HUNTER, "a robber was sighted at the bag")
		elif role == QUOTA_GUARD_EXIT:
			exit_guards.append(bot)
	var ranked: Array = _kept_first(exit_guards, previous, STRATEGY_CONVERGE, PLAN_HUNT, "")
	if not ranked.is_empty():
		orders[str((ranked[0] as Dictionary).id)] = _order(PLAN_HUNT, aim, "", ORDER_HUNTER, "the exit guard nearest the sighting")
	var answer: Dictionary = _answer(STRATEGY_CONVERGE, orders, "a robber was sighted within reach of the bag", -1, -1)
	answer["aim"] = aim
	return answer


static func _intercept(snapshot: Dictionary, previous: Dictionary, rng: RandomNumberGenerator, from: Vector3) -> Dictionary:
	var zone: int = _intercept_zone(snapshot, previous, rng, from)
	return _answer(STRATEGY_INTERCEPT, _exit_orders(snapshot, previous, zone, {}), "the bag is believed carried", -1, zone)


static func _sweep(snapshot: Dictionary, previous: Dictionary, rng: RandomNumberGenerator, at: Vector3) -> Dictionary:
	var members: Array = snapshot.get("members", []) as Array
	var ranked: Array = _kept_first(_bots_by_distance(members, at, ""), previous, STRATEGY_SWEEP, PLAN_HUNT, "")
	var taken: Dictionary = {}
	var zone: int = _intercept_zone(snapshot, previous, rng, at)
	var sweeper: Dictionary = {}
	if not ranked.is_empty():
		sweeper = ranked[0]
		taken[str(sweeper.id)] = true
	var orders: Dictionary = _exit_orders(snapshot, previous, zone, taken)
	if not sweeper.is_empty():
		orders[str(sweeper.id)] = _order(PLAN_HUNT, at, "", ORDER_SWEEPER, "nearest the bag on the floor")
	return _answer(STRATEGY_SWEEP, orders, "the bag is believed dropped", -1, zone)


## The exit held already, unless another is `INTERCEPT_SWITCH_M` nearer `from`; else the nearest. -1 with no exits.
static func _intercept_zone(snapshot: Dictionary, previous: Dictionary, rng: RandomNumberGenerator, from: Vector3) -> int:
	var zones: Array = snapshot.get("zones", []) as Array
	if zones.is_empty():
		return -1
	var costs := PackedFloat64Array()
	for zone: Vector3 in zones:
		costs.append(TeamPlaces.flat(from, zone))
	var nearest: int = _pick_lowest(costs, rng)
	var strategy: String = str(previous.get("strategy", ""))
	var kept: int = int(previous.get("zone", -1))
	if (strategy == STRATEGY_INTERCEPT or strategy == STRATEGY_SWEEP) and kept >= 0 and kept < zones.size() and costs[kept] - costs[nearest] < INTERCEPT_SWITCH_M:
		return kept
	return nearest


## One guard at `zone`, one at each other exit, the rest at `zone`; a guard told an exit last period keeps it.
static func _exit_orders(snapshot: Dictionary, previous: Dictionary, zone: int, taken: Dictionary) -> Dictionary:
	var zones: Array = snapshot.get("zones", []) as Array
	var members: Array = snapshot.get("members", []) as Array
	var orders: Dictionary = {}
	if zone < 0:
		return orders
	var used: Dictionary = taken.duplicate()
	var aims: Array[int] = [zone]
	for index: int in zones.size():
		if index != zone:
			aims.append(index)
	for index: int in aims:
		var guard: Dictionary = _guard_for(index, zones[index] as Vector3, members, previous, used)
		if guard.is_empty():
			break
		used[str(guard.id)] = true
		orders[str(guard.id)] = _order(PLAN_DEFEND, zones[index], "", ORDER_GUARD, "holds this exit")
	for bot: Dictionary in _bots_by_distance(members, zones[zone] as Vector3, ""):
		if _is_guard(bot) and not used.has(str(bot.id)):
			orders[str(bot.id)] = _order(PLAN_DEFEND, zones[zone], "", ORDER_GUARD, "holds the exit nearest the bag")
	return orders


static func _guard_for(index: int, at: Vector3, members: Array, previous: Dictionary, used: Dictionary) -> Dictionary:
	var had: Dictionary = previous.get("orders", {}) as Dictionary
	var own: Dictionary = {}
	var nearest: Dictionary = {}
	for bot: Dictionary in _bots_by_distance(members, at, ""):
		if not _is_guard(bot) or used.has(str(bot.id)):
			continue
		var order: Dictionary = had.get(str(bot.id), {}) as Dictionary
		if str(order.get("plan", "")) == PLAN_DEFEND and order.get("target") is Vector3 and _same_refused(order.target, at):
			return bot
		if own.is_empty() and str(bot.get("quota_role", "")) == QUOTA_GUARD_EXIT and int(bot.get("exit", -1)) == index:
			own = bot
		if nearest.is_empty():
			nearest = bot
	return own if not own.is_empty() else nearest


static func _is_guard(bot: Dictionary) -> bool:
	var role: String = str(bot.get("quota_role", ""))
	return role == QUOTA_GUARD_BAG or role == QUOTA_GUARD_EXIT


## `ranked` with those who had an order of `plan` last period of this `strategy` first; each otherwise keeps its place.
static func _kept_first(ranked: Array, previous: Dictionary, strategy: String, plan: String, leader: String) -> Array:
	if str(previous.get("strategy", "")) != strategy:
		return ranked
	var orders: Dictionary = previous.get("orders", {}) as Dictionary
	var first: Array = []
	var rest: Array = []
	for bot: Dictionary in ranked:
		var had: Dictionary = orders.get(str(bot.id), {}) as Dictionary
		if str(had.get("plan", "")) == plan and (leader.is_empty() or str(had.get("leader", "")) == leader):
			first.append(bot)
		else:
			rest.append(bot)
	return first + rest


## The one told so last period, so a claim ending between two breakables changes no hands; else the nearest.
static func _runner_for(aim: Vector3, members: Array, previous: Dictionary, taken: Dictionary) -> Dictionary:
	var had: Dictionary = previous.get("orders", {}) as Dictionary
	var nearest: Dictionary = {}
	for bot: Dictionary in _bots_by_distance(members, aim, ""):
		if taken.has(str(bot.id)):
			continue
		var order: Dictionary = had.get(str(bot.id), {}) as Dictionary
		if str(order.get("plan", "")) == PLAN_GO_BAG and order.get("target") is Vector3 and _same_refused(order.target, aim):
			return bot
		if nearest.is_empty():
			nearest = bot
	return nearest


static func _kept_leader(previous: Dictionary, id: String, runners: Array) -> String:
	var had: String = str(((previous.get("orders", {}) as Dictionary).get(id, {}) as Dictionary).get("leader", ""))
	for runner: Dictionary in runners:
		if str(runner.id) == had:
			return had
	return ""


static func _rushed(believed: Array, doctrine: TeamDoctrine) -> Dictionary:
	for pedestal: Dictionary in believed:
		if int(pedestal.index) == doctrine.fixed_pedestal:
			return pedestal
	return {}


## `switched` is true only when the side left its bag for one with a strictly lower count, `READ_HOLD_MS` after taking it.
static func _read_choice(believed: Array, snapshot: Dictionary, previous: Dictionary, rng: RandomNumberGenerator) -> Dictionary:
	var now: int = int(snapshot.get("now_ms", 0))
	var sightings: Array = snapshot.get("sightings", []) as Array
	var counts: Array[int] = []
	for pedestal: Dictionary in believed:
		counts.append(_sighted_near(sightings, pedestal.point as Vector3, now))
	var lowest: int = counts.min()
	var kept: Dictionary = _kept_pedestal(believed, previous)
	var kept_count: int = -1
	for slot: int in believed.size():
		if not kept.is_empty() and int((believed[slot] as Dictionary).index) == int(kept.index):
			kept_count = counts[slot]
	var chosen: Dictionary = {}
	var switched: bool = false
	if not kept.is_empty() and kept_count == lowest:
		chosen = kept
	elif not kept.is_empty() and now - int(previous.get("read_since_ms", now - READ_HOLD_MS)) < READ_HOLD_MS:
		chosen = kept
	else:
		var tied: Array = []
		for slot: int in believed.size():
			if counts[slot] == lowest:
				tied.append(believed[slot])
		chosen = _choose_pedestal(tied, snapshot, previous, rng)
		switched = not kept.is_empty()
	return {"pedestal": chosen, "switched": switched, "why": _read_why(believed, counts, chosen)}


## "the side reads the defence: bag 1 (0 sighted) over bag 0 (3)".
static func _read_why(believed: Array, counts: Array[int], chosen: Dictionary) -> String:
	var own: int = 0
	for slot: int in believed.size():
		if int((believed[slot] as Dictionary).index) == int(chosen.index):
			own = counts[slot]
	var text: String = "the side reads the defence: bag %d (%d sighted)" % [int(chosen.index), own]
	var parts: PackedStringArray = PackedStringArray()
	for slot: int in believed.size():
		var other: Dictionary = believed[slot]
		if int(other.index) == int(chosen.index):
			continue
		var word: String = "over" if own < counts[slot] else ("level with" if own == counts[slot] else "held against")
		parts.append("%s bag %d (%d)" % [word, int(other.index), counts[slot]])
	if not parts.is_empty():
		text += " " + ", ".join(parts)
	return text


static func _sighted_near(sightings: Array, at: Vector3, now: int) -> int:
	var count: int = 0
	for sighting: Dictionary in sightings:
		if now - int(sighting.time_ms) <= READ_SIGHTING_MS and TeamPlaces.flat(sighting.position as Vector3, at) <= READ_NEAR_M:
			count += 1
	return count


static func _read_since(snapshot: Dictionary, previous: Dictionary, index: int) -> int:
	if index == int(previous.get("pedestal", -1)) and previous.has("read_since_ms"):
		return int(previous.read_since_ms)
	return int(snapshot.get("now_ms", 0))


## `{zone, target}` for the exit group, `{}` for none; the exit is last period's while on the map, else `_choose_zone`.
static func _exit_plan(snapshot: Dictionary, previous: Dictionary, rng: RandomNumberGenerator, doctrine: TeamDoctrine, chosen: Dictionary) -> Dictionary:
	if not doctrine.exit_group:
		return {}
	var zones: Array = snapshot.get("zones", []) as Array
	var alive: int = 0
	for member: Dictionary in snapshot.get("members", []) as Array:
		if bool(member.get("alive", false)):
			alive += 1
	if alive < EXIT_FIRST_MIN_ALIVE or zones.is_empty():
		return {}
	var zone: int = int(previous.get("zone", -1))
	if zone < 0 or zone >= zones.size() or str(previous.get("doctrine", "")) != doctrine.name:
		zone = _choose_zone(snapshot, {}, rng, chosen.point as Vector3)
	return {"zone": zone, "target": _exit_target(snapshot.get("sightings", []) as Array, zones[zone] as Vector3)}


## The most recent sighting within `ZONE_GUARD_M` of the exit's centre, a tie to the lower enemy id, else the centre.
static func _exit_target(sightings: Array, zone_at: Vector3) -> Vector3:
	var best: Variant = null
	var best_ms: int = 0
	var best_enemy: String = ""
	for sighting: Dictionary in sightings:
		var at: Vector3 = sighting.position as Vector3
		if TeamPlaces.flat(at, zone_at) > ZONE_GUARD_M:
			continue
		var seen_ms: int = int(sighting.time_ms)
		var enemy: String = str(sighting.get("enemy", ""))
		if best == null or seen_ms > best_ms or (seen_ms == best_ms and enemy < best_enemy):
			best = at
			best_ms = seen_ms
			best_enemy = enemy
	return best as Vector3 if best != null else zone_at


static func _exit_order(exit: Dictionary) -> Dictionary:
	return _order(PLAN_HUNT, exit.target, "", ORDER_HUNTER, "clears the exit before the grab")


## The pedestals worth going for (the design's "Which bags"), `[]` when every one is known empty.
static func _believed(snapshot: Dictionary) -> Array:
	var left: Array = []
	for pedestal: Dictionary in snapshot.get("pedestals", []) as Array:
		if not bool(pedestal.get("known_empty", false)):
			left.append(pedestal)
	var out: Array = _those_with(left, func(pedestal: Dictionary) -> bool: return not bool(pedestal.get("given_up", false)))
	return _those_with(out, func(pedestal: Dictionary) -> bool: return bool(pedestal.get("has_exit", true)))


## Those of `pedestals` that pass, or all of them when none does: a side with nothing better still goes for what there is.
static func _those_with(pedestals: Array, passes: Callable) -> Array:
	var out: Array = pedestals.filter(passes)
	return out if not out.is_empty() else pedestals


static func _kept_pedestal(candidates: Array, previous: Dictionary) -> Dictionary:
	var kept: int = int(previous.get("pedestal", -1))
	for pedestal: Dictionary in candidates:
		if int(pedestal.index) == kept:
			return pedestal
	return {}


static func _chosen_first(pedestals: Array, chosen: Dictionary) -> Array:
	var out: Array = [chosen]
	for pedestal: Dictionary in pedestals:
		if int(pedestal.index) != int(chosen.index):
			out.append(pedestal)
	return out


static func _opened(believed: Array, chosen: Dictionary) -> Dictionary:
	for pedestal: Dictionary in _chosen_first(believed, chosen):
		var blockers: Array = pedestal.get("blockers", []) as Array
		if not blockers.is_empty() and _all_broken(blockers):
			return pedestal
	return {}


## Last period's while still believed in, else the nearest of `candidates` to the middle of the bots it can place.
static func _choose_pedestal(candidates: Array, snapshot: Dictionary, previous: Dictionary, rng: RandomNumberGenerator) -> Dictionary:
	var kept: Dictionary = _kept_pedestal(candidates, previous)
	if not kept.is_empty():
		return kept
	var middle: Variant = TeamPlaces.middle_of_known(snapshot.get("members", []) as Array)
	if middle == null:
		return candidates[0]
	var costs := PackedFloat64Array()
	for pedestal: Dictionary in candidates:
		costs.append(TeamPlaces.flat(pedestal.point as Vector3, middle as Vector3))
	return candidates[_pick_lowest(costs, rng)]


static func _choose_zone(snapshot: Dictionary, previous: Dictionary, rng: RandomNumberGenerator, from: Vector3) -> int:
	var zones: Array = snapshot.get("zones", []) as Array
	if zones.is_empty():
		return -1
	var kept: int = int(previous.get("zone", -1))
	if str(previous.get("strategy", "")) == STRATEGY_EXTRACT and kept >= 0 and kept < zones.size():
		return kept
	var sightings: Array = snapshot.get("sightings", []) as Array
	var costs := PackedFloat64Array()
	for index: int in zones.size():
		var zone: Vector3 = zones[index]
		var cost: float = TeamPlaces.flat(from, zone)
		for sighting: Dictionary in sightings:
			if TeamPlaces.flat(sighting.position as Vector3, zone) <= ZONE_GUARD_M:
				cost += ZONE_GUARD_PENALTY_M
		costs.append(cost)
	return _pick_lowest(costs, rng)


static func _pedestal_at(pedestals: Array, at: Vector3) -> int:
	var best: int = -1
	var best_gap: float = BAG_TAKEN_NEAR_M
	for pedestal: Dictionary in pedestals:
		var gap: float = TeamPlaces.flat(pedestal.point as Vector3, at)
		if gap <= best_gap:
			best = int(pedestal.index)
			best_gap = gap
	return best


## The index of the lowest cost, a tie within `TIE_M` settled by `rng`.
static func _pick_lowest(costs: PackedFloat64Array, rng: RandomNumberGenerator) -> int:
	var roll: float = rng.randf()
	var best: float = INF
	for cost: float in costs:
		best = minf(best, cost)
	var tied: Array[int] = []
	for index: int in costs.size():
		if costs[index] <= best + TIE_M:
			tied.append(index)
	return tied[mini(int(roll * float(tied.size())), tied.size() - 1)]


## {id, index, point} per living claimant, those at `chosen` first; a claim naming no believed bag counts at `chosen`.
static func _holders(snapshot: Dictionary, members: Array, believed: Array, chosen: Dictionary) -> Array:
	var here: Array = []
	var elsewhere: Array = []
	var seen: Dictionary = {}
	for claim: Dictionary in snapshot.get("claims", []) as Array:
		var id: String = str(claim.get("holder", ""))
		if seen.has(id) or not TeamPlaces.alive(members, id):
			continue
		seen[id] = true
		var at: Dictionary = chosen
		for pedestal: Dictionary in believed:
			if int(pedestal.index) == int(claim.get("pedestal", -1)):
				at = pedestal
		var entry: Dictionary = {"id": id, "index": int(at.index), "point": at.point}
		if int(at.index) == int(chosen.index):
			here.append(entry)
		else:
			elsewhere.append(entry)
	return here + elsewhere


static func _all_broken(blockers: Array) -> bool:
	for blocker: Dictionary in blockers:
		if not bool(blocker.get("broken", false)):
			return false
	return true


## Nearest `point` first, the unheard after them, ties in roster order; never a human, the dead or `leave_out`.
static func _bots_by_distance(members: Array, point: Vector3, leave_out: String) -> Array:
	var out: Array = []
	var costs := PackedFloat64Array()
	for member: Dictionary in members:
		if not bool(member.get("alive", false)) or bool(member.get("human", false)) or str(member.get("id", "")) == leave_out:
			continue
		var cost: float = TeamPlaces.flat(member.position as Vector3, point) if bool(member.get("has_position", false)) else INF
		# An insertion sort: stable, and the members arrive in roster order.
		var slot: int = costs.size()
		while slot > 0 and costs[slot - 1] > cost:
			slot -= 1
		out.insert(slot, member)
		costs.insert(slot, cost)
	return out
