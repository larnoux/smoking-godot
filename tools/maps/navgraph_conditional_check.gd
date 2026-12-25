extends RefCounted
## Off-line passes over a navigation graph in the loaded map. Pass 1: everything solid. Pass 2: breakables
## lifted; what they alone refused is conditional on breaking them. Pass 3: each door a bot can open posed
## open; what only a closed door refused becomes permanent. A door-swing pass then records accepted links an
## open leaf blocks. Entity ids are `<map_id>:<entity index>`, read from each collider's `map_entity_id` meta.

const NavGraphNavigation = preload("res://scripts/adapters/maps/navgraph_navigation.gd")
const MovementSettingsLoader = preload("res://scripts/adapters/movement/movement_settings_loader.gd")
const EyePivot = preload("res://scripts/adapters/aim/eye_pivot.gd")
const MapEntityRules = preload("res://scripts/domain/maps/map_entity_rules.gd")

const BREAKABLE_CLASSES: Array[String] = ["func_breakable"]
const DOOR_CLASSES: Array[String] = ["func_door", "func_door_rotating"]
## `TRIGGER_DOOR` (g_mover.c:31): such a door is not usable; it opens only when something fires its targetname.
const TRIGGER_DOOR: int = 16
const START_OPEN: int = 1
const WALK_ACTIVATORS: Array[String] = ["trigger_multiple"]
const RELAY_CLASSES: Array[String] = ["target_relay", "target_delay"]
const CHAIN_DEPTH: int = 8
## Only the side of the door an opener stands on matters to a swing; this is far enough.
const OPENER_DISTANCE_SOURCE: float = 64.0
const AABB_GROW: float = 0.1
const QUERY_RESULTS: int = 32
const STATIC_MASK: int = 1
## Metres; canyon_match_interactions.gd `DOOR_REACH`.
const DOOR_REACH: float = 45.0 / 32.0
## Source units: the imported mesh sits a hair off the brush plane the tracer stood the waypoint on.
const RESEAT_BELOW_SOURCE: float = 4.0

## By instance id, so each layer is put back exactly.
var _saved_layers: Dictionary = {}
var _query := PhysicsShapeQueryParameters3D.new()
var _width: float = 0.0
var _height: float = 0.0
var _max_step_y: float = 0.0
var _reach_centre_y: float = 0.0
## Camera above the feet, standing and level: where the eye trace starts.
var _eye_height: float = 0.0


func _init() -> void:
	var profile := MovementSettingsLoader.profile()
	_width = profile.body_width
	_height = profile.standing_height
	_max_step_y = profile.step_height
	_eye_height = profile.standing_eye_height + EyePivot.RISE_UNITS * EyePivot.UNIT
	# `navigation._probe_size`, extended down over the floor cast's reach.
	var shrink: float = NavGraphNavigation.PROBE_SHRINK * 2.0
	var below: float = _max_step_y + NavGraphNavigation.PROBE_SHRINK
	var box := BoxShape3D.new()
	box.size = Vector3(_width - shrink, _height - shrink + below, _width - shrink)
	_query.shape = box
	_query.collision_mask = STATIC_MASK
	_reach_centre_y = _height * 0.5 - below * 0.5


## Not idempotent: a re-seated waypoint is moved in `navigation` itself, so a second call finds it
## standing and does not list it again. Later passes test it from the new feet.
func pass_one(navigation: RefCounted, reseat: bool = true) -> Dictionary:
	var started := Time.get_ticks_msec()
	var rejected_waypoints := PackedInt32Array()
	var reseated_waypoints: Array = []
	var standing := PackedByteArray()
	standing.resize(navigation.waypoint_count)
	for point_id: int in navigation.point_ids():
		var feet: Vector3 = navigation.point_position(point_id)
		var fits: bool = _standing(navigation, feet)
		if not fits and reseat:
			var seat: Vector3 = _reseat(navigation, feet)
			if is_finite(seat.y):
				navigation.move_point(point_id, seat)
				reseated_waypoints.append([point_id, _vector(seat)])
				fits = true
		standing[point_id] = 1 if fits else 0
		if not fits:
			rejected_waypoints.append(point_id)
	var waypoint_ms := Time.get_ticks_msec() - started

	started = Time.get_ticks_msec()
	var rejected_links: Array = []
	var walked: int = 0
	for point_id: int in navigation.point_ids():
		if standing[point_id] == 0:
			continue
		var from_point: Vector3 = navigation.point_position(point_id)
		for other: int in navigation.point_connections(point_id):
			walked += 1
			if standing[other] == 1 and navigation.segment_clear(from_point, navigation.point_position(other)):
				continue
			rejected_links.append([point_id, other])
	return {
		"standing": standing,
		"rejected_waypoints": rejected_waypoints,
		"reseated_waypoints": reseated_waypoints,
		"rejected_links": rejected_links,
		"walked": walked,
		"waypoint_ms": waypoint_ms,
		"link_ms": Time.get_ticks_msec() - started,
	}


