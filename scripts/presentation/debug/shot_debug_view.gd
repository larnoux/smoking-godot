# SPDX-License-Identifier: GPL-2.0-or-later
## Pair shots by command sequence. Dashed intent omits server-only spread (g_weapon.c:621-623).
## Magenta shows the bodies rewound for the server trace.
extends Node3D

## The session's own Vanilla shot query, so the two lines can be compared at all.
const ShotQuery = preload("res://scripts/adapters/aim/actor_shot_query.gd")
const Ballistics = preload("res://scripts/domain/weapons/remington_ballistics.gd")
## The MASK_SHOT world: clip brushes are no wall to it. A client with no missile world
## has none, and its lines still stop on clip.
const ShotWorld = preload("res://scripts/adapters/weapons/shot_world.gd")
const CollisionLayers = preload("res://scripts/domain/combat/collision_layers.gd")

const LIFETIME_SECONDS: float = 2.0
const MAX_RECORDS: int = 12
## The server's own cast distance, so a line that met nothing ends where its does.
const CLIENT_RANGE: float = Ballistics.FORWARD_DISTANCE
## The proxy boxes are on the players' layer while their player is alive.
const SHOT_MASK: int = CollisionLayers.SHOT_MASK
## `weapon_bore_query.cast`'s default, which the server's V2 shot uses: world, bodies and
## a built gatling's column, without corpses.
const BORE_MASK: int = 7
## `weapon_bore_query.GUARD_MASK`: only world solids stop a shot at the muzzle.
const GUARD_MASK: int = 1
## Every tick: a sparser sample leaves a shot's command with no ray, and a ray taken after
## a shot carries its kick and points at the sky.
const HELD_SAMPLE_TICKS: int = 1
## Hard ceiling; the pairing window bounds it at about seventy.
const MAX_PENDING_RAYS: int = 96
const DASH_METRES: float = 0.35
const MAX_DASHES: int = 96
## Only a server too old to send `command_sequence` pairs by this window.
const PAIR_WINDOW_MS: int = 1200
## The float error of rolling one axis by the server's offset, not a disagreement.
const RESIDUAL_EPSILON_DEG: float = 0.02
const COINCIDENT_METRES: float = 0.01
## `network_client._build_proxy_body`'s name prefix.
const PROXY_PREFIX: String = "ProxyBody_"

const COLOUR_SERVER_HIT := Color(0.25, 1.0, 0.35)
const COLOUR_SERVER_MISS := Color(1.0, 0.72, 0.15)
const COLOUR_CLIENT_HIT := Color(1.0, 1.0, 1.0)
const COLOUR_CLIENT_MISS := Color(0.35, 0.65, 1.0)
const COLOUR_REWIND := Color(1.0, 0.25, 0.9)

## The constants above unless the prediction debug view retints them.
var colour_server_hit: Color = COLOUR_SERVER_HIT
var colour_server_miss: Color = COLOUR_SERVER_MISS
var colour_client_hit: Color = COLOUR_CLIENT_HIT
var colour_client_miss: Color = COLOUR_CLIENT_MISS
var colour_rewind: Color = COLOUR_REWIND

## Empty draws none.
var owner_id: String = ""
## False keeps recording but draws nothing.
var drawing: bool = true
## One line per shot, so a hidden-desktop run leaves evidence.
var logging: bool = true
## Newest last: {age, server, client, rewind}.
var records: Array[Dictionary] = []
## `disagreements`: different victims for one trigger pull that the server's spread roll
## does not explain (those are `spread_explained`). `unclaimed`: a server shot with no
## ray for its command. `coincident`: the two lines are one line, as V2 agreement is.
var counters: Dictionary = {"client_rays": 0, "server_shots": 0, "paired": 0,
	"rewound": 0, "disagreements": 0, "dropped": 0, "spread_explained": 0,
	"unclaimed": 0, "coincident": 0}

## Unclaimed client rays, oldest first.
var _pending: Array[Dictionary] = []
var _mesh: ImmediateMesh = null
var _instance: MeshInstance3D = null
var _query: RefCounted = ShotQuery.new()
var _was_firing: bool = false
var _held_ticks: int = 0
## So an empty view clears the mesh once and then costs nothing.
var _drawn: bool = false


