extends RefCounted
## The host half of Destroy: the policy (`DestroyBehaviour`) decides; this reads the world for the bot, puts the
## dynamite in its hands (which a command cannot do), and fills the observation's `destroy_*` fields.
const DirectorHost = preload("res://scripts/gameplay/contracts/director_host.gd")
const Arena = preload("res://scripts/gameplay/contracts/arena.gd")
const Destroy = preload("res://scripts/domain/ai/behaviours/destroy_behaviour.gd")
const ThrowArc = preload("res://scripts/domain/ai/throw_arc.gd")
const StandSpots = preload("res://scripts/domain/ai/destroy_stand_spots.gd")
const MapEntityBody = preload("res://scripts/adapters/maps/map_entity_body.gd")
const NearbyPoints = preload("res://scripts/adapters/maps/nearby_points.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const ThinkSpace = preload("res://scripts/gameplay/ai/think_space.gd")
const ProjectileWorld = preload("res://scripts/adapters/weapons/projectile_world.gd")
## G_RadiusDamage's falloff, CanDamage and the linked box (g_combat.c:2062-2223), as the port's blast walk uses them.
const RadiusDamage = preload("res://scripts/domain/weapons/radius_damage.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const BotBrain = preload("res://scripts/gameplay/ai/bot_brain.gd")
const NavReach = preload("res://scripts/gameplay/directors/reach/nav_reach.gd")
const CollisionLayers = preload("res://scripts/domain/combat/collision_layers.gd")

## Flat: the blast radius plus the Evade flee margin, so the thrower is out of it before the stick has moved.
const STAND_MIN_M: float = Destroy.BLAST_RADIUS_M + 1.5
const STAND_MAX_M: float = 15.0
const STAND_CELL_M: float = 2.0
const STAND_TESTS: int = 16
const ARC_SEGMENTS: int = 14
const ARC_BOX_SWEEP: bool = true
const NEAR_TARGET_SEARCH: bool = true
const STRICT_ARC: bool = true
## The per-pass budget with `strict_arc` on: its first good spot ranks far down the order.
const STRICT_STAND_TESTS: int = 64
## One source unit: the sweep stops the shrunken box at the face, and the linked box is padded already.
const STRICT_CONTACT_M: float = 1.0 / 32.0
## The stick is a box, not a point, so the ray test also tests its path this far above and below.
const ARC_SKIRT_M: float = 0.2
## The stick's box is swept this much smaller on every side, so a corner graze passes as it does for the real stick.
const ARC_GRAZE_M: float = 1.0 / 32.0
## The splash at its lowest rolls (600 + 0..199 damage, 200 + 0..49 units radius, as the thrown stick sets them), so an
## accepted throw breaks the target whatever the dice say.
const STICK_SPLASH_DAMAGE: float = 600.0
const STICK_SPLASH_RADIUS_UNITS: float = 200.0
## Beyond the target's own half extent: the path is not tested this close, since arriving is the point.
const ARC_EXEMPT_EXTRA_M: float = 0.6
## Only world geometry stops a stick on its way (RangeProjectiles.WORLD_SOLID_MASK).
const WORLD_MASK: int = CollisionLayers.WORLD_MASK
const TEAMMATE_REACH_M: float = 40.0
const RESTORE_ATTEMPTS: int = 60

var enabled: bool = true
var stand_searches: int = 0
var arc_solves: int = 0
var arc_rays: int = 0
var arc_box_sweep: bool = ARC_BOX_SWEEP
var near_target_search: bool = NEAR_TARGET_SEARCH
var strict_arc: bool = STRICT_ARC
var host: DirectorHost = null
## Set while thinks run a tick late: a selection starts a weapon switch and reports a combat event, which a think on a
## worker may not, so it is queued for `apply_deferred_hands` on the main thread.
var defer_hands: bool = false
var _deferred: Array = []
var hands_applied: int = 0
var _records: Dictionary = {}
var _serial: int = 0


class Record:
	extends RefCounted
	var id: String = ""
	var serial: int = 0
	var target_id: String = ""
	var life: int = -1
	var stand: Dictionary = {}
	var stand_searched: bool = false
	var stand_trace: Dictionary = {}
	## `[world] trajectory_gravity`, units per second squared.
	var gravity: float = 0.0
	var previous: Dictionary = {}
	var loadout_was_enabled: bool = false
	var loadout_held: bool = false
	var winding_down: bool = false
	var finished: bool = false
	var restore_attempts: int = 0


func assign(director_host: DirectorHost, id: String, target_id: String) -> bool:
	if director_host == null or not enabled:
		return false
	host = director_host
	var brains: Dictionary = host.brain_table()
	if not brains.has(id) or target_info(target_id).is_empty():
		return false
	var alive: Dictionary = host.alive_table()
	if not bool(alive.get(id, false)):
		return false
	var old: Record = _records.get(id) as Record
	if old != null and not old.finished:
		_release_loadout(old, brains[id] as BotBrain)
	var record := Record.new()
	_serial += 1
	record.id = id
	record.serial = _serial
	record.target_id = target_id
	record.life = _life(id)
	_records[id] = record
	var brain: BotBrain = brains[id]
	var loadout: RefCounted = brain.loadout
	if loadout != null:
		record.loadout_was_enabled = bool(loadout.get("enabled"))
		record.loadout_held = true
		loadout.set("enabled", false)
	return true


func cancel(id: String) -> void:
	var record: Record = _records.get(id) as Record
	if record != null and not record.finished:
		record.winding_down = true


func status(id: String) -> Dictionary:
	var record: Record = _records.get(id) as Record
	if record == null or host == null:
		return {"assigned": false, "serial": 0, "target_id": "", "phase": "", "outcome": "", "tries": 0, "solves": 0, "done": false, "stand_trace": {}}
	var memory: RefCounted = host.brain_table()[id].memory
	var mine: bool = int(memory.get("destroy_serial")) == record.serial
	return {
		"assigned": not record.finished, "serial": record.serial, "target_id": record.target_id,
		"phase": str(memory.get("destroy_phase")) if mine else "", "outcome": str(memory.get("destroy_outcome")) if mine else "",
		"tries": int(memory.get("destroy_tries")) if mine else 0, "solves": int(memory.get("destroy_solves")) if mine else 0,
		"done": mine and not str(memory.get("destroy_outcome")).is_empty(),
		"stand_trace": record.stand_trace,
	}


## The record's own dictionary, not a copy: the caller must not change it.
func stand_trace(id: String) -> Dictionary:
	var record: Record = _records.get(id) as Record
	return record.stand_trace if record != null else {}


func stand_of(id: String) -> Dictionary:
	var record: Record = _records.get(id) as Record
	return record.stand.duplicate() if record != null else {}


## A test seam: an answer without `health` and `box_source` never takes a stopped box for a breaking throw.
func target_info(target_id: String) -> Dictionary:
	var arena: Arena = host.arena_definition() if host != null else null
	if arena == null or not is_instance_valid(arena.interactions):
		return {}
	var interactions: Object = arena.interactions
	var world: Object = interactions.get("world") as Object
	if world == null:
		return {}
	var state: Object = (world.get("states") as Dictionary).get(target_id) as Object
	if state == null or str(state.get("kind")) != "func_breakable":
		return {}
	var bounds: AABB = state.get("bounds_source") as AABB
	var offset: Vector3 = state.get("offset_source") as Vector3
	return {
		"point": MapEntityBody.to_godot(bounds.position + bounds.size * 0.5 + offset),
		"broken": bool(state.get("broken")),
		"radius_m": bounds.size.length() * 0.5 / 32.0,
		"health": int(state.get("health")),
		"box_source": RadiusDamage.absbox(Vector3.ZERO, bounds.position + offset, bounds.position + offset + bounds.size),
	}


## Call it after the reflexes; `route_allowed` false means a reflex wants the route.
func fill(director_host: DirectorHost, id: String, actor: CharacterBody3D, observation: RefCounted, brain: BotBrain, route_allowed: bool = true) -> Dictionary:
	var record: Record = _records.get(id) as Record
	if record == null or record.finished or not enabled:
		return {}
	host = director_host
	if not observation.self_alive or _life(id) != record.life:
		_finish(record, brain)
		return {}
	var memory: RefCounted = brain.memory
	if not record.winding_down and int(memory.destroy_serial) == record.serial and not str(memory.destroy_outcome).is_empty():
		record.winding_down = true
	if record.winding_down:
		if _restore_weapon(id, record):
			_finish(record, brain)
		return {}
	var target: Dictionary = target_info(record.target_id)
	if target.is_empty():
		record.winding_down = true
		return {}
	FrameProfiler.begin(&"bots/destroy")
	var phase: String = str(memory.destroy_phase) if int(memory.destroy_serial) == record.serial else ""
	_hands(id, record, phase)
	if not record.stand_searched:
		record.stand_searched = true
		# Once per assignment: the spot and the arc share one number, and no tick stats the file.
		record.gravity = MovementSettingsLoader.trajectory_gravity()
		record.stand = _find_stand(actor, target, record.gravity, record.stand_trace)
	observation.destroy_serial = record.serial
	observation.destroy_target_id = record.target_id
	observation.destroy_target_point = target.point
	observation.destroy_target_broken = bool(target.broken)
	observation.destroy_eye_height = actor.get_eye_height()
	observation.destroy_gravity = record.gravity
	if bool(record.stand.get("found", false)):
		observation.destroy_stand_available = true
		observation.destroy_stand_point = record.stand.point
		observation.destroy_high_arc = bool(record.stand.high)
	_fill_weapon(id, observation)
	observation.destroy_stick_live = _stick_live(id)
	observation.destroy_teammates = _teammates(id, target.point)
	FrameProfiler.end(&"bots/destroy")
	# The selector refuses a route to any other goal while an enemy is in view.
	if route_allowed and not observation.visible_enemy and observation.destroy_stand_available and phase in ["", Destroy.PHASE_GO, Destroy.PHASE_RETURN]:
		var follower: RefCounted = brain.follower
		if follower.goal != record.stand.point:
			follower.next_query_ms = 0
		return {"goal": record.stand.point}
	return {}


## `trace` is written only here, on the caller's thread, and read by nothing in the search.
func _find_stand(actor: CharacterBody3D, target: Dictionary, gravity: float, trace: Dictionary = {}) -> Dictionary:
	stand_searches += 1
	var here: Vector3 = actor.global_position
	var centre: Vector3 = target.point
	var eye_height: float = actor.get_eye_height()
	var navigation: Object = _navigation()
	var reach: float = STAND_MAX_M
	var candidates: Array[Vector3] = NearbyPoints.around(navigation, centre, STAND_MIN_M, reach, STAND_CELL_M, NearbyPoints.DEFAULT_VISIT_CAP, true)
	var first_empty: bool = candidates.is_empty()
	var fallback: bool = first_empty
	if first_empty:
		var flat: float = Vector2(centre.x - here.x, centre.z - here.z).length()
		candidates = NearbyPoints.around(navigation, here, 0.0, flat + reach, STAND_CELL_M)
	var usable: Array[Vector3] = StandSpots.in_band(candidates, centre, eye_height, gravity, STAND_MIN_M, STAND_MAX_M)
	var failures: Array[Dictionary] = []
	trace["here"] = StandSpots.snap(here)
	trace["here_route_point"] = int(navigation.call(&"nearest_route_point", here)) if navigation != null and navigation.has_method(&"nearest_route_point") else -1
	trace["candidates"] = candidates.size()
	trace["fallback_search"] = fallback
	trace["strict_arc"] = strict_arc
	trace["near_target_start"] = -1
	trace["near_target_used"] = false
	trace["usable"] = usable.size()
	trace["tested"] = 0
	trace["failures"] = failures
	trace["found"] = false
	var tried: Dictionary = {}
	var answer: Dictionary = _test_spots(actor, target, gravity, here, eye_height, usable, tried, trace, failures)
	if not answer.is_empty() or not (first_empty and near_target_search):
		return answer if not answer.is_empty() else {"found": false}
	var near_start: int = _near_target_start(navigation, here, centre)
	trace["near_target_start"] = near_start
	if near_start < 0:
		return {"found": false}
	var near: Array[Vector3] = NearbyPoints.around_from(navigation, near_start, centre, STAND_MIN_M, reach, STAND_CELL_M)
	if near.is_empty():
		return {"found": false}
	trace["near_target_used"] = true
	trace["candidates"] = candidates.size() + StandSpots.count_new(near, candidates)
	var near_usable: Array[Vector3] = StandSpots.in_band(near, centre, eye_height, gravity, STAND_MIN_M, STAND_MAX_M)
	trace["usable"] = usable.size() + StandSpots.count_new(near_usable, usable)
	answer = _test_spots(actor, target, gravity, here, eye_height, near_usable, tried, trace, failures)
	return answer if not answer.is_empty() else {"found": false}


func _test_spots(actor: CharacterBody3D, target: Dictionary, gravity: float, here: Vector3, eye_height: float, usable: Array[Vector3], tried: Dictionary, trace: Dictionary, failures: Array[Dictionary]) -> Dictionary:
	var centre: Vector3 = target.point
	var order: Array[int] = StandSpots.nearest_order(here, usable)
	var exempt: float = float(target.radius_m) + ARC_EXEMPT_EXTRA_M
	var tested: int = 0
	var budget: int = STRICT_STAND_TESTS if strict_arc else STAND_TESTS
	for index: int in order:
		if tested >= budget:
			break
		var point: Vector3 = usable[index]
		if tried.has(point):
			continue
		tried[point] = true
		tested += 1
		trace["tested"] = int(trace["tested"]) + 1
		var eye: Vector3 = point + Vector3.UP * eye_height
		for high: bool in [false, true]:
			var answer: Dictionary = ThrowArc.solve(eye, centre, high, gravity)
			arc_solves += 1
			var why: Dictionary = {}
			if bool(answer.ok) and _arc_clear(actor, eye, centre, answer, exempt, gravity, target, why):
				trace["found"] = true
				trace["stand"] = {"point": StandSpots.snap(point), "high": high}
				return {"found": true, "point": point, "high": high}
			failures.append(StandSpots.failure(point, high, bool(answer.ok), why))
	return {}


## Reads the navgraph's columns in rings, stopping once no unread column can hold a nearer point.
func _near_target_start(navigation: Object, here: Vector3, centre: Vector3) -> int:
	if navigation == null:
		return -1
	var graph: Variant = navigation.get("_graph")
	if not graph is AStar3D or (graph as AStar3D).get_point_count() == 0:
		return -1
	var astar: AStar3D = graph as AStar3D
	var parts: NavReach.IslandParts = NavReach.island_parts(navigation)
	var want: int = -1
	if parts != null:
		if navigation.has_method(&"sync_conditional"):
			navigation.call(&"sync_conditional")
		want = parts.of_point(int(navigation.call(&"nearest_route_point", here)))
	var best: Array = [-1, INF]
	var columns: Variant = navigation.get("_columns")
	var spacing: float = float(navigation.get("spacing")) if columns is Dictionary else 0.0
	if columns is Dictionary and spacing > 0.0 and navigation.has_method(&"_cell_index"):
		var grid: Vector2 = navigation.get("_grid_origin") as Vector2
		var column: int = roundi((centre.x - grid.x) / spacing)
		var row: int = roundi((centre.z - grid.y) / spacing)
		var reach: int = ceili(STAND_MAX_M / spacing) + 1
		for ring: int in range(reach + 1):
			for x_index: int in range(column - ring, column + ring + 1):
				# The block's edge only: its interior was read for a smaller ring.
				var step: int = 1 if absi(x_index - column) == ring else maxi(1, 2 * ring)
				for z_index: int in range(row - ring, row + ring + 1, step):
					var ids: Variant = (columns as Dictionary).get(int(navigation.call(&"_cell_index", x_index, z_index)))
					if ids != null:
						_nearer_start(astar, ids, centre, parts, want, best)
			# Any point in an unread column is farther than this.
			if int(best[0]) >= 0 and sqrt(float(best[1])) <= float(ring) * spacing:
				break
	else:
		_nearer_start(astar, astar.get_point_ids(), centre, parts, want, best)
	return int(best[0])


func _nearer_start(astar: AStar3D, ids: Variant, centre: Vector3, parts: NavReach.IslandParts, want: int, best: Array) -> void:
	var limit: float = STAND_MAX_M * STAND_MAX_M
	for raw: Variant in ids:
		var point_id: int = int(raw)
		var position: Vector3 = astar.get_point_position(point_id)
		var squared: float = Vector2(position.x - centre.x, position.z - centre.z).length_squared()
		if squared > limit or absf(position.y - centre.y) > NearbyPoints.MAX_HEIGHT_M:
			continue
		var best_squared: float = float(best[1])
		if squared > best_squared or (squared == best_squared and point_id > int(best[0])):
			continue
		if want >= 0 and parts.of_point(point_id) != want:
			continue
		best[0] = point_id
		best[1] = squared


static func _failure(point: Vector3, high: bool, solved: bool, why: Dictionary) -> Dictionary:
	return StandSpots.failure(point, high, solved, why)


## The stick's box (16 x 9 x 16 units, g_missile.c:1401-1404, less `ARC_GRAZE_M` a side), made at load: `_arc_clear`
## may run on a worker thread, where making a shape races the physics server.
static var _stick_box: BoxShape3D = _make_stick_box()


static func _make_stick_box() -> BoxShape3D:
	var box := BoxShape3D.new()
	box.size = ProjectileWorld.DYNAMITE_BOX_SIZE - Vector3.ONE * (2.0 * ARC_GRAZE_M)
	return box


## As the real throw sweeps it (`ProjectileWorld._box_sweep`); the blast is wide, so a stopped box may still be clear.
func _arc_clear(actor: CharacterBody3D, eye: Vector3, target: Vector3, answer: Dictionary, exempt_m: float, gravity: float, blast: Dictionary = {}, why: Dictionary = {}) -> bool:
	if not arc_box_sweep:
		return _arc_clear_rays(actor, eye, target, answer, exempt_m, gravity, why)
	var launch: Dictionary = ThrowArc.launch_for(eye, float(answer.pitch), float(answer.yaw))
	var points: PackedVector3Array = ThrowArc.path(launch, float(answer.flight_s), ARC_SEGMENTS, gravity)
	var space: PhysicsDirectSpaceState3D = ThinkSpace.of(actor, &"destroy/arc")
	var exclude: Array[RID] = ThinkSpace.excluded([actor.get_rid()])
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = _stick_box
	query.collision_mask = WORLD_MASK
	query.exclude = exclude
	query.margin = 0.0
	var previous: Vector3 = eye
	var segment: int = -1
	for point: Vector3 in points:
		segment += 1
		if not strict_arc and point.distance_to(target) <= exempt_m:
			return true
		arc_rays += 1
		query.transform = Transform3D(Basis.IDENTITY, previous + ProjectileWorld.DYNAMITE_BOX_CENTER)
		query.motion = point - previous
		var travel: PackedFloat32Array = space.cast_motion(query)
		if travel.size() >= 2 and travel[1] < 1.0:
			var stop: Vector3 = previous + (point - previous) * travel[1]
			if strict_arc:
				if _strict_stop_clear(space, exclude, stop, blast, why):
					return true
			elif _stop_breaks_target(space, exclude, stop, blast):
				return true
			why["hit"] = stop
			why["segment"] = segment
			return false
		previous = point
	return true


## The linked box, not a collider: a worker's mirrored space has no colliders to ask.
func _strict_stop_clear(space: PhysicsDirectSpaceState3D, exclude: Array[RID], stop: Vector3, blast: Dictionary, why: Dictionary) -> bool:
	if not blast.has("box_source"):
		return false
	var source_box: AABB = blast.box_source
	var target_box: AABB = AABB(SourceSpace.godot_point(source_box.position), Vector3.ZERO).expand(SourceSpace.godot_point(source_box.end))
	var stopped := AABB(stop + ProjectileWorld.DYNAMITE_BOX_CENTER - ProjectileWorld.DYNAMITE_BOX_SIZE * 0.5, ProjectileWorld.DYNAMITE_BOX_SIZE)
	var breaks: bool = _stop_breaks_target(space, exclude, stop, blast)
	if not stopped.grow(STRICT_CONTACT_M).intersects(target_box):
		if breaks:
			why["strict"] = "off_target"
		return false
	return breaks


## The port's blast walk for a map entity, asked of a stick resting at `stop`: G_RadiusDamage's share
## (g_combat.c:2161-2223) with CanDamage's line (g_combat.c:2062-2154), and at least 1 damage as G_Damage takes it
## (g_combat.c:1756).
func _stop_breaks_target(space: PhysicsDirectSpaceState3D, exclude: Array[RID], stop: Vector3, blast: Dictionary) -> bool:
	if not blast.has("box_source") or not blast.has("health"):
		return false
	var box: AABB = blast.box_source
	var origin: Vector3 = RadiusDamage.snap(SourceSpace.point(stop))
	var trace := Callable(self, "_blast_clear").bind(space, exclude, box)
	var share: Dictionary = RadiusDamage.resolve(origin, box, STICK_SPLASH_DAMAGE, STICK_SPLASH_RADIUS_UNITS, trace)
	return not share.is_empty() and maxf(1.0, float(share.damage)) >= float(blast.health)


## CanDamage's line for a map entity, as `ProjectileWorld._solid_clear_entity`. A worker's mirrored space has no
## colliders, so a midpoint line that meets the world inside the target's linked box met the target.
func _blast_clear(from_source: Vector3, to_source: Vector3, midpoint: bool, space: PhysicsDirectSpaceState3D, exclude: Array[RID], box: AABB) -> bool:
	var from: Vector3 = SourceSpace.godot_point(from_source)
	var to: Vector3 = SourceSpace.godot_point(to_source)
	if from.is_equal_approx(to):
		return true
	var hit: Dictionary = space.intersect_ray(PhysicsRayQueryParameters3D.create(from, to, WORLD_MASK, exclude))
	if hit.is_empty():
		return true
	return midpoint and box.grow(1.0).has_point(SourceSpace.point(hit.position as Vector3))


func _arc_clear_rays(actor: CharacterBody3D, eye: Vector3, target: Vector3, answer: Dictionary, exempt_m: float, gravity: float, why: Dictionary = {}) -> bool:
	var launch: Dictionary = ThrowArc.launch_for(eye, float(answer.pitch), float(answer.yaw))
	var points: PackedVector3Array = ThrowArc.path(launch, float(answer.flight_s), ARC_SEGMENTS, gravity)
	var space: PhysicsDirectSpaceState3D = ThinkSpace.of(actor, &"destroy/arc")
	var exclude: Array[RID] = ThinkSpace.excluded([actor.get_rid()])
	var previous: Vector3 = eye
	var segment: int = -1
	for point: Vector3 in points:
		segment += 1
		if point.distance_to(target) <= exempt_m:
			return true
		for skirt: float in [0.0, ARC_SKIRT_M, -ARC_SKIRT_M]:
			arc_rays += 1
			var query := PhysicsRayQueryParameters3D.create(previous + Vector3.UP * skirt, point + Vector3.UP * skirt, WORLD_MASK, exclude)
			var met: Dictionary = space.intersect_ray(query)
			if not met.is_empty():
				why["hit"] = met.position as Vector3
				why["segment"] = segment
				return false
		previous = point
	return true


func _hands(id: String, record: Record, phase: String) -> void:
	var loadout: RefCounted = _loadout(id)
	if loadout == null:
		return
	var holding: bool = str(loadout.selected_weapon) == "dynamite"
	if phase == Destroy.PHASE_SELECT and not holding:
		var instances: Array[String] = loadout.instance_ids("dynamite")
		if instances.is_empty():
			return
		record.previous = _previous_selection(loadout)
		_change(&"bot_select_instance", [id, instances[0]])
	elif holding and phase in [Destroy.PHASE_WAIT, Destroy.PHASE_RETURN, Destroy.PHASE_CHECK]:
		_restore_weapon(id, record)


func _change(method: StringName, args: Array) -> bool:
	if defer_hands:
		_deferred.append([method, args])
		return false
	return _make_change(method, args)


func _make_change(method: StringName, args: Array) -> bool:
	match method:
		&"bot_select_instance":
			return host.select_instance(str(args[0]), str(args[1]))
		&"bot_equip_pistols":
			return host.equip_pistols(str(args[0]), str(args[1]), str(args[2]))
	push_error("DestroyDirector: no weapon change named %s" % method)
	return false


## Main thread only, at the top of a tick after the owed thinks and before the clock moves.
func apply_deferred_hands() -> int:
	var queued: Array = _deferred
	_deferred = []
	for entry: Array in queued:
		if host != null:
			_make_change(entry[0], entry[1])
	hands_applied += queued.size()
	return queued.size()


func drop_deferred_hands() -> void:
	_deferred = []


func _previous_selection(loadout: RefCounted) -> Dictionary:
	if bool(loadout.snapshot().get("dual_wield", false)):
		var pair: RefCounted = loadout.selected_state()
		return {"pair": [str(pair.get("left_instance_id")), str(pair.get("right_instance_id"))]}
	var instance: String = str(loadout.selected_instance_id)
	return {"instance": instance} if not instance.is_empty() else {}


## False while a lit or throwing stick, or a refusal, keeps the dynamite in hand.
func _restore_weapon(id: String, record: Record) -> bool:
	var loadout: RefCounted = _loadout(id)
	if loadout == null or str(loadout.selected_weapon) != "dynamite":
		return true
	var state: RefCounted = loadout.selected_state()
	if state != null and (str(state.get("mode")) == "burning" or int(state.call("get_release_remaining_ms")) > 0):
		return false
	if record.previous.is_empty() or record.restore_attempts >= RESTORE_ATTEMPTS:
		return true
	record.restore_attempts += 1
	var ok: bool
	if record.previous.has("pair"):
		var pair: Array = record.previous.pair
		ok = _change(&"bot_equip_pistols", [id, str(pair[0]), str(pair[1])])
	else:
		ok = _change(&"bot_select_instance", [id, str(record.previous.instance)])
	return ok and str(loadout.selected_weapon) != "dynamite"


func _finish(record: Record, brain: BotBrain) -> void:
	_release_loadout(record, brain)
	record.finished = true


func _release_loadout(record: Record, brain: BotBrain) -> void:
	if not record.loadout_held:
		return
	record.loadout_held = false
	var loadout: RefCounted = brain.loadout
	if loadout != null:
		loadout.set("enabled", record.loadout_was_enabled)


func _fill_weapon(id: String, observation: RefCounted) -> void:
	var loadout: RefCounted = _loadout(id)
	if loadout == null:
		return
	var stock: RefCounted = loadout.weapon_state("dynamite") if loadout.owns("dynamite") else null
	observation.destroy_has_dynamite = stock != null and int(stock.get("loaded")) > 0
	if str(loadout.selected_weapon) != "dynamite" or host.weapon_switching(id):
		return
	var state: RefCounted = loadout.selected_state()
	if state == null:
		return
	observation.destroy_cooldown_ms = maxi(0, int(state.get("cooldown_ms")))
	if int(state.call("get_release_remaining_ms")) > 0:
		observation.destroy_weapon = "throwing"
	elif str(state.get("mode")) == "burning":
		observation.destroy_weapon = "burning"
	elif int(state.get("loaded")) > 0:
		observation.destroy_weapon = "unlit"


func _stick_live(id: String) -> bool:
	var projectiles: Node3D = host.projectile_world()
	if projectiles == null or not is_instance_valid(projectiles):
		return false
	for item: Dictionary in projectiles.active:
		var data: Dictionary = item.data
		if str(data.get("weapon_id", "")) == "wp_dynamite" and str(item.get("actor_id", "")) == id and int(data.get("fuseTimeMs", -1)) >= 0 and not bool(item.get("dying", false)):
			return true
	return false


func _teammates(id: String, target: Vector3) -> PackedVector3Array:
	var result := PackedVector3Array()
	var teams: Object = host.team_state()
	if teams == null:
		return result
	var ids: Array = host.roster_ids()
	var own: int = ids.find(id)
	var alive: Dictionary = host.alive_table()
	for index: int in ids.size():
		var other: String = str(ids[index])
		if other == id or not bool(alive.get(other, false)) or not bool(teams.call("same_session_team", own, index)):
			continue
		# The mirror's snapshot: a human's body, turned by the mouse between ticks, is never read live from a worker.
		var position: Vector3 = host.think_position(other)
		if position.distance_to(target) <= Destroy.BLAST_RADIUS_M + Destroy.TEAMMATE_MARGIN_M + TEAMMATE_REACH_M:
			result.append(position)
	return result


func _loadout(id: String) -> RefCounted:
	var participants: Dictionary = host.participant_table()
	return (participants[id] as Object).get("loadout") as RefCounted


func _navigation() -> Object:
	var arena: Arena = host.arena_definition()
	return arena.navigation if arena != null else null


func _life(id: String) -> int:
	return host.life_generation(id)