## A coroutine: moved collision reaches the physics server only after two physics frames.
## `entity_fields` holds every entity of the map; `entity_nodes` alone cannot show a trigger volume's target.
func conditional_pass(navigation: RefCounted, world: World3D, tree: SceneTree, entity_nodes: Array,
		one: Dictionary, door_pass: bool = true, entity_fields: Dictionary = {}) -> Dictionary:
	var started := Time.get_ticks_msec()
	var standing1: PackedByteArray = one["standing"]
	var standing2: PackedByteArray = standing1.duplicate()
	var breakables: Array = _collect(entity_nodes, BREAKABLE_CLASSES)
	var doors: Array = _collect(entity_nodes, DOOR_CLASSES) if door_pass else []
	var result := {
		"conditional_entities": [],
		"conditional_waypoints": [],
		"conditional_links": [],
		"intact_only_waypoints": 0,
		"conditional_unattributed": {"waypoints": 0, "links": 0},
		"pass2_ms": 0,
	}
	result.merge(_no_door_result())
	if breakables.is_empty() and doors.is_empty():
		return result

	# Only what touches a lifted breakable can have changed answer.
	_lift(breakables)
	await _settle(tree)
	var recovered: Array = []
	var intact_only: int = 0
	for point_id: int in navigation.point_ids():
		var feet: Vector3 = navigation.point_position(point_id)
		if not _hits(_point_volume(feet), breakables):
			continue
		var fits: bool = _standing(navigation, feet)
		var was: bool = standing1[point_id] == 1
		if fits == was:
			continue
		standing2[point_id] = 1 if fits else 0
		if was:
			intact_only += 1
		else:
			recovered.append(point_id)
	var accepted: Array = []
	for pair: Array in _rejected_pairs(navigation, one, standing2):
		var from_point: Vector3 = navigation.point_position(int(pair[0]))
		var to_point: Vector3 = navigation.point_position(int(pair[1]))
		if not _hits(_point_volume(from_point).merge(_point_volume(to_point)), breakables):
			continue
		if navigation.segment_clear(from_point, to_point):
			accepted.append(pair)

	# Attribution is a question about the solid world.
	_restore()
	await _settle(tree)
	var lookup: Dictionary = _lookup(breakables)
	var waypoint_conditions: Dictionary = {}
	var unattributed_waypoints: Dictionary = {}
	for point_id: int in recovered:
		var blockers: Array = _attribute_point(world, navigation.point_position(point_id), lookup)
		if blockers.is_empty():
			unattributed_waypoints[point_id] = true
		else:
			waypoint_conditions[point_id] = blockers
	var unattributed_links: int = 0
	var link_conditions: Array = []
	for pair: Array in accepted:
		var source: int = int(pair[0])
		var target: int = int(pair[1])
		if unattributed_waypoints.has(source) or unattributed_waypoints.has(target):
			unattributed_links += 1
			continue
		var blockers: Array = _union(waypoint_conditions.get(source, []), waypoint_conditions.get(target, []))
		blockers = _union(blockers, _attribute_link(navigation, world,
			navigation.point_position(source), navigation.point_position(target), lookup))
		if blockers.is_empty():
			unattributed_links += 1
		else:
			link_conditions.append([source, target, blockers])

	# Only the entities something references, renumbered in list order.
	var used: Dictionary = {}
	for blockers: Array in waypoint_conditions.values():
		for index: int in blockers:
			used[index] = true
	for entry: Array in link_conditions:
		for index: int in entry[2]:
			used[index] = true
	var order: Array = used.keys()
	order.sort()
	var renumber: Dictionary = {}
	var entities: Array = []
	for index: int in order:
		renumber[index] = entities.size()
		var record: Dictionary = breakables[index]
		var box: AABB = record["aabb"]
		entities.append({
			"id": record["id"],
			"classname": record["classname"],
			"aabb_godot": [_vector(box.position), _vector(box.end)],
		})
	var waypoints_out: Array = []
	for point_id: int in waypoint_conditions:
		waypoints_out.append([point_id, _renumbered(waypoint_conditions[point_id], renumber)])
	waypoints_out.sort()
	var links_out: Array = []
	for entry: Array in link_conditions:
		links_out.append([entry[0], entry[1], _renumbered(entry[2], renumber)])
	result["conditional_entities"] = entities
	result["conditional_waypoints"] = waypoints_out
	result["conditional_links"] = links_out
	result["intact_only_waypoints"] = intact_only
	result["conditional_unattributed"] = {"waypoints": unattributed_waypoints.size(), "links": unattributed_links}
	result["pass2_ms"] = Time.get_ticks_msec() - started
	# Pass 3 runs on the solid world: an intact breakable stays in the way, so what it keeps needs nothing broken.
	if not doors.is_empty():
		result.merge(await _door_pass(navigation, tree, doors, one, standing2, accepted,
			entity_fields), true)
		result.merge(await _swing_pass(navigation, tree, doors, one, result["door_per_door"]), true)
	return result


func _no_door_result() -> Dictionary:
	return {
		"door_waypoints_kept": 0,
		"door_links_kept": 0,
		"door_per_door": {},
		"doors_locked": [],
		"doors_eye_unreachable": 0,
		"door_per_unit": {},
		"door_pass_ms": 0,
		# What `merge_door_pass` reads; the engine check does not write these out.
		"door_kept_waypoints": PackedInt32Array(),
		"door_kept_links": [],
		"door_new_rejected_links": [],
		"door_swing_links": [],
		"door_swing_entities": [],
		"door_swing_ms": 0,
	}