func configure(id: String) -> void:
	owner_id = id
	if _instance != null:
		return
	_mesh = ImmediateMesh.new()
	_instance = MeshInstance3D.new()
	_instance.name = "ShotDebugLines"
	_instance.mesh = _mesh
	_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_instance.extra_cull_margin = 16384.0
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.vertex_color_use_as_albedo = true
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	# Through walls: the rewound box is usually behind or inside its player, and a line
	# ending in cover is what is in question.
	material.no_depth_test = true
	_instance.material_override = material
	add_child(_instance)


## Once per physics tick of the owner's command, after the client predicted it.
func note_command(actor: Node3D, command: RefCounted) -> void:
	if not is_instance_valid(actor) or command == null:
		return
	var firing: bool = bool(command.get("primary_held")) or bool(command.get("alternate_held"))
	if not firing:
		_was_firing = false
		_held_ticks = 0
		return
	var pressed: bool = not _was_firing
	_was_firing = true
	_held_ticks += 1
	if not pressed and _held_ticks % HELD_SAMPLE_TICKS != 0:
		return
	var line: Dictionary = _client_line(actor, Vector2(float(command.get("aim_yaw")), float(command.get("aim_pitch"))))
	if line.is_empty():
		return
	line["at_ms"] = Time.get_ticks_msec()
	# The server's shot event for this command carries the same number, so a refused
	# trigger pull goes unclaimed instead of sliding every later pair along.
	var sequence: Variant = command.get("sequence")
	line["sequence"] = int(sequence) if sequence is int else -1
	_pending.append(line)
	counters.client_rays = int(counters.client_rays) + 1
	while _pending.size() > MAX_PENDING_RAYS:
		_pending.pop_front()
		counters.dropped = int(counters.dropped) + 1


## Asked of the predicted body as the server asks the authoritative one: a bound V2 bore
## with its eye-to-muzzle guard (`arsenal_combat._resolve_authoritative_shot`), else the
## Vanilla corrected muzzle point (`CalcMuzzlePoint`), also for an unbound V2 actor.
func _client_line(actor: Node3D, aim: Vector2) -> Dictionary:
	var world: World3D = actor.get_world_3d()
	if world == null or world.direct_space_state == null:
		return {}
	var space: PhysicsDirectSpaceState3D = world.direct_space_state
	var exclude: Array[RID] = [actor.get_rid()]
	var bound: bool = actor.has_method("is_authoritative_aim_bound") and bool(actor.call("is_authoritative_aim_bound"))
	var bore := Transform3D.IDENTITY
	if bound:
		bore = actor.call("get_boxed_muzzle_transform")
	if bound and bore != Transform3D.IDENTITY:
		var bore_origin: Vector3 = bore.origin
		var bore_forward: Vector3 = (-bore.basis.z).normalized()
		var bore_ray_end: Vector3 = bore_origin + bore_forward * CLIENT_RANGE
		var eye: Vector3 = actor.call("eye_position") if actor.has_method("eye_position") else actor.global_position
		var guard: Dictionary = {}
		if eye.distance_to(bore_origin) > 0.00001:
			guard = space.intersect_ray(ShotWorld.ray(world, eye, bore_origin, GUARD_MASK, exclude))
		if not guard.is_empty():
			# The server never casts a shot whose muzzle is through a wall: its line is
			# the muzzle itself, and so is this one.
			return {"origin": bore_origin, "end": bore_origin, "ray_end": bore_origin,
				"direction": bore_forward, "basis": bore.basis, "hit": false, "target_id": "", "source": "bore",
				"muzzle_obstructed": true}
		var bore_hit: Dictionary = space.intersect_ray(ShotWorld.ray(world, bore_origin, bore_ray_end, BORE_MASK, exclude))
		return {"origin": bore_origin, "end": bore_hit.get("position", bore_ray_end), "ray_end": bore_ray_end,
			"direction": bore_forward, "basis": bore.basis, "hit": not bore_hit.is_empty(), "target_id": _proxy_id(bore_hit.get("collider")),
			"source": "bore", "muzzle_obstructed": false}
	var aim_basis: Basis = Ballistics.aim_basis(aim)
	var origin: Vector3 = _query.corrected_origin(actor, aim)
	var forward: Vector3 = -aim_basis.z
	var end: Vector3 = origin + forward * CLIENT_RANGE
	var hit: Dictionary = space.intersect_ray(ShotWorld.ray(world, origin, end, SHOT_MASK, exclude))
	# The basis lets `residual_deg` roll this axis by the server's spread offset.
	return {"origin": origin, "end": hit.get("position", end), "ray_end": end, "direction": forward,
		"basis": aim_basis, "hit": not hit.is_empty(), "target_id": _proxy_id(hit.get("collider")), "source": "eye",
		"muzzle_obstructed": false}


