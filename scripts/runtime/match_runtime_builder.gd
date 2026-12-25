# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Hosts inject views through Hooks. Refusal starts no clock and leaves cleanup to the
## caller. On abandonment, clean up unless the parent is already queued for deletion.

const MatchRuntime = preload("res://scripts/runtime/match_runtime.gd")
const MatchWorld = preload("res://scripts/gameplay/match/match_world.gd")
const Session = preload("res://scripts/gameplay/match/match_session.gd")
const MatchConfig = preload("res://scripts/domain/match/match_config.gd")
const ArenaDefinition = preload("res://scripts/adapters/arenas/arena_definition.gd")
const Fixtures = preload("res://scripts/adapters/arenas/diagnostic_fixtures.gd")
const MapInteractions = preload("res://scripts/adapters/maps/canyon_match_interactions.gd")
const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const MapCatalogueSource = preload("res://scripts/adapters/maps/map_catalogue_source.gd")
const MapLoadExtension = preload("res://scripts/adapters/maps/map_load_extension.gd")

## The parent was freed, left the tree or stopped wanting the match while the build yielded.
const ERROR_ABANDONED: String = "match_build_abandoned"
## A request the builder cannot start from; the field is named after the colon.
const ERROR_REQUEST: String = "invalid_runtime_request"

const STEP_REQUEST: StringName = &"request"
const STEP_WORLD: StringName = &"world"
const STEP_SETTLE: StringName = &"settle"
const STEP_SPAWNS: StringName = &"spawns"
const STEP_NAVIGATION: StringName = &"navigation"
const STEP_SESSION: StringName = &"session"
const STEP_CONFIG: StringName = &"config"
const STEP_CONFIGURE: StringName = &"configure_match"
const STEP_ARENA: StringName = &"supply_arena"
const STEP_SEAT_PLAN: StringName = &"seat_plan"
const STEP_INITIALIZE: StringName = &"initialize_match"
const STEP_VISIBILITY: StringName = &"visibility"
const STEP_INTERACTIONS: StringName = &"interactions"
const STEP_SERVICES: StringName = &"services"
const STEP_VIEWS: StringName = &"views"
const STEP_TICK: StringName = &"tick_owner"
const STEP_READY: StringName = &"ready"


class Request extends RefCounted:
	## `MatchRuntime.PROFILE_LOCAL` or `MatchRuntime.PROFILE_SERVER`.
	var profile: StringName = &""
	## Receives the session, the map interactions and, unless `world_parent_name` names a
	## child, the world. It must be in the tree.
	var parent: Node3D = null
	var world_id: String = ""
	## Local profile only.
	var world_stage: String = ""
	## "" builds the world straight under `parent`; a name builds it under a new child.
	var world_parent_name: String = ""
	## How many bodies a box fixture is sized for; each host counts it its own way.
	var roster_size: int = 0
	## The sky, light grid and speakers a drawn map adds. Null builds no view.
	var map_load_extension: MapLoadExtension = null
	## Refuse a map the catalogue lists but nothing can build, by the catalogue's reason.
	var require_playable: bool = false
	## Refuse a real map with nobody at the keyboard (`canyon_requires_human`).
	var map_needs_local_human: bool = false
	var has_local_human: bool = false
	## Replaces `standard_world`: `() -> Dictionary` with `error`, `world_root` and
	## `arena`, for a world the catalogue does not hold.
	var world_step: Callable = Callable()
	## `(arena: RefCounted) -> Dictionary` with `error` and `config` (MatchConfig).
	## Called once the session node exists, which keeps each surface's refusal order.
	var config_source: Callable = Callable()
	var seat_plan: Dictionary = {}
	## Local profile only; null binds nothing.
	var local_input: RefCounted = null
	## `(stage: String, fraction: float)`, awaited. Local profile only. While it is unset
	## there is no stage and no yield.
	var stage_relay: Callable = Callable()
	## `() -> bool`, a host's own reason to stop a build it started. While unset, the build is always wanted.
	var still_wanted: Callable = Callable()
	## `%s` takes the reason. "" reports nothing.
	var visibility_warning: String = ""
	var hooks: Hooks = null