## Without TRIGGER_DOOR a door is usable (g_mover.c:1315-1318, :1425-1429) and a bot opens it by walking at it
## (g_active.c:392-398). With it, only a `trigger_multiple`, directly or through relays, opens it for a bot.
## `activators` are `classname:index`, a chain as `relay>...`, nearest the door first.
static func classify_door(door_id: String, fields: Dictionary, all_fields: Dictionary) -> Dictionary:
	var flags: int = str(fields.get("spawnflags", "0")).to_int()
	if flags & TRIGGER_DOOR == 0:
		return {"openable": true, "reason": "use_door", "activators": []}
	var targetname: String = str(fields.get("targetname", "")).to_lower()
	if targetname.is_empty():
		return {"openable": false, "reason": "locked:trigger_door_without_targetname", "activators": []}
	var found := {"walk": [], "other": [], "unresolved": false}
	_fire_sources(targetname, door_id, all_fields, found, [door_id], "")
	var walk: Array = found["walk"]
	var other: Array = found["other"]
	if not walk.is_empty():
		return {"openable": true, "reason": "trigger_door:" + WALK_ACTIVATORS[0], "activators": walk + other}
	if bool(found["unresolved"]):
		return {"openable": false, "reason": "locked:unresolved_chain", "activators": other}
	if other.is_empty():
		return {"openable": false, "reason": "locked:nothing_targets_it", "activators": []}
	var classes: Array = []
	for entry: String in other:
		var name: String = entry.get_slice(":", 0)
		if name not in classes:
			classes.append(name)
	classes.sort()
	return {"openable": false, "reason": "locked:only_non_walk_activators[%s]" % ",".join(classes), "activators": other}


## `visited` holds the door and the relays on the way, which stops a loop.
static func _fire_sources(targetname: String, door_id: String, all_fields: Dictionary, found: Dictionary,
		visited: Array, trail: String) -> void:
	var ids: Array = all_fields.keys()
	ids.sort_custom(func(a: String, b: String) -> bool: return _entity_number(a) < _entity_number(b))
	for id: String in ids:
		if id == door_id or id in visited:
			continue
		var fields: Dictionary = all_fields[id]
		if str(fields.get("target", "")).to_lower() != targetname:
			continue
		var classname: String = str(fields.get("classname", "")).to_lower()
		var label: String = "%s:%s" % [classname, id.get_slice(":", 1)]
		var chain: String = label if trail.is_empty() else trail + ">" + label
		if classname in WALK_ACTIVATORS:
			var restricted: int = str(fields.get("spawnflags", "0")).to_int() & 3
			(found["walk"] as Array).append(chain + ("" if restricted == 0 else "[team_only]"))
			continue
		if classname not in RELAY_CLASSES:
			(found["other"] as Array).append(chain)
			continue
		var relay_name: String = str(fields.get("targetname", "")).to_lower()
		if relay_name.is_empty():
			(found["other"] as Array).append(chain)
			continue
		if visited.size() > CHAIN_DEPTH:
			found["unresolved"] = true
			(found["other"] as Array).append(chain)
			continue
		var deeper := {"walk": [], "other": [], "unresolved": false}
		var next_visited: Array = visited.duplicate()
		next_visited.append(id)
		_fire_sources(relay_name, door_id, all_fields, deeper, next_visited, chain)
		(found["walk"] as Array).append_array(deeper["walk"])
		(found["other"] as Array).append_array(deeper["other"])
		if bool(deeper["unresolved"]):
			found["unresolved"] = true
		if (deeper["walk"] as Array).is_empty() and (deeper["other"] as Array).is_empty():
			(found["other"] as Array).append(chain)


static func _entity_number(id: String) -> int:
	return id.get_slice(":", 1).to_int()


## The source moves every entity of one non-empty `team` together (`G_FindTeams`, g_main.c:489-532;
## `MatchTeam`, g_mover.c:632-638, 1184-1186). A door with no team is a unit of its own.
static func door_units(records: Array) -> Array:
	var units: Array = []
	var by_team: Dictionary = {}
	for record: Dictionary in records:
		var team: String = str((record["fields"] as Dictionary).get("team", ""))
		if team.is_empty():
			units.append({"id": str(record["id"]), "records": [record]})
		elif by_team.has(team):
			((by_team[team] as Dictionary)["records"] as Array).append(record)
		else:
			var unit := {"id": "team:" + team, "records": [record]}
			by_team[team] = unit
			units.append(unit)
	return units


