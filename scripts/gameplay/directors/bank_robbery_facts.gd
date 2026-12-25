extends RefCounted
## Port-specific robbery map facts. Warm the graph once during freeze and refresh facts
## each round. Report only bags the bot sees and never expose other actors' state.

const DirectorHost = preload("res://scripts/gameplay/contracts/director_host.gd")
const Arena = preload("res://scripts/gameplay/contracts/arena.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const Rules = preload("res://scripts/domain/items/inventory_item_rules.gd")
const CollisionLayers = preload("res://scripts/domain/combat/collision_layers.gd")
const WorldItemRegistry = preload("res://scripts/domain/items/world_item_registry.gd")
const EscapeZones = preload("res://scripts/domain/maps/escape_zones.gd")
const NavReach = preload("res://scripts/gameplay/directors/reach/nav_reach.gd")
const ThinkSpace = preload("res://scripts/gameplay/ai/think_space.gd")
const PointIndex = preload("res://scripts/domain/ai/bank_point_index.gd")

const ITEM_CLASS: String = "item_money"
const SIGHT_MASK: int = CollisionLayers.SIGHT_MASK
const SIGHT_RANGE_M: float = 20.0
## Flat metres within which graph points are tested for the touch box, which reaches 1.56 m.
const STAND_PREFILTER_M: float = 1.7
## Failing stand points traced for what blocks them.
const BLOCKER_SAMPLES: int = 12
const INDEX_CELL_M: float = PointIndex.INDEX_CELL_M
## Once for all bots.
const LOOSE_REFRESH_MS: int = 250
## Above the item's origin, so a bag on the floor is not hidden by the floor.
const LOOK_LIFT_M: float = 0.3
## A post's standing eye; its ray meets only layer 1, the map's brushes and intact breakables, no actor.
const POST_EYE_LIFT_M: float = 1.6
const WORLD_MASK: int = CollisionLayers.WORLD_MASK

var host: DirectorHost = null
## Handed over by the bank director (a test hands a stand-in, or null for none).
var destroy_director: Object = null
## [{item_id, point (Godot), source (source units)}], by item id.
var pedestals: Array[Dictionary] = []
## Moves whenever a watched breakable changes state, so the enclosure answers are read again.
var epoch: int = 0
var round_index: int = -2
## Counted, for the cost report and the tests.
var scans: int = 0
var rays: int = 0
var link_reads: int = 0
var warm_us: int = 0

## entity id -> broken, as last seen.
var _watch: Dictionary = {}
## pedestal index -> {epoch, blockers: Array[String], stands: Array[Vector3]}.
var _enclosure: Dictionary = {}
## zone index -> graph points that touch it; this and the two below are computed once per match.
var _zone_nodes: Dictionary = {}
var _zone_node_ids: Dictionary = {}
var _zone_node_main: Dictionary = {}
## Vector2i cell -> graph points in it, for the navigation `_cells_nav`; `_cell_ids` holds their ids in order.
var _cells: Dictionary = {}
var _cell_ids: Dictionary = {}
var _cells_nav: Object = null
## bag position (source units, rounded to 4) -> {epoch, answer}, for a loose bag.
var _stands_kept: Dictionary = {}
var _loose: Array[Vector3] = []
var _loose_ms: int = -1000000
var _poll_ms: int = -1


## Bumps `epoch`, so no enclosure answer outlives the round. `director_host` may also be a session (the match lab's
## bank tracker hands one), whose own `director_host` is then used.
func load_round(director_host: Object, round_number: int) -> void:
	host = director_host as DirectorHost if director_host is DirectorHost else (director_host.get("director_host") as DirectorHost if director_host != null else null)
	round_index = round_number
	pedestals.clear()
	var items: Variant = host.item_service()
	if items != null:
		var registry: Variant = (items as Object).get("registry")
		if registry != null:
			for record: Dictionary in (registry as RefCounted).call("all"):
				if str(record.origin_kind) != WorldItemRegistry.ORIGIN_MAP or str(record.item_class) != ITEM_CLASS:
					continue
				pedestals.append({"item_id": int(record.item_id), "point": SourceSpace.godot_point(record.origin as Vector3), "source": record.origin as Vector3})
	_watch.clear()
	_enclosure.clear()
	_stands_kept.clear()
	_loose.clear()
	_loose_ms = -1000000
	_poll_ms = -1
	epoch += 1
	warm()


## Once per match, since the map does not change; called at round load, so it runs in the freeze, not in a fight.
func warm() -> void:
	var nav: Object = _navigation()
	if nav == null or not nav.has_method("point_ids") or not nav.has_method("point_position"):
		return
	if _cells_nav == nav:
		return
	var began: int = Time.get_ticks_usec()
	_cells_nav = nav
	_cells.clear()
	_cell_ids.clear()
	_zone_nodes.clear()
	_zone_node_ids.clear()
	_zone_node_main.clear()
	scans += 1
	for id: int in nav.call("point_ids") as PackedInt64Array:
		PointIndex.add_point(_cells, _cell_ids, id, nav.call("point_position", id) as Vector3)
	for index: int in zone_count():
		zone_nodes(index)
		zone_node_main(index)
	warm_us = Time.get_ticks_usec() - began


func pedestal_points() -> PackedVector3Array:
	var out := PackedVector3Array()
	for pedestal: Dictionary in pedestals:
		out.append(pedestal.point as Vector3)
	return out


func escape_zones() -> RefCounted:
	var arena: Arena = host.arena_definition() if host != null else null
	return arena.escape_volumes() if arena != null else null


func zone_count() -> int:
	var zones: RefCounted = escape_zones()
	return int(zones.call("count")) if zones != null else 0


func zone_centre(index: int) -> Vector3:
	var zones: RefCounted = escape_zones()
	return SourceSpace.godot_point(zones.call("midpoint", index) as Vector3)


## The engine's own broad test, as `zone_nodes` uses it.
func in_zone(index: int, feet: Vector3) -> bool:
	var zones: RefCounted = escape_zones()
	if zones == null or index < 0 or index >= zone_count():
		return false
	var box: AABB = (zones.call("bounds", index) as AABB).grow(EscapeZones.LINK_PAD)
	var origin: Vector3 = SourceSpace.actor_origin(feet)
	return EscapeZones.boxes_overlap(box, origin + EscapeZones.BODY_MINS, origin + EscapeZones.BODY_MAXS)


## The touch box and the item service's own sight gate.
func grabs_from(feet: Vector3, bag_source: Vector3) -> bool:
	return Rules.player_touches_item(SourceSpace.actor_origin(feet), bag_source) and _gate_open(feet, bag_source)


## The graph points whose body box touches the padded zone box (the engine's own broad test), nearest the midpoint
## first.
func zone_nodes(index: int) -> Array[Vector3]:
	if _zone_nodes.has(index):
		return _zone_nodes[index]
	var out: Array[Vector3] = []
	var zones: RefCounted = escape_zones()
	var nav: Object = _navigation()
	if zones != null and nav != null and nav.has_method("point_ids") and nav.has_method("point_position"):
		warm()
		var box: AABB = (zones.call("bounds", index) as AABB).grow(EscapeZones.LINK_PAD)
		# Source x runs against Godot x, and source y is Godot z: the flat window of the box, widened by the body.
		var low := Vector2(-(box.end.x + 16.0) / SourceSpace.UNITS_PER_METRE, (box.position.y - 16.0) / SourceSpace.UNITS_PER_METRE)
		var high := Vector2(-(box.position.x - 16.0) / SourceSpace.UNITS_PER_METRE, (box.end.y + 16.0) / SourceSpace.UNITS_PER_METRE)
		for feet: Vector3 in PointIndex.points_in(_cells, low.x, high.x, low.y, high.y):
			if feet.x < low.x or feet.x > high.x or feet.z < low.y or feet.z > high.y:
				continue
			var origin: Vector3 = SourceSpace.actor_origin(feet)
			if EscapeZones.boxes_overlap(box, origin + EscapeZones.BODY_MINS, origin + EscapeZones.BODY_MAXS):
				out.append(feet)
		PointIndex.sort_flat_nearest(out, zone_centre(index))
	_zone_nodes[index] = out
	return out


## Read off the point index `warm` built, so no lookup is made; -1 where the index has none.
func zone_node_ids(index: int) -> PackedInt32Array:
	if _zone_node_ids.has(index):
		return _zone_node_ids[index]
	var nodes: Array[Vector3] = zone_nodes(index)
	var out := PackedInt32Array()
	for feet: Vector3 in nodes:
		out.append(PointIndex.point_id(_cells, _cell_ids, feet))
	_zone_node_ids[index] = out
	return out


## 1 per zone node in the graph's largest strongly connected component; empty when the navigation keeps no labels.
func zone_node_main(index: int) -> PackedByteArray:
	if _zone_node_main.has(index):
		return _zone_node_main[index]
	var ids: PackedInt32Array = zone_node_ids(index)
	var out: PackedByteArray = NavReach.main_component_flags(_navigation(), ids)
	_zone_node_main[index] = out
	return out


## `{blockers, stands, near}` for pedestal `index` as the world is now (keys in the design document). A stand may not
## be walkable: the caller checks that, and falls back to the blockers.
func enclosure(index: int) -> Dictionary:
	var kept: Variant = _enclosure.get(index)
	if kept != null and int((kept as Dictionary).epoch) == epoch:
		return kept as Dictionary
	var answer: Dictionary = {"epoch": epoch, "blockers": [] as Array[String], "stands": [] as Array[Vector3], "near": [] as Array[Vector3]}
	if index >= 0 and index < pedestals.size():
		var found: Dictionary = stands_at(pedestals[index].source as Vector3)
		answer["stands"] = found.stands
		answer["blockers"] = found.blockers
		answer["near"] = found.near
		for id: String in found.blockers as Array[String]:
			_watch[id] = false
	_enclosure[index] = answer
	return answer


## `enclosure` for a dropped bag at `bag_source` (source units).
func stands_at(bag_source: Vector3) -> Dictionary:
	var key := Vector3i(roundi(bag_source.x * 4.0), roundi(bag_source.y * 4.0), roundi(bag_source.z * 4.0))
	var kept: Variant = _stands_kept.get(key)
	if kept != null and int((kept as Dictionary).epoch) == epoch:
		return (kept as Dictionary).answer as Dictionary
	var answer: Dictionary = _stands_at(bag_source)
	_stands_kept[key] = {"epoch": epoch, "answer": answer}
	return answer


func _stands_at(bag_source: Vector3) -> Dictionary:
	var stands: Array[Vector3] = []
	var failing: Array[Vector3] = []
	var nav: Object = _navigation()
	var bag: Vector3 = SourceSpace.godot_point(bag_source)
	if nav != null and nav.has_method("point_ids") and nav.has_method("point_position"):
		warm()
		for feet: Vector3 in PointIndex.points_in(_cells, bag.x - STAND_PREFILTER_M, bag.x + STAND_PREFILTER_M, bag.z - STAND_PREFILTER_M, bag.z + STAND_PREFILTER_M):
			if absf(feet.x - bag.x) > STAND_PREFILTER_M or absf(feet.z - bag.z) > STAND_PREFILTER_M:
				continue
			if not Rules.player_touches_item(SourceSpace.actor_origin(feet), bag_source):
				continue
			if _gate_open(feet, bag_source):
				stands.append(feet)
			else:
				failing.append(feet)
	PointIndex.sort_nearest(stands, bag)
	PointIndex.sort_nearest(failing, bag)
	# Named even when there are stands: one the bot cannot walk to leaves the breakable as the only way.
	var blockers: Array[String] = []
	if not failing.is_empty():
		blockers = _blockers(failing, bag_source)
	return {"stands": stands, "blockers": blockers, "near": failing}


func _gate_open(feet: Vector3, bag_source: Vector3) -> bool:
	var items: Object = host.item_service()
	if items == null:
		return true
	return not bool(items.call("_bag_out_of_sight", "", SourceSpace.actor_origin(feet), bag_source, ITEM_CLASS))


## The intact breakables on the grab rays from the nearest failing points, most often hit first.
func _blockers(failing: Array[Vector3], bag_source: Vector3) -> Array[String]:
	var counts: Dictionary = {}
	var space: PhysicsDirectSpaceState3D = ThinkSpace.of(host.world_node(), &"facts/blockers")
	var world_of: Callable = Callable(host.world_node(), &"get_world_3d")
	var to: Vector3 = SourceSpace.godot_point(bag_source)
	var taken: int = 0
	var destroy: Object = _destroy()
	for feet: Vector3 in failing:
		if taken >= BLOCKER_SAMPLES:
			break
		taken += 1
		var origin: Vector3 = SourceSpace.actor_origin(feet)
		var from: Vector3 = SourceSpace.godot_point(Vector3(origin.x, origin.y, bag_source.z))
		if from.is_equal_approx(to):
			continue
		# The grab ray's own MASK_SHOT (g_active.c:329), which the map's clip brushes do not stop (bg_public.h:1346):
		# a breakable behind clip is what blocks it. `shot_ray` asks the same space `of` answered above.
		var none: Array[RID] = []
		var query: PhysicsRayQueryParameters3D = ThinkSpace.shot_ray(world_of, from, to, CollisionLayers.SHOT_MASK, none)
		query.hit_from_inside = true
		var hit: Dictionary = space.intersect_ray(query)
		if hit.is_empty() or not hit.collider is Object:
			continue
		var entity: String = str((hit.collider as Object).get_meta("map_entity_id", ""))
		if entity.is_empty() or destroy == null:
			continue
		var info: Dictionary = destroy.call("target_info", entity) as Dictionary
		if info.is_empty() or bool(info.broken):
			continue
		counts[entity] = int(counts.get(entity, 0)) + 1
	var out: Array[String] = []
	for entity: Variant in counts:
		out.append(str(entity))
	out.sort_custom(func(a: String, b: String) -> bool:
		return int(counts[a]) > int(counts[b]) or (int(counts[a]) == int(counts[b]) and a < b))
	return out


## For a caller that knows the world has just changed (a safe has broken), whatever `epoch` says.
func forget() -> void:
	_enclosure.clear()
	_stands_kept.clear()


## Reads the watched breakables, at most once per match millisecond, and moves `epoch` when one has changed.
func poll(now_ms: int) -> void:
	if now_ms == _poll_ms or _watch.is_empty():
		return
	_poll_ms = now_ms
	var destroy: Object = _destroy()
	if destroy == null:
		return
	for id: Variant in _watch.keys():
		var info: Dictionary = destroy.call("target_info", str(id)) as Dictionary
		var broken: bool = bool(info.get("broken", true))
		if broken != bool(_watch[id]):
			_watch[id] = broken
			epoch += 1
			_enclosure.clear()
			_stands_kept.clear()


## Post candidates that see `centre`, one per index cell (selection in the design document). A ray ending on a
## named blocker counts as seeing: a bag in a safe is seen by seeing the safe. Map facts only: no actor is on the ray.
func sighted_points(centre: Vector3, r_min: float, r_max: float, ideal: float, dy: float, lift: float, blockers: Array[String], sight: bool = true) -> Array[Vector3]:
	var out: Array[Vector3] = []
	if _cells.is_empty() or host == null:
		return out
	var points: Array[Vector3] = PointIndex.best_per_cell(_cells, centre, r_min, r_max, ideal, dy)
	var space: PhysicsDirectSpaceState3D = ThinkSpace.of(host.world_node(), &"facts/sighted")
	var target: Vector3 = centre + Vector3.UP * lift
	for feet: Vector3 in points:
		if not sight:
			out.append(feet)
			continue
		rays += 1
		var query := PhysicsRayQueryParameters3D.create(feet + Vector3.UP * POST_EYE_LIFT_M, target, WORLD_MASK)
		var hit: Dictionary = space.intersect_ray(query)
		if hit.is_empty():
			out.append(feet)
		elif hit.collider is Object and (str((hit.collider as Object).get_meta("map_entity_id", "")) in blockers):
			out.append(feet)
	return out


## The graph links leaving the flat disc round `centre`, as `[{bearing, point}]` at each link's middle. Only the rim
## is read, since `reach` is longer than any link. `first_column` and `columns` let a caller spread the walk over
## calls (see the design document).
func boundary_crossings(centre: Vector3, radius: float, reach: float, dy: float, first_column: int = 0, columns: int = -1) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var nav: Object = _navigation()
	if nav == null or _cells.is_empty() or not nav.has_method("point_connections"):
		return out
	var inner: float = radius - reach
	var low := Vector2i(floori((centre.x - radius) / INDEX_CELL_M), floori((centre.z - radius) / INDEX_CELL_M))
	var high := Vector2i(floori((centre.x + radius) / INDEX_CELL_M), floori((centre.z + radius) / INDEX_CELL_M))
	var half_diagonal: float = INDEX_CELL_M * 0.7072
	var last_column: int = high.x if columns < 0 else mini(high.x, low.x + first_column + columns - 1)
	for cx: int in range(low.x + first_column, last_column + 1):
		for cz: int in range(low.y, high.y + 1):
			var key := Vector2i(cx, cz)
			var points: Variant = _cells.get(key)
			if points == null:
				continue
			var middle := Vector2((float(cx) + 0.5) * INDEX_CELL_M - centre.x, (float(cz) + 0.5) * INDEX_CELL_M - centre.z)
			var gap: float = middle.length()
			if gap + half_diagonal < inner or gap - half_diagonal > radius:
				continue
			var ids: Array[int] = _cell_ids[key]
			for index: int in (points as Array[Vector3]).size():
				var feet: Vector3 = (points as Array[Vector3])[index]
				var distance: float = Vector2(feet.x - centre.x, feet.z - centre.z).length()
				if distance > radius or distance < inner or absf(feet.y - centre.y) > dy:
					continue
				for other: int in nav.call("point_connections", ids[index]) as PackedInt64Array:
					link_reads += 1
					var beyond: Vector3 = nav.call("point_position", other) as Vector3
					if Vector2(beyond.x - centre.x, beyond.z - centre.z).length() <= radius:
						continue
					var mid: Vector3 = (feet + beyond) * 0.5
					out.append({"bearing": atan2(mid.x - centre.x, mid.z - centre.z), "point": mid})
	return out


func boundary_columns(centre: Vector3, radius: float) -> int:
	return PointIndex.boundary_columns(centre, radius)


## Broken ones are left out.
func breakable_points(entities: Array[String]) -> Array[Vector3]:
	var out: Array[Vector3] = []
	var destroy: Object = _destroy()
	if destroy == null:
		return out
	for entity: String in entities:
		var info: Dictionary = destroy.call("target_info", entity) as Dictionary
		if info.is_empty() or bool(info.broken):
			continue
		out.append(info.point as Vector3)
	return out


## The registry's live answer: asked only for a bot that sees the pedestal.
func bag_present(index: int) -> bool:
	if index < 0 or index >= pedestals.size():
		return false
	var items: Object = host.item_service()
	if items == null:
		return false
	var registry: RefCounted = items.get("registry") as RefCounted
	var item_id: int = int(pedestals[index].item_id)
	return bool(registry.call("has", item_id)) and not bool(registry.call("is_hidden", item_id))


## A bot is told of a loose bag only when it sees it (`sees`).
func loose_bags(now_ms: int) -> Array[Vector3]:
	if now_ms - _loose_ms < LOOSE_REFRESH_MS and now_ms >= _loose_ms:
		return _loose
	_loose_ms = now_ms
	_loose = []
	var items: Object = host.item_service()
	if items == null:
		return _loose
	var registry: RefCounted = items.get("registry") as RefCounted
	for record: Dictionary in registry.call("list"):
		if str(record.item_class) == ITEM_CLASS and str(record.origin_kind) != WorldItemRegistry.ORIGIN_MAP:
			_loose.append(SourceSpace.godot_point(record.origin as Vector3))
	return _loose


## The session's own sight test, as `ReflexDirector._perceives` uses it: range, view cone and a ray from the eye.
## A perception of the bot's own.
func sees(actor: CharacterBody3D, point: Vector3) -> bool:
	if actor.global_position.distance_to(point) > SIGHT_RANGE_M:
		return false
	var aim: Vector2 = actor.get_aim()
	var origin: Vector3 = ThinkSpace.eye_origin(actor, aim, &"facts/eye")
	var direction: Vector3 = point - origin
	var facing: Vector3 = -Basis(Vector3.UP, aim.x).z
	if not host.within_sight_cone(facing, direction):
		return false
	var exclude: Array[RID] = [actor.get_rid()]
	var query := PhysicsRayQueryParameters3D.create(origin, point + Vector3.UP * LOOK_LIFT_M, SIGHT_MASK, ThinkSpace.excluded(exclude))
	return ThinkSpace.of(actor, &"facts/sees").intersect_ray(query).is_empty()


## Destroy learns its host only on its first `assign` or `fill`, and `target_info` comes before either, so the bind
## is made here, once.
func _destroy() -> Object:
	var destroy: Object = destroy_director if host != null else null
	if destroy != null and destroy.get("host") == null:
		destroy.set("host", host)
	return destroy


func _navigation() -> Object:
	var arena: Arena = host.arena_definition() if host != null else null
	return arena.navigation if arena != null else null