## Ignores every event but the owner's own `shot`.
func note_server_event(event: Dictionary) -> void:
	if owner_id.is_empty() or str(event.get("kind", "")) != "shot":
		return
	if str(event.get("actor_id", "")) != owner_id:
		return
	counters.server_shots = int(counters.server_shots) + 1
	var query: Dictionary = event.get("query", {}) if event.get("query", {}) is Dictionary else {}
	var origin: Vector3 = query.get("origin") if query.get("origin") is Vector3 else Vector3.ZERO
	var line_end: Vector3 = query.get("end") if query.get("end") is Vector3 else origin
	# Where the bullet really stopped, past whatever the first box was.
	var impact: Variant = event.get("impact_position")
	if not impact is Vector3:
		var hit: Dictionary = query.get("hit", {}) if query.get("hit", {}) is Dictionary else {}
		impact = hit.get("position")
	var victim: String = str(event.get("victim_id", ""))
	# A Vanilla query carries no axis: it is a straight line to its own far end.
	var direction: Vector3 = query.get("direction") if query.get("direction") is Vector3 else (
		(query.get("ray_end") as Vector3) - origin if query.get("ray_end") is Vector3 else line_end - origin)
	# The spread roll, lateral at `FORWARD_DISTANCE` (`arsenal_combat._resolve_shot`).
	var offset: Vector2 = event.get("offset") if event.get("offset") is Vector2 else Vector2.ZERO
	var server := {
		"origin": origin, "end": impact if impact is Vector3 else line_end,
		"direction": direction.normalized() if direction.length() > 0.0 else Vector3.ZERO,
		"offset": offset,
		"spread_angle": atan2(offset.length(), Ballistics.FORWARD_DISTANCE),
		"hit": not victim.is_empty(), "impact": impact is Vector3,
		"victim_id": victim, "damage": int(event.get("damage", 0)),
		"killed": bool(event.get("killed", false)), "location": int(event.get("location", -1)),
	}
	var rewind: Dictionary = event.get("rewind", {}) if event.get("rewind", {}) is Dictionary else {}
	if not rewind.is_empty():
		counters.rewound = int(counters.rewound) + 1
	var sequence: Variant = event.get("command_sequence")
	var client: Dictionary = _claim_client_ray(int(sequence) if sequence is int else -1)
	var record := {"age": 0.0, "server": server, "client": client, "rewind": rewind}
	if client.is_empty():
		counters.unclaimed = int(counters.unclaimed) + 1
	else:
		counters.paired = int(counters.paired) + 1
		if coincident(record):
			counters.coincident = int(counters.coincident) + 1
		if str(client.get("target_id", "")) != victim:
			if _spread_explains(record):
				counters.spread_explained = int(counters.spread_explained) + 1
			else:
				counters.disagreements = int(counters.disagreements) + 1
	records.append(record)
	while records.size() > MAX_RECORDS:
		records.pop_front()
	if logging:
		print(describe(records.back()))