## Keeps what passes with one unit open, the rest closed, under every open pose of that unit: a rotating
## door swings away from its opener, and a use door without RETURN stays open (g_mover.c:682-688).
## What pass 2 accepted (`accepted2`) is conditional on a breakable and is not this pass's to touch.
func _door_pass(navigation: RefCounted, tree: SceneTree, doors: Array, one: Dictionary,
		standing2: PackedByteArray, accepted2: Array, entity_fields: Dictionary) -> Dictionary:
	var started := Time.get_ticks_msec()
	var out: Dictionary = _no_door_result()
	var fields_of: Dictionary = entity_fields
	if fields_of.is_empty():
		for record: Dictionary in doors:
			fields_of[str(record["id"])] = record["fields"]
	var per_door: Dictionary = out["door_per_door"]
	var locked: Array = out["doors_locked"]
	var openable: Array = []
	for record: Dictionary in doors:
		var id: String = str(record["id"])
		var verdict: Dictionary = classify_door(id, record["fields"], fields_of)
		per_door[id] = {
			"class": record["classname"],
			"openable": bool(verdict["openable"]),
			"reason": verdict["reason"],
			"activators": verdict["activators"],
			"waypoints": 0,
			"links": 0,
			"links_eye_unreachable": 0,
		}
		if bool(verdict["openable"]):
			openable.append(record)
		else:
			locked.append(id)
	if openable.is_empty():
		out["door_pass_ms"] = Time.get_ticks_msec() - started
		return out

	var rules := MapEntityRules.new()
	var units: Array = door_units(openable)
	# Closed and open boxes of each unit. Posing moves transforms only; no physics frame is needed.
	for unit: Dictionary in units:
		var sides: Array[int] = [1]
		for record: Dictionary in unit["records"]:
			if _has_two_swings(record):
				sides = [1, -1]
		unit["sides"] = sides
		var swept: Array = []
		for record: Dictionary in unit["records"]:
			var merged: AABB = record["aabb"]
			for side: int in sides:
				_pose(rules, record, side, true)
				merged = merged.merge(_current_box(record))
			_pose(rules, record, 1, false)
			swept.append({"grown": merged.grow(AABB_GROW)})
		unit["swept"] = swept
		unit["candidate_points"] = {}
		unit["candidate_links"] = {}

	var standing1: PackedByteArray = one["standing"]
	var potential: PackedByteArray = standing1.duplicate()
	for point_id: int in navigation.point_ids():
		if standing2[point_id] == 1:
			continue
		var volume: AABB = _point_volume(navigation.point_position(point_id))
		for unit: Dictionary in units:
			if _hits(volume, unit["swept"]):
				(unit["candidate_points"] as Dictionary)[point_id] = true
				potential[point_id] = 1
	var accepted_keys: Dictionary = {}
	for pair: Array in accepted2:
		accepted_keys[_pair_key(pair)] = true
	for pair: Array in _rejected_pairs(navigation, one, potential):
		if accepted_keys.has(_pair_key(pair)):
			continue
		var source: int = int(pair[0])
		var target: int = int(pair[1])
		var from_point: Vector3 = navigation.point_position(source)
		var to_point: Vector3 = navigation.point_position(target)
		var volume: AABB = _point_volume(from_point).merge(_point_volume(to_point))
		for unit: Dictionary in units:
			var points: Dictionary = unit["candidate_points"]
			if (standing1[source] == 1 or points.has(source)) and (standing1[target] == 1 or points.has(target)) \
					and _hits(volume, unit["swept"]):
				(unit["candidate_links"] as Dictionary)[_pair_key(pair)] = pair

	# Closing a unit is settled by the next unit's pose.
	var kept_waypoints: Dictionary = {}
	var kept_links: Dictionary = {}
	var per_unit: Dictionary = out["door_per_unit"]
	for unit: Dictionary in units:
		var candidate_points: Dictionary = unit["candidate_points"]
		var candidate_links: Dictionary = unit["candidate_links"]
		var own_waypoints: Dictionary = {}
		var own_links: Dictionary = {}
		if not candidate_points.is_empty() or not candidate_links.is_empty():
			var first_pose: bool = true
			for side: int in unit["sides"]:
				for record: Dictionary in unit["records"]:
					_pose(rules, record, side, true)
				await _settle(tree)
				var standing: PackedByteArray = standing1.duplicate()
				var clear_waypoints: Dictionary = {}
				var clear_links: Dictionary = {}
				for point_id: int in candidate_points:
					if _standing(navigation, navigation.point_position(point_id)):
						standing[point_id] = 1
						clear_waypoints[point_id] = true
				for key: int in candidate_links:
					var pair: Array = candidate_links[key]
					var source: int = int(pair[0])
					var target: int = int(pair[1])
					if standing[source] == 0 or standing[target] == 0:
						continue
					if navigation.segment_clear(navigation.point_position(source), navigation.point_position(target)):
						clear_links[key] = pair
				if first_pose:
					own_waypoints = clear_waypoints
					own_links = clear_links
					first_pose = false
				else:
					for point_id: int in own_waypoints.keys():
						if not clear_waypoints.has(point_id):
							own_waypoints.erase(point_id)
					for key: int in own_links.keys():
						if not clear_links.has(key):
							own_links.erase(key)
				for record: Dictionary in unit["records"]:
					_pose(rules, record, 1, false)
		unit["own_waypoints"] = own_waypoints
		unit["own_links"] = own_links
	# The eye trace is cast at the closed pose.
	await _settle(tree)
	var unreachable_doors: int = 0
	for unit: Dictionary in units:
		var candidate_points: Dictionary = unit["candidate_points"]
		var candidate_links: Dictionary = unit["candidate_links"]
		var before: int = (unit["own_links"] as Dictionary).size()
		var by_use: bool = true
		for record: Dictionary in unit["records"]:
			if str((per_door[str(record["id"])] as Dictionary)["reason"]) != "use_door":
				by_use = false
		var filtered: Dictionary = {"waypoints": unit["own_waypoints"], "links": unit["own_links"]}
		if by_use:
			filtered = _eye_filter(navigation, unit, standing1)
		var own_waypoints: Dictionary = filtered["waypoints"]
		var own_links: Dictionary = filtered["links"]
		var dropped: int = before - own_links.size()
		kept_waypoints.merge(own_waypoints)
		kept_links.merge(own_links)
		var member_ids: Array = []
		for record: Dictionary in unit["records"]:
			member_ids.append(str(record["id"]))
			var entry: Dictionary = per_door[str(record["id"])]
			entry["waypoints"] = own_waypoints.size()
			entry["links"] = own_links.size()
			entry["links_eye_unreachable"] = dropped
			entry["unit"] = unit["id"]
			if before > 0 and own_links.is_empty():
				unreachable_doors += 1
		per_unit[unit["id"]] = {"doors": member_ids, "waypoints": own_waypoints.size(), "links": own_links.size(),
			"candidate_waypoints": candidate_points.size(), "candidate_links": candidate_links.size(),
			"links_eye_unreachable": dropped}
	out["doors_eye_unreachable"] = unreachable_doors

	var kept_ids := PackedInt32Array(kept_waypoints.keys())
	kept_ids.sort()
	# Pass 1 never walked links out of a rejected waypoint, so the prune would keep any not listed here.
	var listed: Dictionary = {}
	for pair: Array in one["rejected_links"]:
		listed[_pair_key(pair)] = true
	var new_rejected: Array = []
	for point_id: int in kept_ids:
		for other: int in navigation.point_connections(point_id):
			var key: int = _pair_key([point_id, other])
			if not kept_links.has(key) and not listed.has(key):
				new_rejected.append([point_id, other])
				listed[key] = true
	var links_out: Array = kept_links.values()
	links_out.sort_custom(func(a: Array, b: Array) -> bool: return _pair_key(a) < _pair_key(b))

	out["door_waypoints_kept"] = kept_ids.size()
	out["door_links_kept"] = links_out.size()
	out["door_kept_waypoints"] = kept_ids
	out["door_kept_links"] = links_out
	out["door_new_rejected_links"] = new_rejected
	out["door_pass_ms"] = Time.get_ticks_msec() - started
	return out