## Where a host does its own work inside the sequence, in calling order.
class Hooks extends RefCounted:
	## A map's arena exists (its load may still have failed), or a box built without error.
	func world_built(_runtime: MatchRuntime) -> void:
		pass

	## The session node is named and not in the tree yet.
	func session_created(_runtime: MatchRuntime) -> void:
		pass

	## `initialize_match` succeeded; nothing has ticked.
	func session_initialized(_runtime: MatchRuntime) -> void:
		pass

	## Visibility and map interactions are done. A non-empty answer fails the start.
	func services_ready(_runtime: MatchRuntime) -> String:
		return ""

	## Local profile only, and awaited. A non-empty answer fails the start.
	func attach_views(_runtime: MatchRuntime) -> String:
		return ""

	## `MatchRuntime.dispose` is about to free the session.
	func disposing(_runtime: MatchRuntime) -> void:
		pass


## Returns the runtime, started or refused.
static func build(request: Request) -> MatchRuntime:
	var runtime: MatchRuntime = MatchRuntime.new()
	_enter(runtime, STEP_REQUEST)
	var refusal: String = _request_error(request)
	if not refusal.is_empty():
		return _fail(runtime, refusal)
	runtime.profile = request.profile
	runtime.parent = request.parent
	var hooks: Hooks = request.hooks if request.hooks != null else Hooks.new()
	runtime.hooks = hooks
	var local: bool = request.profile == MatchRuntime.PROFILE_LOCAL
	var tree: SceneTree = request.parent.get_tree()
	# A stage before the map read, so the loading screen is up first.
	if local and not await _stage(runtime, request, request.world_stage, 0.0):
		return _abandon(runtime)

	_enter(runtime, STEP_WORLD)
	var before: Array[Node] = request.parent.get_children()
	var step_usec: int = Time.get_ticks_usec()
	var world: Dictionary = request.world_step.call() as Dictionary if request.world_step.is_valid() else standard_world(request)
	runtime.timing["world_us"] = Time.get_ticks_usec() - step_usec
	runtime.world_root = world.get("world_root") as Node3D
	runtime.arena = world.get("arena") as RefCounted
	for child: Node in request.parent.get_children():
		if not before.has(child):
			runtime.world_nodes.append(child)
	var entry: MapCatalogue.Entry = MapCatalogueSource.shared().entry(request.world_id)
	runtime.is_map = entry != null and entry.is_map()
	var world_error: String = str(world.get("error", ""))
	# Call it after a map's load whether or not the load failed, and after a box only when it built.
	if (runtime.is_map and runtime.arena != null) or (entry != null and not runtime.is_map and world_error.is_empty()):
		_enter(runtime, &"hook world_built")
		hooks.world_built(runtime)
	# Kept difference: the server refuses a failed world at once, and the local host only
	# after the two physics frames.
	if not local and not world_error.is_empty():
		return _fail(runtime, world_error, STEP_WORLD)

	# Static bodies register with the physics space on a physics tick, and the spawn probe's body
	# moves by the delta of the frame it runs in, so the probe runs in the frame this settle ends in.
	_enter(runtime, STEP_SETTLE)
	step_usec = Time.get_ticks_usec()
	for _frame: int in 2:
		if not _alive(request):
			return _abandon(runtime)
		await tree.physics_frame
	if not _alive(request):
		return _abandon(runtime)
	runtime.timing["settle_us"] = Time.get_ticks_usec() - step_usec
	if not world_error.is_empty():
		return _fail(runtime, world_error, STEP_WORLD)
	var arena: RefCounted = runtime.arena
	if runtime.is_map and arena != null and arena.has_method(&"prove_spawns") and not bool(arena.get(&"spawns_prepared")):
		_enter(runtime, STEP_SPAWNS)
		var starved: String = str(arena.call(&"prove_spawns", runtime.world_root))
		if not starved.is_empty():
			return _fail(runtime, starved)

	if local and not await _stage(runtime, request, "collision map", 0.3):
		return _abandon(runtime)
	_enter(runtime, STEP_NAVIGATION)
	var world_3d: World3D = request.parent.get_world_3d()
	if runtime.is_map:
		# Only a host's own world step can answer a map with no arena; the catalogue's cannot.
		if runtime.arena == null:
			return _fail(runtime, "%s: world_step" % ERROR_REQUEST)
		var navigation_error: String = str(runtime.arena.call(&"configure_navigation", world_3d))
		if not navigation_error.is_empty():
			return _fail(runtime, navigation_error)
	else:
		var box: ArenaDefinition = ArenaDefinition.new()
		box.geometry = runtime.world_root
		box.spawn_points = Fixtures.spawn_points(request.world_id, request.roster_size)
		box.configure_western_greybox_navigation(world_3d)
		runtime.arena = box
	runtime.timing["navigation_us"] = int(runtime.arena.get("navigation_startup_us"))

	if local and not await _stage(runtime, request, "clients", 0.45):
		return _abandon(runtime)
	_enter(runtime, STEP_SESSION)
	var session: Node3D = Session.new()
	if not is_instance_valid(session):
		return _fail(runtime, "multi_match_session_unavailable")
	session.name = "MatchSession"
	runtime.session = session
	_enter(runtime, &"hook session_created")
	hooks.session_created(runtime)
	# Before the session enters the tree. A server binds a remote seat's source when
	# somebody takes the seat.
	if local and request.local_input != null:
		session.bind_local_input(request.local_input)
	request.parent.add_child(session)
	# Kept difference: the local host stops the session's own step here, because its load
	# yields frames. The server stops it after `initialize_match`, so a server start refused
	# in between leaves the session's physics processing on.
	if local:
		session.set_physics_process(false)

	_enter(runtime, STEP_CONFIG)
	var built: Dictionary = request.config_source.call(runtime.arena) as Dictionary
	if not str(built.get("error", "")).is_empty():
		return _fail(runtime, str(built["error"]))
	var launch: MatchConfig = built.get("config") as MatchConfig
	runtime.config = launch
	_enter(runtime, STEP_CONFIGURE)
	var error: String = session.configure_match(launch)
	if not error.is_empty():
		return _fail(runtime, error)
	_enter(runtime, STEP_ARENA)
	error = session.supply_arena(runtime.arena)
	if not error.is_empty():
		return _fail(runtime, error)
	if not request.seat_plan.is_empty():
		# Before `initialize_match`, which applies it.
		_enter(runtime, STEP_SEAT_PLAN)
		error = session.import_seat_plan(request.seat_plan)
		if not error.is_empty():
			return _fail(runtime, error)
	_enter(runtime, STEP_INITIALIZE)
	step_usec = Time.get_ticks_usec()
	error = session.initialize_match()
	runtime.timing["participants_us"] = Time.get_ticks_usec() - step_usec
	if not error.is_empty():
		return _fail(runtime, error)
	# The server's host is the clock.
	if not local:
		session.set_physics_process(false)
	_enter(runtime, &"hook session_initialized")
	hooks.session_initialized(runtime)

	if local and not await _stage(runtime, request, "game media", 0.55):
		return _abandon(runtime)
	# A map without visibility data rules nothing out, so its absence is a warning, never a refusal.
	_enter(runtime, STEP_VISIBILITY)
	step_usec = Time.get_ticks_usec()
	runtime.visibility_error = session.install_visibility()
	runtime.timing["visibility_us"] = Time.get_ticks_usec() - step_usec
	if not runtime.visibility_error.is_empty() and not request.visibility_warning.is_empty():
		push_warning(request.visibility_warning % runtime.visibility_error)
	_enter(runtime, STEP_INTERACTIONS)
	attach_interactions(runtime)
	_enter(runtime, &"hook services_ready")
	error = hooks.services_ready(runtime)
	if not error.is_empty():
		return _fail(runtime, error, STEP_SERVICES)

	if local:
		_enter(runtime, &"hook attach_views")
		# Called through `call` because a host's override yields between views and the empty body does not.
		error = str(await hooks.call(&"attach_views", runtime))
		if not _alive(request):
			return _abandon(runtime)
		if not error.is_empty():
			return _fail(runtime, error, STEP_VIEWS)
		# The ticks owed for the last long stage run at the start of the next frame; let
		# that pass so the match's first frame does not catch up the load.
		_enter(runtime, STEP_TICK)
		await tree.process_frame
		if not _alive(request):
			return _abandon(runtime)
		runtime.set_ticking(true)
	_enter(runtime, STEP_READY)
	return runtime