func describe(record: Dictionary) -> String:
	var server: Dictionary = record.get("server", {})
	var client: Dictionary = record.get("client", {})
	var rewind: Dictionary = record.get("rewind", {})
	var server_part: String = "server %s end=%s" % [
		("hit %s for %d" % [str(server.get("victim_id", "")), int(server.get("damage", 0))]) if bool(server.get("hit", false)) else "miss",
		_place(server.get("end")),
	]
	var client_part: String = "client not sampled"
	if not client.is_empty():
		client_part = "client %s end=%s | %s" % [
			("hit " + str(client.get("target_id", ""))) if not str(client.get("target_id", "")).is_empty() else ("stopped on the world" if bool(client.get("hit", false)) else "hit nothing"),
			_place(client.get("end")),
			gap(record),
		]
	# Lag compensation always runs; the server publishes it only under `--shot-debug`.
	var rewind_part: String = "rewind not published (server has no --shot-debug)"
	if not rewind.is_empty():
		var moved: Array = rewind.get("targets", []) if rewind.get("targets", []) is Array else []
		var places: Array[String] = []
		for entry: Variant in moved:
			if entry is Dictionary:
				places.append("%s %.2f m back" % [str((entry as Dictionary).get("id", "")), ((entry as Dictionary).get("from", Vector3.ZERO) as Vector3).distance_to((entry as Dictionary).get("to", Vector3.ZERO))])
		rewind_part = "rewind %s %.1f ticks%s%s" % [
			str(rewind.get("reason", "")), float(rewind.get("ticks_back", 0.0)),
			" (clamped)" if bool(rewind.get("clamped", false)) else "",
			(": " + ", ".join(places)) if not places.is_empty() else "",
		]
	var agreed: String = "agree"
	if client.is_empty():
		agreed = "unpaired"
	elif coincident(record):
		# On screen it is one line, which reads as the client's line missing.
		agreed = "agree (same line)"
	elif str(client.get("target_id", "")) != str(server.get("victim_id", "")):
		agreed = "spread" if _spread_explains(record) else "DISAGREE"
	return "[shot debug] %s | %s | %s | %s" % [agreed, server_part, client_part, rewind_part]


## The angle left once the client axis is rolled by the server's offset as both resolvers
## roll it (firing basis, `FORWARD_DISTANCE`): a perfect guess of the intent reads zero.
## -1.0 without a pair of axes.
static func residual_deg(record: Dictionary) -> float:
	var server: Dictionary = record.get("server", {})
	var client: Dictionary = record.get("client", {})
	var server_axis: Variant = server.get("direction")
	var client_axis: Variant = client.get("direction")
	if not server_axis is Vector3 or not client_axis is Vector3:
		return -1.0
	if (server_axis as Vector3).length() <= 0.0 or (client_axis as Vector3).length() <= 0.0:
		return -1.0
	var rolled: Vector3 = client_axis
	var offset: Variant = server.get("offset")
	var basis: Variant = client.get("basis")
	if offset is Vector2 and basis is Basis and (offset as Vector2).length() > 0.0:
		var frame: Basis = basis
		var thrown: Vector3 = (client_axis as Vector3) * Ballistics.FORWARD_DISTANCE \
			+ frame.x * (offset as Vector2).x + frame.y * (offset as Vector2).y
		if thrown.length() > 0.0:
			rolled = thrown.normalized()
	return rad_to_deg((server_axis as Vector3).angle_to(rolled))


## Same start, same axis once the roll is accounted for, same player.
static func coincident(record: Dictionary) -> bool:
	var server: Dictionary = record.get("server", {})
	var client: Dictionary = record.get("client", {})
	if server.is_empty() or client.is_empty():
		return false
	if str(client.get("target_id", "")) != str(server.get("victim_id", "")):
		return false
	if not server.get("origin") is Vector3 or not client.get("origin") is Vector3:
		return false
	if (server.get("origin") as Vector3).distance_to(client.get("origin") as Vector3) > COINCIDENT_METRES:
		return false
	var residual: float = residual_deg(record)
	return residual >= 0.0 and residual <= RESIDUAL_EPSILON_DEG


## Same line fired, and the roll took the bullet off the body.
static func _spread_explains(record: Dictionary) -> bool:
	var server: Dictionary = record.get("server", {})
	if float(server.get("spread_angle", 0.0)) <= 0.0:
		return false
	var residual: float = residual_deg(record)
	return residual >= 0.0 and residual <= RESIDUAL_EPSILON_DEG