## Every door with a shape, locked ones included, posed open alone on each swing: records each link pass 1
## accepted that it then blocks as `[source, target, door index, swing]`. Only the open pose is tested; the
## sweep on the way there is the runtime's dynamic-obstacle check.
func _swing_pass(navigation: RefCounted, tree: SceneTree, doors: Array, one: Dictionary,
		per_door: Dictionary) -> Dictionary:
	var started := Time.get_ticks_msec()
	var out: Dictionary = {"door_swing_links": [], "door_swing_entities": [], "door_swing_ms": 0}
	var rules := MapEntityRules.new()
	var standing1: PackedByteArray = one["standing"]
	var swings: Array = []
	for record: Dictionary in doors:
		var sides: Array[int] = [1]
		if _has_two_swings(record):
			sides = [1, -1]
		var poses: Array = []
		var seen: Dictionary = {}
		var merged: AABB = record["aabb"]
		for side: int in sides:
			var swing: int = _swing_of(record, _pose(rules, record, side, true))
			if seen.has(swing):
				continue
			seen[swing] = true
			var box: AABB = _current_box(record)
			poses.append({"side": side, "swing": swing, "box": box.grow(AABB_GROW), "links": []})
			merged = merged.merge(box)
		_pose(rules, record, 1, false)
		swings.append({"record": record, "poses": poses, "grown": merged.grow(AABB_GROW)})

	var rejected_keys: Dictionary = {}
	for pair: Array in one["rejected_links"]:
		rejected_keys[_pair_key(pair)] = true
	var volumes: Dictionary = {}
	for point_id: int in navigation.point_ids():
		if standing1[point_id] == 1:
			volumes[point_id] = _point_volume(navigation.point_position(point_id))
	for point_id: int in volumes:
		var accepted_out: Array = []
		var reach: AABB = volumes[point_id]
		for other: int in navigation.point_connections(point_id):
			if standing1[other] == 0 or rejected_keys.has(_pair_key([point_id, other])):
				continue
			accepted_out.append(other)
			reach = reach.merge(volumes[other])
		if accepted_out.is_empty():
			continue
		var near: Array = []
		for entry: Dictionary in swings:
			if reach.intersects(entry["grown"]):
				near.append(entry)
		if near.is_empty():
			continue
		for other: int in accepted_out:
			var volume: AABB = (volumes[point_id] as AABB).merge(volumes[other])
			for entry: Dictionary in near:
				for pose: Dictionary in entry["poses"]:
					if volume.intersects(pose["box"]):
						(pose["links"] as Array).append([point_id, other])
	var door_totals: Dictionary = {}
	var records: Array = []
	for entry: Dictionary in swings:
		var record: Dictionary = entry["record"]
		var id: String = str(record["id"])
		var count: int = 0
		for pose: Dictionary in entry["poses"]:
			var candidates: Array = pose["links"]
			if candidates.is_empty():
				continue
			_pose(rules, record, int(pose["side"]), true)
			await _settle(tree)
			for pair: Array in candidates:
				var source: int = int(pair[0])
				var target: int = int(pair[1])
				var from_point: Vector3 = navigation.point_position(source)
				var to_point: Vector3 = navigation.point_position(target)
				if _standing(navigation, from_point) and _standing(navigation, to_point) \
						and navigation.segment_clear(from_point, to_point):
					continue
				records.append([source, target, id, int(pose["swing"])])
				count += 1
			_pose(rules, record, 1, false)
		door_totals[id] = count
	# So the next caller sees the solid world.
	await _settle(tree)

	var ids: Array = []
	for id: String in door_totals:
		if int(door_totals[id]) > 0:
			ids.append(id)
	ids.sort_custom(func(a: String, b: String) -> bool: return _entity_number(a) < _entity_number(b))
	var index_of: Dictionary = {}
	for index: int in ids.size():
		index_of[ids[index]] = index
	var links: Array = []
	for row: Array in records:
		links.append([int(row[0]), int(row[1]), int(index_of[row[2]]), int(row[3])])
	links.sort_custom(func(a: Array, b: Array) -> bool:
		if a[2] != b[2]:
			return a[2] < b[2]
		if a[3] != b[3]:
			return a[3] < b[3]
		return _pair_key(a) < _pair_key(b))
	for id: String in per_door:
		(per_door[id] as Dictionary)["door_swing_links"] = int(door_totals.get(id, 0))
	out["door_swing_links"] = links
	out["door_swing_entities"] = ids
	out["door_swing_ms"] = Time.get_ticks_msec() - started
	return out