## Answers `error`, `world_root` and `arena` (null for a box, whose arena is made with
## its navigation).
static func standard_world(request: Request) -> Dictionary:
	var local: bool = request.profile == MatchRuntime.PROFILE_LOCAL
	var asked: MatchWorld.Request = MatchWorld.Request.new()
	asked.parent = request.parent
	asked.world_id = request.world_id
	# Kept difference: the server makes its world child before checking the map, so a
	# refused start leaves the empty child.
	asked.world_parent_name = request.world_parent_name
	asked.roster_size = request.roster_size
	asked.drawn = local
	asked.collisions_only = not local
	asked.map_load_extension = request.map_load_extension
	asked.require_playable = request.require_playable
	asked.map_needs_local_human = request.map_needs_local_human
	asked.has_local_human = request.has_local_human
	asked.defer_spawn_proof = true
	var world: MatchWorld = MatchWorld.build(asked) as MatchWorld
	return {"error": world.error, "world_root": world.world_root, "arena": world.arena}


## A map's doors, breakables and triggers. Kept difference: the local one is wired to
## the keyboard's body and draws movers between ticks. The server's treats every seat
## alike and keeps movers on their ticks.
static func attach_interactions(runtime: MatchRuntime) -> void:
	if not runtime.is_map or runtime.arena == null or not is_instance_valid(runtime.session):
		return
	var reader: Variant = runtime.arena.get("reader")
	if not is_instance_valid(reader):
		return
	var session: Node3D = runtime.session
	var interactions: Node
	if runtime.profile == MatchRuntime.PROFILE_LOCAL:
		interactions = MapInteractions.new()
		runtime.parent.add_child(interactions)
		interactions.configure(reader as Node, session.actors[session.human_id] as CharacterBody3D)
	else:
		if session.actors.is_empty():
			return
		interactions = MapInteractions.new()
		interactions.name = "CanyonInteractions"
		runtime.parent.add_child(interactions)
		interactions.every_player_equal = true
		interactions.configure_world(reader as Node, session.actors.values()[0] as CharacterBody3D)
		interactions.draw_movers_between_ticks(false)
	runtime.interactions = interactions
	runtime.arena.set("interactions", interactions)
	# A graph with conditional links reads each breakable's `broken` flag from here.
	var navigation: Variant = runtime.arena.get("navigation")
	if navigation != null and (navigation as Object).has_method(&"bind_entity_states"):
		(navigation as Object).call(&"bind_entity_states", interactions.world.states)
	interactions.entity_changed.connect(session.publish_map_entity)


