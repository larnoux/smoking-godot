# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/gameplay/contracts/item_world_access.gd"
## Bind stable tables at match initialization. Fetch team state and round rules on every
## call because installing the mode replaces both. Return reusable facts about positions
## and facing without exposing nodes or physics handles.

const ThinkSpace = preload("res://scripts/gameplay/ai/think_space.gd")

var _participants: Dictionary
var _actors: Dictionary
## Human slots nobody currently occupies.
var _vacant: Dictionary
var _ids: Array[String]
var _match: RefCounted
var _events: Signal
var _space_state: Callable
var _team_state_now: Callable
var _round_rules_now: Callable
## Returns the World3D that holds the clip-free copy of the world body for a MASK_SHOT trace.
## While it is invalid, every trace is the plain ray. It is never called on a worker thread,
## where `ThinkSpace.shot_ray` asks the mirror's counterpart instead.
var _world_of: Callable

var _actor: Dictionary = {
	"id": "", "alive": false, "vacant": false, "has_body": false, "origin": Vector3.ZERO, "yaw": 0.0,
}
var _context: Dictionary = {
	"has_session_team": false, "session_team": 0, "has_robber_side": false, "robber_side": 0,
	"switch_block": "",
}
var _hit: Dictionary = {"position": Vector3.ZERO, "normal": Vector3.ZERO}
## The answer for an id outside the roster and for a ray that met nothing. Read-only, so a
## caller that writes into it is stopped there instead of changing every later answer.
var _none: Dictionary = {}


func _init(
		participant_table: Dictionary, actor_table: Dictionary, vacant_seats: Dictionary,
		roster_ids: Array[String], match_bookkeeping: RefCounted, event_signal: Signal,
		space_state: Callable, team_state_now: Callable, round_rules_now: Callable,
		world_of: Callable = Callable()) -> void:
	_participants = participant_table
	_actors = actor_table
	_vacant = vacant_seats
	_ids = roster_ids
	_match = match_bookkeeping
	_events = event_signal
	_space_state = space_state
	_team_state_now = team_state_now
	_round_rules_now = round_rules_now
	_world_of = world_of
	_none.make_read_only()


## The port over a world with no match in it. Nobody is seated, no event is published, and a
## ray is cast exactly as in a match. A tool uses it to ask the item service's sight gate about
## a map it has no session for.
static func for_world(space_state: Callable, world_of: Callable = Callable()) -> RefCounted:
	var nobody: Array[String] = []
	return new({}, {}, {}, nobody, null, Signal(), space_state, Callable(), Callable(), world_of)


func actor_ids() -> Array[String]:
	if _match == null:
		return _ids
	return _match.participant_ids


func actor_facts(id: String) -> Dictionary:
	if not _participants.has(id):
		return _none
	_actor["id"] = id
	_actor["alive"] = bool(_match.alive.get(id, false))
	_actor["vacant"] = _vacant.has(id)
	var body: Node3D = _actors.get(id)
	if body == null:
		_actor["has_body"] = false
		_actor["origin"] = Vector3.ZERO
		_actor["yaw"] = 0.0
	else:
		_actor["has_body"] = true
		_actor["origin"] = body.global_position
		_actor["yaw"] = body.rotation.y
	return _actor


func pickup_context(id: String) -> Dictionary:
	var teams: RefCounted = _team_state_now.call() if _team_state_now.is_valid() else null
	_context["has_session_team"] = teams != null
	_context["session_team"] = int(teams.team_of(_ids.find(id))) if teams != null else 0
	# Read `PERS_ROBBER`'s side as it was snapshotted at round start. The live side moves during
	# the gap after a round is decided. A rules object without the snapshot falls back to `robber_side()`.
	var rules: RefCounted = _round_rules_now.call() if _round_rules_now.is_valid() else null
	var has_side: bool = false
	var side: int = 0
	if rules != null:
		if rules.has_method(&"round_robber_side"):
			has_side = true
			side = int(rules.round_robber_side())
		elif rules.has_method(&"robber_side"):
			has_side = true
			side = int(rules.robber_side())
	_context["has_robber_side"] = has_side
	_context["robber_side"] = side
	var loadout: RefCounted = _participants[id].loadout if _participants.has(id) else null
	_context["switch_block"] = "" if loadout == null else str(loadout.switch_block_reason())
	return _context


func trace(request: Dictionary) -> Dictionary:
	var rids: Array[RID] = []
	var exclude_actor: String = request.exclude_actor
	if not exclude_actor.is_empty():
		var body: Variant = _actors.get(exclude_actor)
		if body is CollisionObject3D:
			rids.append((body as CollisionObject3D).get_rid())
	var query: PhysicsRayQueryParameters3D
	if bool(request.get("shot", false)):
		# MASK_SHOT (`_bag_out_of_sight`, g_active.c:319-336) has no CONTENTS_PLAYERCLIP (bg_public.h:1346), so
		# the map's clip, botclip and ladder brushes do not stop it. `shot_ray` swaps the world body for its
		# clip-free copy wherever one is in force, live or in the think mirror.
		query = ThinkSpace.shot_ray(_world_of, request.from as Vector3, request.to as Vector3, int(request.mask), rids)
	else:
		query = PhysicsRayQueryParameters3D.create(request.from as Vector3, request.to as Vector3, int(request.mask), ThinkSpace.excluded(rids))
	if bool(request.hit_from_inside):
		query.hit_from_inside = true
	# A bot's think reaches this ray through `_bag_out_of_sight`, so it asks the think seam's
	# space, which is `_space_state`'s unless one was handed over.
	var hit: Dictionary = ThinkSpace.of_source(_space_state, &"items/trace").intersect_ray(query)
	if hit.is_empty():
		return _none
	_hit["position"] = hit.position
	_hit["normal"] = hit.normal
	return _hit


func publish(event: Dictionary) -> void:
	if not _events.is_null():
		_events.emit(event)