## A link starting inside the closed door is no approach: a bot is there only after opening it, so it
## survives only when a surviving link enters its source. A waypoint left with no links is dropped.
func _eye_filter(navigation: RefCounted, unit: Dictionary, standing1: PackedByteArray) -> Dictionary:
	var own_waypoints: Dictionary = unit["own_waypoints"]
	var own_links: Dictionary = unit["own_links"]
	var boxes: Array[AABB] = []
	for record: Dictionary in unit["records"]:
		boxes.append(_current_box(record))
	var kept: Dictionary = {}
	var inside: Array = []
	var enterable: Dictionary = {}
	for key: int in own_links:
		var pair: Array = own_links[key]
		var source: int = int(pair[0])
		if standing1[source] == 0:
			inside.append(key)
			continue
		if _eye_opens(boxes, navigation.point_position(source), navigation.point_position(int(pair[1]))):
			kept[key] = pair
			if standing1[int(pair[1])] == 0:
				enterable[int(pair[1])] = true
	var changed: bool = not inside.is_empty()
	while changed:
		changed = false
		for key: int in inside:
			var pair: Array = own_links[key]
			if kept.has(key) or not enterable.has(int(pair[0])):
				continue
			kept[key] = pair
			changed = true
			if standing1[int(pair[1])] == 0:
				enterable[int(pair[1])] = true
	var touched_before: Dictionary = {}
	for pair: Array in own_links.values():
		touched_before[int(pair[0])] = true
		touched_before[int(pair[1])] = true
	var touched_after: Dictionary = {}
	for pair: Array in kept.values():
		touched_after[int(pair[0])] = true
		touched_after[int(pair[1])] = true
	var waypoints: Dictionary = {}
	for point_id: int in own_waypoints:
		if touched_before.has(point_id) and not touched_after.has(point_id):
			continue
		waypoints[point_id] = true
	return {"waypoints": waypoints, "links": kept}


## The bot's eye trace (g_sg_utils.c:602-630): a level ray `DOOR_REACH` long from the camera, every
## `EDGE_SAMPLE_DISTANCE` along the link, against the door's envelope.
func _eye_opens(boxes: Array[AABB], from_point: Vector3, to_point: Vector3) -> bool:
	var run: float = Vector2(from_point.x, from_point.z).distance_to(Vector2(to_point.x, to_point.z))
	if run < 0.001:
		return true
	var heading := Vector3((to_point.x - from_point.x) / run, 0.0, (to_point.z - from_point.z) / run)
	var samples: int = maxi(1, ceili(run / NavGraphNavigation.EDGE_SAMPLE_DISTANCE))
	for index: int in samples + 1:
		var eye: Vector3 = from_point.lerp(to_point, float(index) / float(samples)) + Vector3.UP * _eye_height
		for box: AABB in boxes:
			if not box.has_point(eye) and box.intersects_segment(eye, eye + heading * DOOR_REACH):
				return true
	return false