## Origin distance, axis angle and end distance; agreement reads as zeros.
static func gap(record: Dictionary) -> String:
	var server: Dictionary = record.get("server", {})
	var client: Dictionary = record.get("client", {})
	if server.is_empty() or client.is_empty():
		return "gap -"
	var server_origin: Variant = server.get("origin")
	var client_origin: Variant = client.get("origin")
	if not server_origin is Vector3 or not client_origin is Vector3:
		return "gap -"
	var axis := "-"
	var server_axis: Variant = server.get("direction")
	var client_axis: Variant = client.get("direction")
	if server_axis is Vector3 and client_axis is Vector3 and (server_axis as Vector3).length() > 0.0 and (client_axis as Vector3).length() > 0.0:
		# `raw` is the whole angle between the drawn lines: the residual plus the roll.
		axis = "%.3f deg residual (spread %.3f, raw %.3f)" % [
			maxf(0.0, residual_deg(record)),
			rad_to_deg(float(server.get("spread_angle", 0.0))),
			rad_to_deg((server_axis as Vector3).angle_to(client_axis as Vector3)),
		]
	var ends := "-"
	if server.get("end") is Vector3 and client.get("end") is Vector3:
		ends = "%.3f m" % (server.get("end") as Vector3).distance_to(client.get("end") as Vector3)
	return "gap origin=%.3f m axis=%s end=%s (%s)" % [
		(server_origin as Vector3).distance_to(client_origin as Vector3), axis, ends,
		str(client.get("source", "?")),
	]


static func _place(value: Variant) -> String:
	if not value is Vector3:
		return "-"
	var point: Vector3 = value
	return "(%.2f, %.2f, %.2f)" % [point.x, point.y, point.z]


func clear_records() -> void:
	records.clear()
	_pending.clear()


func toggle_drawing() -> bool:
	drawing = not drawing
	if not drawing:
		_redraw()
	return drawing


func _process(delta: float) -> void:
	if records.is_empty():
		if _drawn:
			_redraw()
		return
	for index: int in range(records.size() - 1, -1, -1):
		records[index]["age"] = float(records[index]["age"]) + delta
		if float(records[index]["age"]) >= LIFETIME_SECONDS:
			records.remove_at(index)
	_redraw()


## The ray of the shot's own command, or {}. Not the oldest ray: a refused click or a
## held trigger casts rays the server never answers. Older rays are dropped, passed over.
## `sequence` < 0 (a server without `command_sequence`) takes the oldest in the window.
func _claim_client_ray(sequence: int) -> Dictionary:
	var now: int = Time.get_ticks_msec()
	while not _pending.is_empty() and now - int(_pending[0]["at_ms"]) > PAIR_WINDOW_MS:
		_pending.pop_front()
		counters.dropped = int(counters.dropped) + 1
	if sequence < 0:
		return _pending.pop_front() if not _pending.is_empty() else {}
	for index: int in _pending.size():
		if int(_pending[index].get("sequence", -1)) != sequence:
			continue
		var claimed: Dictionary = _pending[index]
		_pending = _pending.slice(index + 1)
		counters.dropped = int(counters.dropped) + index
		return claimed
	return {}


func _proxy_id(collider: Variant) -> String:
	if not collider is Node:
		return ""
	var name: String = str((collider as Node).name)
	return name.trim_prefix(PROXY_PREFIX) if name.begins_with(PROXY_PREFIX) else ""


func _redraw() -> void:
	if _mesh == null:
		return
	_mesh.clear_surfaces()
	_drawn = false
	if not drawing or records.is_empty():
		return
	_mesh.surface_begin(Mesh.PRIMITIVE_LINES)
	for record: Dictionary in records:
		var fade: float = clampf(1.0 - float(record.get("age", 0.0)) / LIFETIME_SECONDS, 0.0, 1.0)
		_draw_record(record, fade)
	_mesh.surface_end()
	_drawn = true


