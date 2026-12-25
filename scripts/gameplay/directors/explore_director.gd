extends RefCounted
## Offers idle bots cells to explore using only supplied observations. Each bot keeps its
## cell memory across deaths and forgets it on round change or match restart.

const DirectorHost = preload("res://scripts/gameplay/contracts/director_host.gd")
const Arena = preload("res://scripts/gameplay/contracts/arena.gd")
const ExploreMemory = preload("res://scripts/domain/ai/explore_memory.gd")
const ExploreCellGraph = preload("res://scripts/domain/ai/explore_cell_graph.gd")
const ExplorePlanner = preload("res://scripts/domain/ai/explore_planner.gd")
const ExploreTeamChannel = preload("res://scripts/domain/ai/explore_team_channel.gd")
const ExploreCellSource = preload("res://scripts/adapters/maps/explore_cell_source.gd")
const VisibilityProvider = preload("res://scripts/domain/ai/visibility_provider.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const BotBrain = preload("res://scripts/gameplay/ai/bot_brain.gd")
const GoalOffer = preload("res://scripts/gameplay/ai/goal_offer.gd")
const ExploreOptions = preload("res://scripts/domain/ai/explore_options.gd")

const MODE_EXPLORE: String = ExploreOptions.MODE_EXPLORE
const MODES: Array[String] = ExploreOptions.MODES
const DEFAULT_DELAY_MS: int = ExploreOptions.DEFAULT_DELAY_MS
const GOAL_KIND: String = "explore"
## The blind range applies without a visibility provider that can answer; a pair merges at most once per interval.
const GOSSIP_RANGE_M: float = 25.0
const GOSSIP_BLIND_RANGE_M: float = 10.0
const GOSSIP_INTERVAL_MS: int = 1000
## Chest height, the height the map's visibility data was validated at; the feet never were. The cone and the
## range are tested on the unlifted positions.
const PLACE_HEIGHT_M: float = 0.88
## The policy ignores an offer identical to the goal it just finished.
const REPEAT_BLOCK_MS: int = 5000
## That many unreachable targets in a row mean the fault is where the bot stands: it roams for `STALL_ROAM_MS`.
const STALL_UNREACHABLE: int = 3
const STALL_ROAM_MS: int = 20000
## In cells, flat. The policy's own radius is 2 m; a bot farther away was told "arrived" by a route that ended short.
const ARRIVED_WITHIN_CELLS: float = 0.6
## That many goals in a row ending within `NO_PROGRESS_CELLS` of the streak's start hand the bot to Roam.
const NO_PROGRESS_GOALS: int = 6
const NO_PROGRESS_CELLS: float = 1.0
const TARGET_LOG_SIZE: int = 64
## A choice is a Dijkstra search over the cell graph, and at match start every bot chooses on the same tick.
const MAX_CHOICES_PER_TICK: int = 4

var mode: String = MODE_EXPLORE
## "" means the mode's default: "team" where the mode has sides, else "own".
var sharing: String = ""
var delay_ms: int = DEFAULT_DELAY_MS

## Null when Explore is off.
var graph: ExploreCellGraph = null
## "ready", or why Explore is off for this match ("classic", "no_navigation_graph", a build error).
var status: String = "unattached"
var effective_sharing: String = ExploreOptions.SHARING_OWN
var build_usec: int = 0
var anchors_usec: int = 0

var host: DirectorHost = null
var _ready: bool = false
var _bots: Dictionary = {}
## island -> {cell: anchor}
var _anchors: Dictionary = {}
## side -> {memory, channel}
var _teams: Dictionary = {}
## Gossip pair key -> the match time of their last merge.
var _pair_ms: Dictionary = {}
var _round: int = -1
var _clock_ms: int = 0
## A handle means something only to the provider that gave it, so another provider empties them.
var _handle_provider: VisibilityProvider = null
## island -> {cell: handle}. The anchors never move in a match.
var _anchor_handles: Dictionary = {}
var _source: ExploreCellSource = null
var _choice_tick: int = -1
var _choices_this_tick: int = 0
var deferred_choices: int = 0
## Broken breakables' gates, read at most once per session tick, on the first choice.
var _open_gates: PackedByteArray = PackedByteArray()
var _open_gates_tick: int = -1


## What a bot keeps between lives.
class BotExplore:
	var memory: ExploreMemory = ExploreMemory.new()
	var rng := RandomNumberGenerator.new()
	## cell -> the match time until which the planner may not choose it.
	var blocked: Dictionary = {}
	var index: int = -1
	var island: int = -1
	var life: int = -1
	var target_cell: Vector2i = ExploreCellGraph.NO_CELL
	var target_anchor: Vector3 = Vector3.ZERO
	var targets: Array[Vector2i] = []
	var choices: int = 0
	var fallbacks: int = 0
	var blocks: int = 0
	var failures_in_a_row: int = 0
	var roam_until_ms: int = 0
	var stalls: int = 0
	var false_arrivals: int = 0
	## `streak_origin` is valid while `streak_goals` is above zero.
	var streak_goals: int = 0
	var streak_origin: Vector3 = Vector3.ZERO
	var no_progress_stalls: int = 0
	## The hunt plan's focus; a negative radius means none.
	var focus_point: Vector3 = Vector3.ZERO
	var focus_radius_m: float = -1.0
	var focused_choices: int = 0
	var focus_misses: int = 0


static func config_error(explore: Variant, explore_sharing: Variant, report_delay_ms: Variant) -> String:
	return ExploreOptions.config_error(explore, explore_sharing, report_delay_ms)


func configure(explore: String, explore_sharing: String, report_delay_ms: int) -> void:
	mode = explore
	sharing = explore_sharing
	delay_ms = report_delay_ms


## Builds the cell graph now, not lazily in play, where a cold build is a hitch. Returns "" or the reason Explore
## is off, and the match then runs as classic.
func attach(director_host: DirectorHost) -> String:
	host = director_host
	_bots.clear()
	_anchors.clear()
	_teams.clear()
	_pair_ms.clear()
	_handle_provider = null
	_anchor_handles.clear()
	_round = -1
	_clock_ms = 0
	_choice_tick = -1
	_choices_this_tick = 0
	deferred_choices = 0
	_ready = false
	graph = null
	_source = null
	_open_gates = PackedByteArray()
	_open_gates_tick = -1
	var rules: Variant = director_host.team_state()
	effective_sharing = ExploreOptions.effective_sharing(sharing, rules != null)
	if mode != MODE_EXPLORE:
		status = ExploreOptions.MODE_CLASSIC
		return ""
	return _build()


func _build() -> String:
	var arena: Arena = host.arena_definition()
	var navigation: Variant = arena.navigation if arena != null else null
	if navigation == null or not navigation.has_method("point_ids"):
		status = "no_navigation_graph"
		_warn(arena, status)
		return status
	var source := ExploreCellSource.new()
	var identity: String = str(arena.map_facts().get("bsp_sha256", ""))
	var error: String = source.build(navigation, ExploreCellGraph.DEFAULT_CELL_SIZE, identity)
	build_usec = source.build_usec
	if not error.is_empty():
		status = error
		_warn(arena, error)
		return error
	_source = source
	graph = source.graph
	# Every island's anchor table now, so that no think in play pays for one.
	var anchors_began: int = Time.get_ticks_usec()
	for island: int in graph.island_ids():
		_anchors_of(island)
	anchors_usec = Time.get_ticks_usec() - anchors_began
	_ready = true
	status = "ready"
	return ""


## Logged once per match, and only for a real map: a flat test arena has no graph by design.
func _warn(arena: Arena, reason: String) -> void:
	var map_id: String = arena.map_name() if arena != null else ""
	if not map_id.is_empty():
		push_warning("Explore is off for this match (%s): bots roam" % reason)


func is_active() -> bool:
	return mode == MODE_EXPLORE and _ready


## Classic withdraws every explore offer at once. Explore builds the graph if the match started as classic, which
## is a hitch; ask for it before play where that matters.
func set_mode(value: String) -> String:
	if value not in MODES:
		return "invalid_bot_explore"
	mode = value
	if mode == ExploreOptions.MODE_CLASSIC:
		status = ExploreOptions.MODE_CLASSIC
		_withdraw_all()
		return ""
	if _ready:
		status = "ready"
		return ""
	if host == null:
		return ""
	return _build()


## Forgets what the old mode gathered.
func set_sharing(value: String) -> String:
	if value != "" and value not in ExploreOptions.SHARINGS:
		return "invalid_explore_sharing"
	sharing = value
	if host != null:
		var rules: Variant = host.team_state()
		effective_sharing = ExploreOptions.effective_sharing(sharing, rules != null)
	_forget_everything()
	return ""


## Null before the bot's first think.
func memory_of(id: String) -> ExploreMemory:
	var bot: BotExplore = _bots.get(id) as BotExplore
	return bot.memory if bot != null else null


func team_memory_of(id: String) -> ExploreMemory:
	var bot: BotExplore = _bots.get(id) as BotExplore
	if bot == null:
		return null
	var team: Dictionary = _team_for(bot)
	return team.get("memory") as ExploreMemory if not team.is_empty() else null


## Oldest first.
func targets_of(id: String) -> Array[Vector2i]:
	var bot: BotExplore = _bots.get(id) as BotExplore
	if bot == null:
		return [] as Array[Vector2i]
	return bot.targets.duplicate()


## {cell: until_ms}
func blocked_of(id: String) -> Dictionary:
	var bot: BotExplore = _bots.get(id) as BotExplore
	return bot.blocked.duplicate() if bot != null else {}


## From the session seed and the bot's id, nothing else.
func rng_seed_of(id: String) -> int:
	return _bot(id).rng.seed


func info(id: String) -> Dictionary:
	var bot: BotExplore = _bots.get(id) as BotExplore
	if bot == null:
		return {}
	return {
		"island": bot.island, "target_cell": bot.target_cell, "target_anchor": bot.target_anchor,
		"choices": bot.choices, "fallbacks": bot.fallbacks, "blocks": bot.blocks, "stalls": bot.stalls,
		"false_arrivals": bot.false_arrivals, "no_progress_stalls": bot.no_progress_stalls,
		"visited": bot.memory.visited_count(), "seen": bot.memory.seen_count(),
	}


## Every think, before the driver hands the goal fields over. With `choose` false (the plan tier) it marks and
## shares but never offers: the map knowledge goes on under every plan. `explore_pending` stops the session handing
## a roam point to a bot whose choice was put off.
func update(id: String, observation: RefCounted, brain: BotBrain, sighting: bool, choose: bool = true) -> void:
	brain.explore_pending = false
	if mode != MODE_EXPLORE or not _ready or not bool(observation.self_alive):
		return
	FrameProfiler.begin(&"bots/explore")
	_update(id, observation, brain, sighting, choose)
	FrameProfiler.end(&"bots/explore")


func _update(id: String, observation: RefCounted, brain: BotBrain, sighting: bool, choose: bool) -> void:
	var now: int = int(observation.host_time_ms)
	_sync_clock(now)
	var bot: BotExplore = _bot(id)
	var position: Vector3 = observation.self_position
	var life: int = host.life_generation(id)
	if life != bot.life:
		# A new life: the walk ends, the map knowledge stays.
		bot.life = life
		_drop_target(bot, id)
		# The spawn point is not the pit the last life ended in.
		bot.failures_in_a_row = 0
		bot.streak_goals = 0
		bot.roam_until_ms = 0
		bot.island = -1
	if bot.island < 0:
		bot.island = _source.island_of_position(_navigation(), position)
		if bot.island < 0:
			return
	var cell: Vector2i = graph.resolve_cell(bot.island, position)
	if cell == ExploreCellGraph.NO_CELL:
		return
	bot.memory.mark_visit(cell, now)
	FrameProfiler.begin(&"explore/view")
	var seen: Array[Vector2i] = cells_in_view(bot.island, position, float(observation.self_aim_yaw))
	bot.memory.mark_seen(seen, now)
	FrameProfiler.end(&"explore/view")
	if FrameProfiler.enabled:
		FrameProfiler.count(&"explore view cells", seen.size())
	var team: Dictionary = _team_for(bot)
	if not team.is_empty():
		var channel: ExploreTeamChannel = team.channel
		channel.report_visit(cell, now)
		channel.report_seen(seen, now)
		channel.deliver(now, team.memory)
	elif effective_sharing == ExploreOptions.SHARING_GOSSIP:
		_gossip(bot, id, position, now)
	var memory: RefCounted = brain.memory
	if bot.target_cell != ExploreCellGraph.NO_CELL and not bool(memory.goal_active) and str(memory.goal_outcome) != "" \
			and str(memory.goal_kind) == GOAL_KIND and memory.goal_point == bot.target_anchor:
		match str(memory.goal_outcome):
			"arrived":
				if _reached(bot, position):
					bot.memory.mark_visit(bot.target_cell, now)
					bot.failures_in_a_row = 0
				else:
					# Told "arrived" far from the target: a failure, and no visit.
					bot.false_arrivals += 1
					_fail_target(bot, now)
			"unreachable", "abandoned":
				# A body in the way says nothing about the cell; the goal still counts toward the no-progress
				# streak. The follower was reset with the goal, so it is asked about this anchor.
				if not (str(memory.goal_outcome) == "unreachable" and brain.follower != null and brain.follower.take_body_blocked(bot.target_anchor)):
					_fail_target(bot, now)
		_count_goal(bot, position, now)
		bot.target_cell = ExploreCellGraph.NO_CELL
	# Nothing is offered while the bot is fighting, investigating or already walking a goal.
	if sighting or bool(observation.contact) or bool(memory.has_location) or bool(memory.goal_active):
		return
	if not choose or now < bot.roam_until_ms:
		return
	var standing: GoalOffer = brain.goal_offer
	if standing != null:
		# Somebody else's offer, or an explore offer the bot has not taken up yet, is left alone.
		if standing.kind != GOAL_KIND or not standing.finished_by(memory):
			return
		brain.goal_offer = null
	if not _may_choose(int(observation.host_tick)):
		brain.explore_pending = true
		deferred_choices += 1
		return
	FrameProfiler.begin(&"explore/choose")
	_choose(id, bot, brain, observation, team, now)
	FrameProfiler.end(&"explore/choose")


## The provider is read now, not kept, so one installed during the match is asked; one that cannot answer rules
## nothing out. Never `may_see`: a wrapper that judges the exact two points must not thin what a bot has seen of
## the map. Handles are described in the design document.
func cells_in_view(island: int, position: Vector3, yaw: float) -> Array[Vector2i]:
	var anchors: Dictionary = _anchors_of(island)
	var cone: float = host.view_cone_degrees()
	var provider: VisibilityProvider = host.visibility_provider() as VisibilityProvider
	if provider == null or not provider.built:
		return ExploreMemory.cells_in_view(position, yaw, cone, ExploreMemory.DEFAULT_RANGE_M, graph.cell_size, anchors, Callable())
	return ExploreMemory.cells_in_view_by_handle(
		position, yaw, cone, ExploreMemory.DEFAULT_RANGE_M, graph.cell_size, anchors,
		provider, provider.locate(position + Vector3.UP * PLACE_HEIGHT_M), _anchor_handles_of(island, provider))


## Once per provider and island.
func _anchor_handles_of(island: int, provider: VisibilityProvider) -> Dictionary:
	if provider != _handle_provider:
		_handle_provider = provider
		_anchor_handles.clear()
	if not _anchor_handles.has(island):
		var anchors: Dictionary = _anchors_of(island)
		var handles: Dictionary = {}
		for cell: Vector2i in anchors:
			handles[cell] = provider.locate((anchors[cell] as Vector3) + Vector3.UP * PLACE_HEIGHT_M)
		_anchor_handles[island] = handles
	return _anchor_handles[island]


func _reached(bot: BotExplore, position: Vector3) -> bool:
	var flat := Vector2(bot.target_anchor.x - position.x, bot.target_anchor.z - position.z)
	return flat.length() <= ARRIVED_WITHIN_CELLS * graph.cell_size


## No route, given up, or a false arrival.
func _fail_target(bot: BotExplore, now: int) -> void:
	bot.blocked[bot.target_cell] = now + ExplorePlanner.UNREACHABLE_BLOCK_MS
	bot.blocks += 1
	bot.failures_in_a_row += 1
	if bot.failures_in_a_row >= STALL_UNREACHABLE:
		bot.failures_in_a_row = 0
		bot.roam_until_ms = now + STALL_ROAM_MS
		bot.stalls += 1


## A goal that just handed the bot over as a stall starts no streak.
func _count_goal(bot: BotExplore, position: Vector3, now: int) -> void:
	if bot.roam_until_ms > now:
		bot.streak_goals = 0
		return
	var flat := Vector2(position.x - bot.streak_origin.x, position.z - bot.streak_origin.z)
	if bot.streak_goals <= 0 or flat.length() > NO_PROGRESS_CELLS * graph.cell_size:
		bot.streak_origin = position
		bot.streak_goals = 1
		return
	bot.streak_goals += 1
	if bot.streak_goals >= NO_PROGRESS_GOALS:
		bot.streak_goals = 0
		bot.roam_until_ms = now + STALL_ROAM_MS
		bot.no_progress_stalls += 1


func _choose(id: String, bot: BotExplore, brain: BotBrain, observation: RefCounted, team: Dictionary, now: int) -> void:
	bot.island = _source.island_of_position(_navigation(), observation.self_position)
	if bot.island < 0:
		return
	var from_cell: Vector2i = graph.resolve_cell(bot.island, observation.self_position)
	if from_cell == ExploreCellGraph.NO_CELL:
		return
	var tick: int = int(observation.host_tick)
	if tick != _open_gates_tick:
		_open_gates_tick = tick
		_open_gates = _source.open_gates(_navigation())
	for cell: Variant in bot.blocked.keys():
		if int(bot.blocked[cell]) <= now:
			bot.blocked.erase(cell)
	if not team.is_empty():
		# The team's knowledge reaches the choice only, after the report delay.
		var channel: ExploreTeamChannel = team.channel
		channel.deliver(now, team.memory)
		bot.memory.merge(team.memory)
	var actor: CharacterBody3D = host.actor_table()[id]
	var travel := Vector2(actor.velocity.x, actor.velocity.z)
	var memory: RefCounted = brain.memory
	var pick: Dictionary = _pick(bot, from_cell, travel, now)
	if not pick.is_empty() and str(memory.goal_outcome) != "" and str(memory.goal_kind) == GOAL_KIND and memory.goal_point == pick.anchor:
		bot.blocked[pick.cell] = now + REPEAT_BLOCK_MS
		pick = _pick(bot, from_cell, travel, now)
	if pick.is_empty() or not host.offer_goal(id, pick.anchor, GOAL_KIND):
		bot.fallbacks += 1
		return
	bot.choices += 1
	bot.target_cell = pick.cell
	bot.target_anchor = pick.anchor
	bot.targets.append(pick.cell)
	if bot.targets.size() > TARGET_LOG_SIZE:
		bot.targets.pop_front()


func _may_choose(tick: int) -> bool:
	if tick != _choice_tick:
		_choice_tick = tick
		_choices_this_tick = 0
	if _choices_this_tick >= MAX_CHOICES_PER_TICK:
		return false
	_choices_this_tick += 1
	return true


## The focus blocks every cell outside the radius for this call only; the bot's own `blocked` is not touched.
## With no cell in range the choice is made normally.
func _pick(bot: BotExplore, from_cell: Vector2i, travel: Vector2, now: int) -> Dictionary:
	if bot.focus_radius_m >= 0.0:
		var anchors: Dictionary = _anchors_of(bot.island)
		var merged: Dictionary = bot.blocked.duplicate()
		var inside: int = 0
		for cell: Vector2i in anchors:
			var at: Vector3 = anchors[cell]
			if Vector2(at.x - bot.focus_point.x, at.z - bot.focus_point.z).length() <= bot.focus_radius_m:
				inside += 1
			else:
				merged[cell] = maxi(int(merged.get(cell, 0)), now + 1)
		if inside > 0:
			var focused: Dictionary = ExplorePlanner.choose(graph, bot.island, from_cell, travel, bot.memory, now, bot.rng, merged, _open_gates)
			if not focused.is_empty():
				bot.focused_choices += 1
				return focused
		bot.focus_misses += 1
	return ExplorePlanner.choose(graph, bot.island, from_cell, travel, bot.memory, now, bot.rng, bot.blocked, _open_gates)


## The hunt plan's "explore round the noise": only cells whose anchor is within `radius_m` (flat), until
## `clear_focus`.
func set_focus(id: String, point: Vector3, radius_m: float) -> void:
	var bot: BotExplore = _bot(id)
	bot.focus_point = point
	bot.focus_radius_m = radius_m


func clear_focus(id: String) -> void:
	var bot: BotExplore = _bots.get(id) as BotExplore
	if bot != null:
		bot.focus_radius_m = -1.0


## [point, radius], or [].
func focus_of(id: String) -> Array:
	var bot: BotExplore = _bots.get(id) as BotExplore
	if bot == null or bot.focus_radius_m < 0.0:
		return []
	return [bot.focus_point, bot.focus_radius_m]


## For the plan tier when another plan takes over. Another kind of offer is left alone.
func drop_offer(id: String) -> void:
	_drop_target(_bot(id), id)


## The one `_choose` would use, -1 for none.
func island_of_position(position: Vector3) -> int:
	if _source == null:
		return -1
	return _source.island_of_position(_navigation(), position)


## Teammates' positions are team knowledge, and nothing else about them is read.
func _gossip(bot: BotExplore, id: String, position: Vector3, now: int) -> void:
	var teams: Variant = host.team_state()
	if teams == null:
		return
	var side: int = (teams as TeamState).team_of(bot.index)
	if not TeamState.is_side(side):
		return
	# Read now, so a wrapper installed mid-match is asked; here the exact two points are judged, both ways.
	var visibility: VisibilityProvider = host.visibility_provider() as VisibilityProvider
	var answers: bool = visibility != null and visibility.built
	var reach: float = GOSSIP_RANGE_M if answers else GOSSIP_BLIND_RANGE_M
	var lift: Vector3 = Vector3.UP * PLACE_HEIGHT_M
	var alive: Dictionary = host.alive_table()
	var actors: Dictionary = host.actor_table()
	for other_id: String in host.roster_ids():
		if other_id == id or not bool(alive.get(other_id, false)):
			continue
		var other: BotExplore = _bots.get(other_id) as BotExplore
		if other == null or (teams as TeamState).team_of(other.index) != side:
			continue
		var key: int = mini(bot.index, other.index) * 64 + maxi(bot.index, other.index)
		if now - int(_pair_ms.get(key, -GOSSIP_INTERVAL_MS)) < GOSSIP_INTERVAL_MS:
			continue
		var there: Vector3 = (actors[other_id] as CharacterBody3D).global_position
		if Vector2(there.x - position.x, there.z - position.z).length() > reach:
			continue
		if answers and not (visibility.may_see(position + lift, there + lift) and visibility.may_see(there + lift, position + lift)):
			continue
		_pair_ms[key] = now
		bot.memory.merge(other.memory)
		other.memory.merge(bot.memory)


func _team_for(bot: BotExplore) -> Dictionary:
	if effective_sharing != ExploreOptions.SHARING_TEAM:
		return {}
	var teams: Variant = host.team_state()
	if teams == null:
		return {}
	var side: int = (teams as TeamState).team_of(bot.index)
	if not TeamState.is_side(side):
		return {}
	if not _teams.has(side):
		_teams[side] = {"memory": ExploreMemory.new(), "channel": ExploreTeamChannel.new(delay_ms)}
	return _teams[side]


func _bot(id: String) -> BotExplore:
	var bot: BotExplore = _bots.get(id) as BotExplore
	if bot == null:
		bot = BotExplore.new()
		# Its own stream: the same seed and the same map give the same choices.
		bot.rng.seed = hash(id + ":explore") + host.match_seed()
		bot.index = host.roster_ids().find(id)
		_bots[id] = bot
	return bot


func _anchors_of(island: int) -> Dictionary:
	if not _anchors.has(island):
		var anchors: Dictionary = {}
		for cell: Vector2i in graph.cells_on_island(island):
			anchors[cell] = graph.anchor(cell, island)
		_anchors[island] = anchors
	return _anchors[island]


func _navigation() -> RefCounted:
	return host.navigation() as RefCounted


## A new round, or a restarted match (the clock ran backwards), starts the map afresh.
func _sync_clock(now: int) -> void:
	var rewound: bool = now < _clock_ms
	_clock_ms = now
	var rounds: Variant = host.round_rules()
	var round_index: int = int((rounds as RefCounted).call("round_index")) if rounds != null else -1
	if rewound or round_index != _round:
		_round = round_index
		_forget_everything()


func _forget_everything() -> void:
	for id: String in _bots:
		var bot: BotExplore = _bots[id]
		bot.memory.reset()
		bot.blocked.clear()
		bot.failures_in_a_row = 0
		bot.streak_goals = 0
		bot.roam_until_ms = 0
		_drop_target(bot, id)
	for side: Variant in _teams:
		(_teams[side].memory as ExploreMemory).reset()
		(_teams[side].channel as ExploreTeamChannel).clear()
	_pair_ms.clear()


func _drop_target(bot: BotExplore, id: String) -> void:
	bot.target_cell = ExploreCellGraph.NO_CELL
	host.withdraw_goal_of_kind(id, GOAL_KIND)


func _withdraw_all() -> void:
	for id: String in _bots:
		_drop_target(_bots[id], id)
