extends RefCounted
## The Bank Robbery defenders, a port invention: the original bots have no Bank Robbery objective play (it is commented
## out of 1.1's bot code). Reads the team's delayed belief about the bag, never its truth or an enemy's position.

const DirectorHost = preload("res://scripts/gameplay/contracts/director_host.gd")
const Bank = preload("res://scripts/gameplay/directors/bank_robbery_director.gd")
const DefendPosts = preload("res://scripts/domain/ai/defend_posts.gd")
const DefendWatch = preload("res://scripts/domain/ai/defend_watch.gd")
const DefendZones = preload("res://scripts/domain/ai/defend_zones.gd")
const TeamRoles = preload("res://scripts/domain/ai/team_roles.gd")
const BotPolicyDataLoader = preload("res://scripts/adapters/ai/bot_policy_data_loader.gd")
const TeamBagKnowledge = preload("res://scripts/domain/ai/team_bag_knowledge.gd")
const PlanDraw = preload("res://scripts/domain/ai/plan_draw.gd")
const Go = preload("res://scripts/domain/ai/behaviours/go_behaviour.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const BotBrain = preload("res://scripts/gameplay/ai/bot_brain.gd")

const PLAN_DEFEND: String = Bank.PLAN_DEFEND
const GUARD_BAG: String = DefendZones.GUARD_BAG
const GUARD_EXIT: String = DefendZones.GUARD_EXIT
const HUNT: String = "hunt"
const MODE: String = "bank_robbery"
const SIDE: String = "defenders"

const ZONE_BAG: String = DefendZones.ZONE_BAG
const ZONE_LOOSE: String = DefendZones.ZONE_LOOSE
const ZONE_EXIT: String = DefendZones.ZONE_EXIT

const RUNNING: String = Bank.RUNNING
const DONE: String = Bank.DONE
const FAILED: String = Bank.FAILED
const KIND_MODE_FACT: String = Bank.KIND_MODE_FACT
const KIND_POST: String = Go.POST_GOAL_KIND

const ZONE_RADIUS_M: float = 12.0
const LINK_REACH_M: float = 3.0
## A whole disc is too much for one tick.
const WATCH_COLUMNS_PER_CALL: int = 3
## A post's goal stops a bot `Go.ARRIVAL_METRES` short.
const AT_POST_M: float = Go.ARRIVAL_METRES + 0.3
const POST_DWELL_MS_MIN: int = 15000
const POST_DWELL_MS_MAX: int = 30000
const CONTACT_SETTLE_MS: int = 8000
## An unreachable or abandoned post (a door shut for the moment) rests this long, then is offered again nudged.
const POST_RETRY_MS: int = 3000
const MAX_POST_FAILURES: int = 8
const NUDGE_M: float = Bank.NUDGE_M
const LOOSE_SAME_M: float = Bank.RETARGET_M
const BAG_LIFT_M: float = 0.9
const EXIT_LIFT_M: float = 0.0
const EXIT_GUARDS_HOLD_BAG_FIRST: bool = true
const BAG_POSTS_CAP: int = 6
## On: a guard pursues nothing beyond `Go.POST_LEASH_METRES` of its post.
const DEFEND_LEASH: bool = true

var host: DirectorHost = null
var bank: Bank = null
## Set before the round is synced.
var exit_guards_hold_bag_first: bool = EXIT_GUARDS_HOLD_BAG_FIRST
## Read at every offer of a post.
var defend_leash: bool = DEFEND_LEASH
var roles: TeamRoles = TeamRoles.new()
## Set, nobody has a role and a defender plays explore and hunt.
var roles_error: String = ""
var deals: int = 0
var redeals: int = 0
var posts_built: int = 0
var watch_built: int = 0

var _round: int = -1
var _team: Array[String] = []
var _roles: Dictionary = {}
var _exits: Dictionary = {}
var _epochs: Dictionary = {}
var _stamps: Dictionary = {}
var _stream := RandomNumberGenerator.new()
var _alive_sig: int = 0
var _tick: int = -1
var _prepare_tick: int = -1
var _queue: Array[Dictionary] = []
var _zones: Dictionary = {}
var _bots: Dictionary = {}
## zone key -> {post index: bot id}.
var _taken: Dictionary = {}


class Zone:
	extends RefCounted
	var kind: String = ""
	var key: String = ""
	var index: int = -1
	var centre: Vector3 = Vector3.ZERO
	var epoch: int = -1
	var posts: Array[Vector3] = []
	var posts_ready: bool = false
	## False: no point saw the place, and the posts are only where the bag's ring has graph.
	var sighted: bool = true
	var blast_safe: bool = true
	var blockers: Array[String] = []
	var watch: Array[Vector3] = []
	var watch_ready: bool = false
	## The watch points are the centre alone, because no link leaves the disc.
	var watch_fallback: bool = false
	var crossings: int = 0
	var watch_column: int = 0
	var found: Array[Dictionary] = []


class DefendBot:
	extends RefCounted
	var active: bool = false
	var zone_key: String = ""
	var zone_kind: String = ""
	var zone_index: int = -1
	var centre: Vector3 = Vector3.ZERO
	var ordered: bool = false
	## On this bot's island.
	var posts: Array[Vector3] = []
	var post_index: int = -1
	var post: Vector3 = Vector3.INF
	var offered: bool = false
	var kind: String = KIND_MODE_FACT
	## post -> match time before which it is not offered again.
	var blocked: Dictionary = {}
	var nudges: Dictionary = {}
	var failures: int = 0
	var retry_ms: int = -1
	var clock_ms: int = 0
	## Kept when a plan ends, so a plan begun again in the same zone goes back to it.
	var last_zone_key: String = ""
	var last_post: Vector3 = Vector3.INF
	var arrived_ms: int = -1
	var next_move_ms: int = 0
	var started_ms: int = 0
	var serial: int = 0
	var rng := RandomNumberGenerator.new()
	var moves: int = 0
	var watch_index: int = -1
	var watch_yaw: float = 0.0
	var faced: Dictionary = {}
	var turns: int = 0
	var facing: float = NAN


func attach(director_host: DirectorHost, director: Bank) -> void:
	host = director_host
	bank = director
	roles = TeamRoles.new()
	roles_error = BotPolicyDataLoader.load_team_roles(roles)
	if not roles_error.is_empty():
		push_warning("Bank Robbery defenders have no quota for this match (%s)" % roles_error)
	_round = -1
	_clear()


func _clear() -> void:
	_team.clear()
	_roles.clear()
	_exits.clear()
	_epochs.clear()
	_stamps.clear()
	_zones.clear()
	_bots.clear()
	_taken.clear()
	_queue.clear()
	_alive_sig = 0
	_tick = -1
	_prepare_tick = -1


## Called just after the bank director has read the mode and the map.
func sync(round_number: int) -> void:
	_clear()
	_round = round_number
	if bank == null or not bank.active:
		return
	var ids: Array = host.roster_ids()
	var brains: Dictionary = host.brain_table()
	# A dormant bot keeps its side byte but is not on the team: dealt a role, it would leave the defenders short a guard.
	var slots: Variant = host.vacant_seats()
	var vacant: Dictionary = slots as Dictionary if slots is Dictionary else {}
	var side: int = -1
	for index: int in ids.size():
		var id: String = str(ids[index])
		if brains.has(id) and not vacant.has(id) and bank.role_of(index) == Bank.DEFENDER:
			_team.append(id)
			var teams: Variant = host.team_state()
			side = int((teams as RefCounted).call("team_of", index))
	if _team.is_empty():
		return
	_stream.seed = PlanDraw.stream_seed(host.match_seed(), "team%d:round%d" % [side, round_number], "roles")
	var rows: Array[Dictionary] = roles.rows_for(MODE, SIDE)
	_roles = TeamRoles.deal(rows, _team, _stream)
	deals += 1
	_assign_exits()
	_alive_sig = _alive_signature()
	_build_queue()


## "guard_bag", "guard_exit" or "hunt"; "" for anyone the quota dealt nothing this round.
func role_of(id: String) -> String:
	return str(_roles.get(id, ""))


func roles_dealt() -> Dictionary:
	return _roles.duplicate()


func exit_of(id: String) -> int:
	return int(_exits.get(id, -1)) if role_of(id) == GUARD_EXIT else -1


## How often a redeal has changed bot `id`'s role this round.
func epoch_of(id: String) -> int:
	return int(_epochs.get(id, 0))


func tick(host_tick: int) -> void:
	if host_tick == _tick or _team.is_empty() or bank == null or not bank.active:
		return
	_tick = host_tick
	var signature: int = _alive_signature()
	if signature == _alive_sig:
		return
	_alive_sig = signature
	var alive: Array[String] = _living()
	if alive.is_empty():
		return
	var rows: Array[Dictionary] = roles.rows_for(MODE, SIDE)
	var before: Dictionary = _roles.duplicate()
	_roles = TeamRoles.redeal(rows, _roles, alive, _stream)
	var changed: bool = false
	for id: String in _team:
		if str(before.get(id, "")) != str(_roles.get(id, "")):
			_epochs[id] = epoch_of(id) + 1
			changed = true
	if changed:
		redeals += 1
	_assign_exits()


func _assign_exits() -> void:
	var holders: Array[String] = []
	for id: String in _living():
		if role_of(id) == GUARD_EXIT:
			holders.append(id)
	var given: Dictionary = DefendPosts.assign_exits(holders, _exits, bank.facts.zone_count(), _stream)
	for id: String in given:
		_exits[id] = given[id]


func _living() -> Array[String]:
	var out: Array[String] = []
	var state: RefCounted = host.bookkeeping()
	var alive: Dictionary = state.get("alive") as Dictionary
	for id: String in _team:
		if bool(alive.get(id, false)) and not bool(state.call("is_held_out", id)):
			out.append(id)
	return out


func _alive_signature() -> int:
	var state: RefCounted = host.bookkeeping()
	var alive: Dictionary = state.get("alive") as Dictionary
	var out: int = 0
	for index: int in _team.size():
		if bool(alive.get(_team[index], false)) and not bool(state.call("is_held_out", _team[index])):
			out |= 1 << index
	return out


func wants_redraw(id: String) -> bool:
	return int(_stamps.get(id, 0)) != epoch_of(id)


## Called for every plan any defender starts.
func stamp(id: String) -> void:
	_stamps[id] = epoch_of(id)


## A loose bag's zone is not queued: it is built when first needed.
func _build_queue() -> void:
	_queue.clear()
	for index: int in bank.facts.pedestals.size():
		_queue.append({"kind": ZONE_BAG, "index": index, "stage": "posts"})
		_queue.append({"kind": ZONE_BAG, "index": index, "stage": "watch"})
	for index: int in bank.facts.zone_count():
		_queue.append({"kind": ZONE_EXIT, "index": index, "stage": "posts"})
		_queue.append({"kind": ZONE_EXIT, "index": index, "stage": "watch"})


## At most one stage a tick, and never inside a think that does other work of this director: the freeze gives it
## the ticks.
func prepare(host_tick: int) -> bool:
	if host_tick == _prepare_tick or _queue.is_empty() or bank == null or not bank.active:
		return false
	_prepare_tick = host_tick
	var item: Dictionary = _queue.pop_front()
	var zone: Zone = _zone_for(str(item.kind), int(item.index), Vector3.INF)
	if zone == null:
		return false
	if str(item.stage) == "posts":
		_ensure_posts(zone)
	else:
		_ensure_watch(zone)
		if not zone.watch_ready:
			_queue.push_front(item)
	return true


func queued() -> int:
	return _queue.size()


## Only recorded, nothing built.
func _zone_for(kind: String, index: int, centre: Vector3) -> Zone:
	var key: String = ""
	match kind:
		ZONE_BAG:
			if index < 0 or index >= bank.facts.pedestals.size():
				return null
			key = "bag:%d" % index
			centre = bank.facts.pedestals[index].point
		ZONE_EXIT:
			if index < 0 or index >= bank.facts.zone_count():
				return null
			key = "exit:%d" % index
			centre = bank.facts.zone_centre(index)
		ZONE_LOOSE:
			if not centre.is_finite():
				return null
			key = "loose:%d:%d" % [roundi(centre.x), roundi(centre.z)]
		_:
			return null
	var zone: Zone = _zones.get(key) as Zone
	if zone == null:
		zone = Zone.new()
		zone.kind = kind
		zone.key = key
		zone.index = index
		zone.centre = centre
		_zones[key] = zone
	return zone


func _ensure_posts(zone: Zone) -> void:
	var facts: Object = bank.facts
	if zone.posts_ready and (zone.kind == ZONE_EXIT or zone.epoch == int(facts.epoch)):
		return
	zone.posts_ready = true
	zone.epoch = int(facts.epoch)
	posts_built += 1
	zone.blockers = []
	var blockers: Array[Vector3] = []
	var candidates: Array[Vector3]
	var chosen: Dictionary
	if zone.kind == ZONE_EXIT:
		candidates = facts.sighted_points(zone.centre, DefendPosts.EXIT_POST_MIN_M, DefendPosts.EXIT_POST_MAX_M, DefendPosts.EXIT_POST_IDEAL_M, DefendPosts.POST_DY_MAX_M, EXIT_LIFT_M, zone.blockers)
		chosen = DefendPosts.choose_posts(candidates, zone.centre, DefendPosts.EXIT_POST_MIN_M, DefendPosts.EXIT_POST_MAX_M, DefendPosts.EXIT_POST_IDEAL_M, blockers)
		zone.sighted = not chosen.posts.is_empty()
		if not zone.sighted:
			candidates = facts.sighted_points(zone.centre, DefendPosts.EXIT_POST_MIN_M, DefendPosts.EXIT_POST_MAX_M, DefendPosts.EXIT_POST_IDEAL_M, DefendPosts.POST_DY_MAX_M, EXIT_LIFT_M, zone.blockers, false)
			chosen = DefendPosts.choose_posts(candidates, zone.centre, DefendPosts.EXIT_POST_MIN_M, DefendPosts.EXIT_POST_MAX_M, DefendPosts.EXIT_POST_IDEAL_M, blockers)
	else:
		var enclosure: Dictionary = facts.enclosure(zone.index) if zone.kind == ZONE_BAG else facts.stands_at(SourceSpace.point(zone.centre))
		zone.blockers.assign(enclosure.blockers as Array)
		blockers = facts.breakable_points(zone.blockers)
		var wanted: int = _bag_post_count()
		candidates = facts.sighted_points(zone.centre, DefendPosts.BAG_POST_MIN_M, DefendPosts.BAG_POST_MAX_M, DefendPosts.BAG_POST_IDEAL_M, DefendPosts.POST_DY_MAX_M, BAG_LIFT_M, zone.blockers)
		chosen = DefendPosts.choose_posts(candidates, zone.centre, DefendPosts.BAG_POST_MIN_M, DefendPosts.BAG_POST_MAX_M, DefendPosts.BAG_POST_IDEAL_M, blockers, wanted)
		zone.sighted = not chosen.posts.is_empty()
		if not zone.sighted:
			candidates = facts.sighted_points(zone.centre, DefendPosts.BAG_POST_MIN_M, DefendPosts.BAG_POST_MAX_M, DefendPosts.BAG_POST_IDEAL_M, DefendPosts.POST_DY_MAX_M, BAG_LIFT_M, zone.blockers, false)
			chosen = DefendPosts.choose_posts(candidates, zone.centre, DefendPosts.BAG_POST_MIN_M, DefendPosts.BAG_POST_MAX_M, DefendPosts.BAG_POST_IDEAL_M, blockers, wanted)
	zone.posts.assign(chosen.posts as Array)
	zone.blast_safe = bool(chosen.safe)


func _bag_post_count() -> int:
	return DefendZones.bag_post_count(_team.size(), exit_guards_hold_bag_first, BAG_POSTS_CAP)


func _ensure_watch(zone: Zone) -> void:
	if zone.watch_ready:
		return
	var facts: Object = bank.facts
	var total: int = int(facts.boundary_columns(zone.centre, ZONE_RADIUS_M))
	zone.found.append_array(facts.boundary_crossings(zone.centre, ZONE_RADIUS_M, LINK_REACH_M, DefendPosts.POST_DY_MAX_M, zone.watch_column, WATCH_COLUMNS_PER_CALL))
	zone.watch_column += WATCH_COLUMNS_PER_CALL
	if zone.watch_column < total:
		return
	zone.watch_ready = true
	watch_built += 1
	zone.crossings = zone.found.size()
	zone.watch.assign(DefendPosts.openings(zone.found))
	zone.found = []
	zone.watch_fallback = zone.watch.is_empty()
	if zone.watch_fallback:
		zone.watch = [zone.centre]


func zone_info(key: String) -> Dictionary:
	var zone: Zone = _zones.get(key) as Zone
	if zone == null:
		return {}
	return {
		"kind": zone.kind, "key": zone.key, "centre": zone.centre, "posts": zone.posts.duplicate(), "posts_ready": zone.posts_ready,
		"sighted": zone.sighted, "blast_safe": zone.blast_safe, "blockers": zone.blockers.duplicate(),
		"watch": zone.watch.duplicate(), "watch_ready": zone.watch_ready, "watch_fallback": zone.watch_fallback, "crossings": zone.crossings,
	}


func _choices(id: String, role: String, bag: TeamBagKnowledge, here: Vector3) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var exits: int = bank.facts.zone_count()
	if role == GUARD_BAG:
		match bag.state():
			TeamBagKnowledge.HOME:
				var best: int = _nearest_pedestal(bag, here)
				if best >= 0:
					out.append({"kind": ZONE_BAG, "index": best, "centre": Vector3.INF})
				return out
			TeamBagKnowledge.DROPPED:
				var at: Vector3 = bag.believed_position(here)
				if at.is_finite():
					out.append({"kind": ZONE_LOOSE, "index": -1, "centre": at})
				return out
		out.append_array(DefendZones.exit_ring(_least_guarded(), exits))
		return out
	if role == GUARD_EXIT and exits > 0:
		if exit_guards_hold_bag_first:
			match bag.state():
				TeamBagKnowledge.HOME:
					var best: int = _nearest_pedestal(bag, here)
					if best >= 0:
						out.append({"kind": ZONE_BAG, "index": best, "centre": Vector3.INF})
				TeamBagKnowledge.DROPPED:
					var mine: DefendBot = _bots.get(id) as DefendBot
					var at: Vector3 = bag.believed_position(here)
					if at.is_finite() and not (mine != null and mine.last_zone_key.begins_with("exit:")):
						out.append({"kind": ZONE_LOOSE, "index": -1, "centre": at})
		out.append_array(DefendZones.exit_ring(maxi(exit_of(id), 0), exits))
	return out


func _nearest_pedestal(bag: TeamBagKnowledge, here: Vector3) -> int:
	return DefendZones.nearest_pedestal(bank.facts.pedestal_points(), bag, here)


## Counting guard_exit bots and redirected guard_bag bots; a tie goes to the team's stream.
func _least_guarded() -> int:
	var exits: int = bank.facts.zone_count()
	if exits <= 0:
		return 0
	var counts: Array[int] = []
	counts.resize(exits)
	counts.fill(0)
	for id: String in _living():
		var role: String = role_of(id)
		if role == GUARD_EXIT and exit_of(id) >= 0:
			counts[exit_of(id) % exits] += 1
		elif role == GUARD_BAG:
			var other: DefendBot = _bots.get(id) as DefendBot
			if other != null and other.active and other.zone_kind == ZONE_EXIT:
				counts[other.zone_index % exits] += 1
	var tied: Array[int] = DefendZones.fewest(counts)
	return tied[int(_stream.randi() % tied.size())]


func _matters(bot: DefendBot, role: String, bag: TeamBagKnowledge) -> bool:
	if not DefendZones.role_holds(role, bot.zone_kind, bot.zone_index, bag, exit_guards_hold_bag_first):
		return false
	return bot.zone_kind != ZONE_LOOSE or DefendZones.loose_still_there(bag, bot.centre, bot.post, LOOSE_SAME_M)


## False, changing nothing, when the bot is not a guard or has no reachable post. `ordered`, an exit centre or
## pedestal point a team planner's order names, is tried first.
func begin(id: String, observation: RefCounted, brain: BotBrain, bag: TeamBagKnowledge, now: int, roll: float, ordered: Variant = null) -> bool:
	if bank == null or not bank.active:
		return false
	var role: String = role_of(id)
	if role != GUARD_BAG and role != GUARD_EXIT:
		return false
	var bot: DefendBot = _bot(id)
	_stop(id, bot, brain)
	bank.facts.poll(now)
	var here: Vector3 = observation.self_position
	var choices: Array[Dictionary] = _choices(id, role, bag, here)
	var ordered_exit: int = _exit_at(ordered)
	var ordered_bag: int = _pedestal_at(ordered) if ordered_exit < 0 else -1
	if ordered_bag >= 0 and not _bag_home_at(bag, ordered_bag):
		ordered_bag = -1
	if ordered_exit >= 0:
		choices.push_front({"kind": ZONE_EXIT, "index": ordered_exit, "centre": Vector3.INF})
	elif ordered_bag >= 0:
		choices.push_front({"kind": ZONE_BAG, "index": ordered_bag, "centre": Vector3.INF})
	for choice: Dictionary in choices:
		var zone: Zone = _zone_for(str(choice.kind), int(choice.index), choice.centre as Vector3)
		if zone == null:
			continue
		_ensure_posts(zone)
		var usable: Array[Vector3] = bank.joined(here, zone.posts)
		if usable.is_empty():
			continue
		bot.zone_key = zone.key
		bot.zone_kind = zone.kind
		bot.zone_index = zone.index
		bot.centre = zone.centre
		bot.posts = usable
		bot.blocked = {}
		bot.nudges = {}
		bot.failures = 0
		bot.retry_ms = -1
		bot.clock_ms = now
		bot.started_ms = now
		bot.serial += 1
		bot.rng.seed = PlanDraw.stream_seed(host.match_seed(), id, "defend") + bot.serial
		# A crowded bag zone's extra posts are taken only when the first `MAX_POSTS` are held.
		var first: int = int(roll * float(mini(usable.size(), DefendPosts.MAX_POSTS)))
		if zone.key == bot.last_zone_key:
			var kept: int = usable.find(bot.last_post)
			if kept >= 0:
				first = kept
		var picked: int = _free_post(id, bot, first)
		if picked < 0:
			continue
		if not _offer(id, bot, picked):
			continue
		bot.active = true
		bot.ordered = (zone.kind == ZONE_EXIT and zone.index == ordered_exit) or (zone.kind == ZONE_BAG and zone.index == ordered_bag)
		return true
	_stop(id, bot, brain)
	return false


func _exit_at(at: Variant) -> int:
	if not at is Vector3:
		return -1
	for index: int in bank.facts.zone_count():
		if bank.facts.zone_centre(index) == at:
			return index
	return -1


func _pedestal_at(at: Variant) -> int:
	if not at is Vector3:
		return -1
	var points: PackedVector3Array = bank.facts.pedestal_points()
	for index: int in points.size():
		if points[index] == at:
			return index
	return -1


func _bag_home_at(bag: TeamBagKnowledge, index: int) -> bool:
	return bag.state() == TeamBagKnowledge.HOME and not bag.known_empty(index)


func zone_centre_of(id: String) -> Vector3:
	var bot: DefendBot = _bots.get(id) as DefendBot
	return bot.centre if bot != null and bot.active else Vector3.INF


func _free_post(id: String, bot: DefendBot, first: int) -> int:
	var count: int = bot.posts.size()
	var taken: Dictionary = _taken.get(bot.zone_key, {}) as Dictionary
	var free: Array[int] = []
	for step: int in count:
		var index: int = (first + step) % count
		if int(bot.blocked.get(bot.posts[index], -1)) > bot.clock_ms:
			continue
		var holder: String = str(taken.get(index, ""))
		if not holder.is_empty() and holder != id and _holds(holder, bot.zone_key, index):
			continue
		free.append(index)
	if free.is_empty():
		return -1
	if free.size() <= _reserved_posts(id, bot):
		return -1
	return free[0]


## For a guard_exit at a bag zone, one post kept for each living guard_bag that holds none of it, so that the
## guards the bag was dealt are not crowded out of it.
func _reserved_posts(id: String, bot: DefendBot) -> int:
	if role_of(id) != GUARD_EXIT or bot.zone_kind == ZONE_EXIT:
		return 0
	var reserved: int = 0
	for other_id: String in _living():
		if role_of(other_id) != GUARD_BAG:
			continue
		var other: DefendBot = _bots.get(other_id) as DefendBot
		if other == null or not other.active or other.zone_key != bot.zone_key:
			reserved += 1
	return reserved


func _holds(holder: String, key: String, index: int) -> bool:
	var other: DefendBot = _bots.get(holder) as DefendBot
	return other != null and other.active and other.zone_key == key and other.post_index == index


func _offer(id: String, bot: DefendBot, index: int) -> bool:
	var point: Vector3 = bot.posts[index]
	point.x += NUDGE_M * float(int(bot.nudges.get(index, 0)))
	var kind: String = KIND_POST if defend_leash else KIND_MODE_FACT
	if not host.offer_goal(id, point, kind, true):
		return false
	_claim(id, bot, index)
	bot.kind = kind
	bot.post = point
	bot.last_zone_key = bot.zone_key
	bot.last_post = bot.posts[index]
	bot.offered = true
	bot.arrived_ms = -1
	bot.facing = NAN
	return true


func _claim(id: String, bot: DefendBot, index: int) -> void:
	_release(id, bot)
	var taken: Dictionary = _taken.get(bot.zone_key, {}) as Dictionary
	taken[index] = id
	_taken[bot.zone_key] = taken
	bot.post_index = index


func _release(id: String, bot: DefendBot) -> void:
	if bot.post_index < 0:
		return
	var taken: Dictionary = _taken.get(bot.zone_key, {}) as Dictionary
	if str(taken.get(bot.post_index, "")) == id:
		taken.erase(bot.post_index)
	bot.post_index = -1


## `DONE` when the zone stops mattering. While `order_stands`, a plan begun on an ordered exit holds it regardless,
## and one on an ordered bag zone holds it while the team believes that bag home.
func step(id: String, observation: RefCounted, brain: BotBrain, bag: TeamBagKnowledge, now: int, sighting: bool, temperament: Dictionary, order_stands: bool = false) -> String:
	var bot: DefendBot = _bots.get(id) as DefendBot
	if bot == null or not bot.active:
		return FAILED
	bank.facts.poll(now)
	bot.clock_ms = now
	var held: bool = order_stands and bot.ordered and (bot.zone_kind != ZONE_BAG or _bag_home_at(bag, bot.zone_index))
	if not held and not _matters(bot, role_of(id), bag):
		return DONE
	var zone: Zone = _zones.get(bot.zone_key) as Zone
	if zone == null:
		return FAILED
	if zone.kind != ZONE_EXIT and zone.epoch != int(bank.facts.epoch):
		# A breakable at the bag changed (a safe was blown): its posts are chosen again with the plan.
		return DONE
	var memory: RefCounted = brain.memory
	var engaged: bool = sighting or bool(observation.visible_enemy) or bool(observation.contact) or bool(memory.has_location)
	var ended: bool = not bool(memory.goal_active) and str(memory.goal_outcome) != "" \
			and memory.goal_point == bot.post and str(memory.goal_kind) == bot.kind
	if bot.offered and ended:
		bot.blocked[bot.posts[bot.post_index]] = now + POST_RETRY_MS
		bot.nudges[bot.post_index] = int(bot.nudges.get(bot.post_index, 0)) + 1
		bot.failures += 1
		bot.offered = false
		if bot.failures > MAX_POST_FAILURES:
			return FAILED
		if not _go_to_next(id, bot, bot.post_index + 1):
			bot.retry_ms = now + 1000
	elif not bot.offered and bot.retry_ms >= 0:
		if now >= bot.retry_ms:
			bot.retry_ms = -1 if _go_to_next(id, bot, maxi(bot.post_index, 0)) else now + 1000
	elif bot.offered and not bool(memory.goal_active) and brain.goal_offer == null and not engaged:
		if not _offer(id, bot, bot.post_index):
			return FAILED
	if engaged and bot.arrived_ms >= 0:
		bot.next_move_ms = maxi(bot.next_move_ms, now + CONTACT_SETTLE_MS)
	var here: Vector3 = observation.self_position
	var at_post: bool = Vector2(bot.post.x - here.x, bot.post.z - here.z).length() <= AT_POST_M
	if at_post and bot.arrived_ms < 0 and bot.offered:
		bot.arrived_ms = now
		var span: float = float(POST_DWELL_MS_MAX - POST_DWELL_MS_MIN)
		var scale: float = DefendWatch.PATIENCE_BASE + DefendWatch.PATIENCE_SPAN * clampf(float(temperament.get("patience", 0.5)), 0.0, 1.0)
		bot.next_move_ms = now + int(round((float(POST_DWELL_MS_MIN) + bot.rng.randf() * span) * scale))
	if bot.arrived_ms >= 0 and at_post:
		if not engaged and now >= bot.next_move_ms and bot.posts.size() > 1 and not _move_on(id, bot):
			bot.next_move_ms = now + POST_DWELL_MS_MIN
		_watch(bot, zone, now, float(temperament.get("patience", 0.5)), id, engaged)
	elif not is_nan(bot.facing):
		_face(id, bot, NAN)
	return RUNNING


func _go_to_next(id: String, bot: DefendBot, from: int) -> bool:
	var count: int = bot.posts.size()
	if count == 0:
		return false
	var next: int = _free_post(id, bot, from % count)
	if next < 0:
		return false
	return _offer(id, bot, next)


func _move_on(id: String, bot: DefendBot) -> bool:
	var current: int = bot.post_index
	var next: int = _free_post(id, bot, (current + 1) % bot.posts.size())
	if next < 0 or next == current:
		return false
	if not _offer(id, bot, next):
		return false
	bot.moves += 1
	return true


## Every think, since the schedule is pure and reads only the clock.
func _watch(bot: DefendBot, zone: Zone, now: int, patience: float, id: String, engaged: bool) -> void:
	if not zone.watch_ready:
		_ensure_watch(zone)
		if not zone.watch_ready:
			return
	var seed_value: int = PlanDraw.stream_seed(host.match_seed(), id, "defend") + bot.serial * 7919
	var answer: Dictionary = DefendWatch.schedule(zone.watch, bot.post, now, bot.arrived_ms, patience, seed_value)
	if answer.is_empty():
		return
	var index: int = int(answer.index)
	if index != bot.watch_index:
		bot.watch_index = index
		bot.turns += 1
		bot.faced[index] = int(bot.faced.get(index, 0)) + 1
	bot.watch_yaw = float(answer.yaw)
	_face(id, bot, NAN if engaged else bot.watch_yaw)


## NAN takes the facing back. The session refuses a bot with no standing held offer, which then has no facing.
func _face(id: String, bot: DefendBot, yaw: float) -> void:
	if is_nan(yaw) and is_nan(bot.facing):
		return
	bot.facing = yaw if host.set_goal_yaw(id, yaw) else NAN


## Safe to call twice.
func end(id: String, brain: BotBrain) -> void:
	var bot: DefendBot = _bots.get(id) as DefendBot
	if bot == null:
		return
	_stop(id, bot, brain)


func _stop(id: String, bot: DefendBot, _brain: BotBrain) -> void:
	if bot.offered:
		host.withdraw_goal_if(id, bot.kind, bot.post)
	_release(id, bot)
	bot.active = false
	bot.ordered = false
	bot.offered = false
	bot.post = Vector3.INF
	bot.zone_key = ""
	bot.zone_kind = ""
	bot.zone_index = -1
	bot.arrived_ms = -1
	bot.watch_index = -1
	bot.facing = NAN
	bot.posts = []
	bot.faced = {}
	bot.turns = 0
	bot.moves = 0


func on_dead(id: String) -> void:
	var bot: DefendBot = _bots.get(id) as DefendBot
	if bot == null:
		return
	_release(id, bot)
	bot.active = false


func _bot(id: String) -> DefendBot:
	var bot: DefendBot = _bots.get(id) as DefendBot
	if bot == null:
		bot = DefendBot.new()
		_bots[id] = bot
	return bot


func info(id: String) -> Dictionary:
	var bot: DefendBot = _bots.get(id) as DefendBot
	if bot == null or not bot.active:
		return {}
	return {
		"zone_key": bot.zone_key, "zone_kind": bot.zone_kind, "zone_index": bot.zone_index, "centre": bot.centre,
		"post": bot.post, "post_index": bot.post_index, "posts": bot.posts.duplicate(), "offered": bot.offered, "kind": bot.kind,
		"arrived_ms": bot.arrived_ms, "next_move_ms": bot.next_move_ms, "moves": bot.moves,
		"watch_index": bot.watch_index, "watch_yaw": bot.watch_yaw, "faced": bot.faced.duplicate(), "turns": bot.turns,
		"facing": bot.facing, "blocked": bot.blocked.size(), "failures": bot.failures, "retry_ms": bot.retry_ms,
	}