func _draw_record(record: Dictionary, fade: float) -> void:
	var server: Dictionary = record.get("server", {})
	if not server.is_empty():
		var hit: bool = bool(server.get("hit", false))
		var colour: Color = colour_server_hit if hit else colour_server_miss
		_line(server.get("origin", Vector3.ZERO), server.get("end", Vector3.ZERO), colour, fade)
		if bool(server.get("impact", false)):
			_cross(server.get("end", Vector3.ZERO), 0.12, colour, fade)
	var client: Dictionary = record.get("client", {})
	if not client.is_empty():
		var struck: bool = not str(client.get("target_id", "")).is_empty()
		var client_colour: Color = colour_client_hit if struck else colour_client_miss
		# Dashed, always: in V2 the lines agree exactly, and the server's colour must
		# show through the gaps or the client's line looks missing.
		_dashed(client.get("origin", Vector3.ZERO), client.get("end", Vector3.ZERO), client_colour, fade)
		if bool(client.get("hit", false)):
			_cross(client.get("end", Vector3.ZERO), 0.09, client_colour, fade)
	var rewind: Dictionary = record.get("rewind", {})
	var moved: Variant = rewind.get("targets")
	if not moved is Array:
		return
	for entry: Variant in moved as Array:
		if not entry is Dictionary:
			continue
		var ghost: Dictionary = entry
		var at: Vector3 = ghost.get("to") if ghost.get("to") is Vector3 else Vector3.ZERO
		var was: Vector3 = ghost.get("from") if ghost.get("from") is Vector3 else at
		var half: Vector3 = ghost.get("half") if ghost.get("half") is Vector3 else Vector3(0.45, 0.9, 0.45)
		var offset: Vector3 = ghost.get("offset") if ghost.get("offset") is Vector3 else Vector3(0.0, half.y, 0.0)
		_box(at + offset, half, colour_rewind, fade)
		# Where the target really was, so the distance the rewind covered is visible.
		_line(was + offset, at + offset, colour_rewind, fade * 0.5)


func _line(from: Variant, to: Variant, colour: Color, fade: float) -> void:
	if not from is Vector3 or not to is Vector3:
		return
	var tinted := Color(colour.r, colour.g, colour.b, fade)
	_mesh.surface_set_color(tinted)
	_mesh.surface_add_vertex(from)
	_mesh.surface_set_color(tinted)
	_mesh.surface_add_vertex(to)


## The dash count is capped, so a line out to `CLIENT_RANGE` costs bounded vertices.
func _dashed(from: Variant, to: Variant, colour: Color, fade: float) -> void:
	if not from is Vector3 or not to is Vector3:
		return
	var start: Vector3 = from
	var finish: Vector3 = to
	var span: float = start.distance_to(finish)
	if span <= DASH_METRES * 2.0:
		_line(start, finish, colour, fade)
		return
	var step: float = maxf(DASH_METRES, span / float(MAX_DASHES))
	var along: Vector3 = (finish - start) / span
	var travelled: float = 0.0
	while travelled < span:
		var head: float = minf(span, travelled + step * 0.5)
		_line(start + along * travelled, start + along * head, colour, fade)
		travelled += step


func _cross(at: Vector3, size: float, colour: Color, fade: float) -> void:
	_line(at - Vector3(size, 0.0, 0.0), at + Vector3(size, 0.0, 0.0), colour, fade)
	_line(at - Vector3(0.0, size, 0.0), at + Vector3(0.0, size, 0.0), colour, fade)
	_line(at - Vector3(0.0, 0.0, size), at + Vector3(0.0, 0.0, size), colour, fade)


func _box(at: Vector3, half: Vector3, colour: Color, fade: float) -> void:
	var corners: Array[Vector3] = []
	for x: int in [-1, 1]:
		for y: int in [-1, 1]:
			for z: int in [-1, 1]:
				corners.append(at + Vector3(half.x * float(x), half.y * float(y), half.z * float(z)))
	# Corner index bits: x = 4, y = 2, z = 1. An edge joins two that differ in one.
	for a: int in 8:
		for bit: int in [1, 2, 4]:
			var b: int = a | bit
			if b != a:
				_line(corners[a], corners[b], colour, fade)