## `prune_navgraph.py` drops what the merged lists name and keeps the rest.
func merge_door_pass(one: Dictionary, door: Dictionary) -> Dictionary:
	var kept: Dictionary = {}
	for point_id: int in (door["door_kept_waypoints"] as PackedInt32Array):
		kept[point_id] = true
	var rejected_waypoints := PackedInt32Array()
	for point_id: int in (one["rejected_waypoints"] as PackedInt32Array):
		if not kept.has(point_id):
			rejected_waypoints.append(point_id)
	var kept_links: Dictionary = {}
	for pair: Array in door["door_kept_links"]:
		kept_links[_pair_key(pair)] = true
	var rejected_links: Array = []
	for pair: Array in one["rejected_links"]:
		if not kept_links.has(_pair_key(pair)):
			rejected_links.append(pair)
	rejected_links.append_array(door["door_new_rejected_links"])
	return {"rejected_waypoints": rejected_waypoints, "rejected_links": rejected_links}


## The pose comes from the game's own rules and body, not a hand-moved transform.
func _pose(rules: RefCounted, record: Dictionary, side: int, open: bool) -> RefCounted:
	var fields: Dictionary = record["fields"]
	var node: Node3D = record["node"]
	var bounds: AABB = node.get("bounds_source")
	var state: RefCounted = rules.create_state(str(record["id"]), fields, bounds)
	if open:
		# A START_OPEN door is created open, and using it would close it.
		if not bool(state.start_open):
			rules.activate(state, _opener(state, fields, side), true)
			rules.advance(state, int(state.motion_delay_ms) + int(state.travel_duration_ms) + 1)
	else:
		state.offset_source = Vector3.ZERO
		state.angles_source = Vector3.ZERO
		state.status = "closed"
	node.call("apply_state", state)
	return state


## The sign the match's door state carries once `_select_rotating_side` picked a side; 0 for a door
## with one pose, which the runtime reads as "any".
func _swing_of(record: Dictionary, state: RefCounted) -> int:
	if not _has_two_swings(record):
		return 0
	var angles: Vector3 = state.open_angles_source
	for axis: int in 3:
		if angles[axis] != 0.0:
			return 1 if angles[axis] > 0.0 else -1
	return 0


## Source units. `_select_rotating_side` reads only which side of the door's plane it is on.
func _opener(state: RefCounted, fields: Dictionary, side: int) -> Vector3:
	var size: Vector3 = state.bounds_source.size
	var thin: int = 1 if size.y < size.x else 0
	var origin := Vector3.ZERO
	var raw: Variant = fields.get("origin", Vector3.ZERO)
	if raw is Vector3:
		origin = raw
	else:
		var parts: PackedStringArray = str(raw).split(" ", false)
		if parts.size() == 3:
			origin = Vector3(float(parts[0]), float(parts[1]), float(parts[2]))
	var at: Vector3 = origin + state.bounds_source.get_center()
	at[thin] += float(side) * OPENER_DISTANCE_SOURCE
	return at


## Spawnflag 128 is ROTATING_ONE_WAY.
func _has_two_swings(record: Dictionary) -> bool:
	if str(record["classname"]) != "func_door_rotating":
		return false
	var flags: int = str((record["fields"] as Dictionary).get("spawnflags", "0")).to_int()
	return flags & 128 == 0


func _current_box(record: Dictionary) -> AABB:
	var gathered := {"bodies": [], "aabb": AABB(), "has_shape": false}
	_gather(record["node"], gathered)
	return gathered["aabb"]


func _pair_key(pair: Array) -> int:
	return (int(pair[0]) << 32) | int(pair[1])


## An entity with no collision shape cannot block anything and is left out.
func _collect(entity_nodes: Array, classes: Array[String]) -> Array:
	var found: Array = []
	for raw: Variant in entity_nodes:
		var node := raw as Node3D
		if node == null:
			continue
		var fields: Variant = node.get("source_fields")
		if not fields is Dictionary:
			continue
		var classname: String = str((fields as Dictionary).get("classname", "")).to_lower()
		if classname not in classes:
			continue
		var gathered := {"bodies": [], "aabb": AABB(), "has_shape": false}
		_gather(node, gathered)
		if not bool(gathered["has_shape"]):
			continue
		var box: AABB = gathered["aabb"]
		found.append({
			"id": str(node.get("entity_id")),
			"classname": classname,
			"node": node,
			"fields": fields,
			"bodies": gathered["bodies"],
			"aabb": box,
			"grown": box.grow(AABB_GROW),
		})
	return found


func _gather(node: Node, gathered: Dictionary) -> void:
	if node is StaticBody3D:
		(gathered["bodies"] as Array).append(node)
	var shape_node := node as CollisionShape3D
	if shape_node != null and shape_node.shape != null:
		var mesh: ArrayMesh = shape_node.shape.get_debug_mesh()
		if mesh != null:
			var box: AABB = shape_node.global_transform * mesh.get_aabb()
			gathered["aabb"] = box if not bool(gathered["has_shape"]) else (gathered["aabb"] as AABB).merge(box)
			gathered["has_shape"] = true
	for child: Node in node.get_children():
		_gather(child, gathered)