static func _request_error(request: Request) -> String:
	if request == null:
		return "%s: request" % ERROR_REQUEST
	if request.profile != MatchRuntime.PROFILE_LOCAL and request.profile != MatchRuntime.PROFILE_SERVER:
		return "%s: profile" % ERROR_REQUEST
	if not is_instance_valid(request.parent) or not request.parent.is_inside_tree():
		return "%s: parent" % ERROR_REQUEST
	if not request.config_source.is_valid():
		return "%s: config_source" % ERROR_REQUEST
	return ""


static func _alive(request: Request) -> bool:
	if not is_instance_valid(request.parent) or not request.parent.is_inside_tree():
		return false
	# A host that was `queue_free`d is still a valid object until the frame ends.
	if request.parent.is_queued_for_deletion():
		return false
	if request.still_wanted.is_valid():
		return bool(request.still_wanted.call())
	return true


## False when the parent went away meanwhile. Without a relay there is no stage and no yield.
static func _stage(runtime: MatchRuntime, request: Request, stage: String, fraction: float) -> bool:
	if not request.stage_relay.is_valid():
		return true
	_enter(runtime, StringName("stage %s %.2f" % [stage, fraction]))
	await request.stage_relay.call(stage, fraction)
	return _alive(request)


static func _enter(runtime: MatchRuntime, step: StringName) -> void:
	runtime.steps.append(String(step))


static func _fail(runtime: MatchRuntime, error: String, step: StringName = &"") -> MatchRuntime:
	runtime.error = error
	runtime.failed_step = step if not step.is_empty() else StringName(runtime.steps[runtime.steps.size() - 1])
	return runtime


## Nobody is waiting, so the pieces are freed here. A parent queued for deletion and
## still in the tree is spared, because it takes every node along at the frame's end and
## its presenter would otherwise draw a session that had just left the tree.
static func _abandon(runtime: MatchRuntime) -> MatchRuntime:
	runtime.error = ERROR_ABANDONED
	runtime.failed_step = StringName(runtime.steps[runtime.steps.size() - 1])
	var leaving_with_it_all: bool = is_instance_valid(runtime.parent) and runtime.parent.is_inside_tree() and runtime.parent.is_queued_for_deletion()
	if not leaving_with_it_all:
		runtime.dispose()
	return runtime