func _lookup(records: Array) -> Dictionary:
	var lookup: Dictionary = {}
	for index: int in records.size():
		lookup[str((records[index] as Dictionary)["id"])] = index
	return lookup


func _lift(records: Array) -> void:
	for record: Dictionary in records:
		for body: StaticBody3D in record["bodies"]:
			var id: int = body.get_instance_id()
			if not _saved_layers.has(id):
				_saved_layers[id] = body.collision_layer
			body.collision_layer = 0


func _restore() -> void:
	for id: int in _saved_layers:
		var body := instance_from_id(id) as StaticBody3D
		if body != null:
			body.collision_layer = int(_saved_layers[id])
	_saved_layers.clear()


func _settle(tree: SceneTree) -> void:
	await tree.physics_frame
	await tree.physics_frame


func _standing(navigation: RefCounted, feet: Vector3) -> bool:
	var floor_y: float = navigation.floor_under(feet)
	return navigation.body_clear(feet) and is_finite(floor_y) and absf(floor_y - feet.y) <= _max_step_y


## INF `y` when there is no seat. The tracer ignores bezier patches and Godot collides with them, so a body
## box can start inside a patch less than a step above the feet; the seat is on that patch.
func _reseat(navigation: RefCounted, feet: Vector3) -> Vector3:
	var floor_y: float = navigation.floor_under(feet)
	var refused := Vector3(feet.x, INF, feet.z)
	if not is_finite(floor_y) or floor_y - feet.y > _max_step_y \
			or feet.y - floor_y > RESEAT_BELOW_SOURCE / 32.0 or floor_y == feet.y:
		return refused
	var seat := Vector3(feet.x, floor_y, feet.z)
	return seat if _standing(navigation, seat) else refused


## The body box, and the floor cast above and below it.
func _point_volume(feet: Vector3) -> AABB:
	var below: float = _max_step_y + NavGraphNavigation.PROBE_SHRINK
	return AABB(Vector3(feet.x - _width * 0.5, feet.y - below, feet.z - _width * 0.5),
		Vector3(_width, below + _max_step_y + _height, _width))


func _hits(volume: AABB, records: Array) -> bool:
	for record: Dictionary in records:
		if volume.intersects(record["grown"]):
			return true
	return false


## Includes every link out of a rejected waypoint: pass 1 never walked those.
func _rejected_pairs(navigation: RefCounted, one: Dictionary, standing: PackedByteArray) -> Array:
	var pairs: Array = []
	for pair: Array in one["rejected_links"]:
		if standing[int(pair[0])] == 1 and standing[int(pair[1])] == 1:
			pairs.append(pair)
	var rejected: PackedInt32Array = one["rejected_waypoints"]
	for point_id: int in rejected:
		if standing[point_id] == 0:
			continue
		for other: int in navigation.point_connections(point_id):
			if standing[other] == 1:
				pairs.append([point_id, other])
	return pairs


func _attribute_point(world: World3D, feet: Vector3, lookup: Dictionary) -> Array:
	var hits: Dictionary = {}
	_probe_at(world, feet, lookup, hits)
	var found: Array = hits.keys()
	found.sort()
	return found


## A ledge is also walked along its run at the source's height, the way `_link_clear` checks it.
func _attribute_link(navigation: RefCounted, world: World3D, from_point: Vector3, to_point: Vector3,
		lookup: Dictionary) -> Array:
	var hits: Dictionary = {}
	var run: float = Vector2(from_point.x, from_point.z).distance_to(Vector2(to_point.x, to_point.z))
	var samples: int = maxi(1, ceili(run / NavGraphNavigation.EDGE_SAMPLE_DISTANCE))
	var ends: Array[Vector3] = [to_point]
	if navigation.travel_between(from_point, to_point) == NavGraphNavigation.TRAVEL_WALK_OFF_LEDGE:
		ends.append(Vector3(to_point.x, from_point.y, to_point.z))
	for end: Vector3 in ends:
		for index: int in samples + 1:
			_probe_at(world, from_point.lerp(end, float(index) / float(samples)), lookup, hits)
	var found: Array = hits.keys()
	found.sort()
	return found


func _probe_at(world: World3D, feet: Vector3, lookup: Dictionary, hits: Dictionary) -> void:
	_query.transform = Transform3D(Basis.IDENTITY, feet + Vector3.UP * _reach_centre_y)
	for hit: Dictionary in world.direct_space_state.intersect_shape(_query, QUERY_RESULTS):
		var collider := hit.get("collider") as Object
		if collider == null:
			continue
		var id: String = str(collider.get_meta("map_entity_id", ""))
		if lookup.has(id):
			hits[int(lookup[id])] = true


func _union(first: Array, second: Array) -> Array:
	var merged: Dictionary = {}
	for index: int in first:
		merged[index] = true
	for index: int in second:
		merged[index] = true
	var found: Array = merged.keys()
	found.sort()
	return found


func _renumbered(blockers: Array, renumber: Dictionary) -> Array:
	var found: Array = []
	for index: int in blockers:
		found.append(int(renumber[index]))
	found.sort()
	return found


func _vector(value: Vector3) -> Array:
	return [value.x, value.y, value.z]
