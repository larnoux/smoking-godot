# SPDX-License-Identifier: GPL-2.0-or-later
# Source-informed target/trigger/reset orchestration: SG 1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# g_trigger.c and g_mover.c. Copyright 1999-2005 Id Software; 2000-2003 Iron Claw;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; without warranty.
extends RefCounted

const Rules = preload("res://scripts/domain/maps/map_entity_rules.gd")

## multi_trigger's only spawnflag reading (g_trigger.c:52-61). Every other bit is ignored,
## which is why dm_lago's `spawnflags 152` (8|16|128) restricts nobody.
const TRIGGER_RED: int = 1
const TRIGGER_BLUE: int = 2
## The server frame, against which SP_trigger_multiple clamps `random` (g_local.h,
## g_trigger.c:95).
const FRAMETIME_MS: int = 100
## Before a broken breakable may come back, in simulation milliseconds.
const RESPAWN_DELAY_MS: int = 45000
## Classes this world runs rather than merely records; the validator's report counts these.
const LIVE_KINDS: Array[String] = [
	"func_door", "func_door_rotating", "func_breakable", "trigger_multiple",
	"trigger_hurt", "func_button", "target_relay", "target_delay",
	"func_rotating", "func_bobbing", "func_pendulum",
]
## Classes the port does not run, and why; each instance gets a `declined` line.
const DECLINED_KINDS := {
	"target_print":
		"no centre-print surface in this port's HUD; 1 entity (br_train)",
	"target_location":
		"names a region for the `where am I` chat macro, and there is no chat; 1 entity (br_durango)",
	"misc_portal_surface":
		"a camera portal: a renderer question, handed to S6; 2 entities (the hangemhighs)",
	"item_botroam":
		"a bot navigation hint, handed to S3; 1 entity (dm_lake)",
	"target_give":
		"runs a targeted item's touch function on the activator, so it waits on S4 item E (map pickups); 3 entities (dm_lago)",
}
## A button is targetable because two (the hangemhighs') carry a `targetname`.
const TARGETABLE_MOVERS: Array[String] = ["func_door", "func_door_rotating", "func_button"]

var rules := Rules.new()
var states: Dictionary = {}
## The only entities that move every tick (rotating, bobbing, pendulum).
var periodic_ids: Array[String] = []
var targets: Dictionary = {}
var teams: Dictionary = {}
var elapsed_ms := 0
var trigger_ready: Dictionary = {}
## `self->timestamp` per trigger_hurt: the gate is the trigger's, not the victim's, so one
## trigger hurts one toucher per re-arm however many stand in it.
var hurt_ready: Dictionary = {}
var broken_since: Dictionary = {}
## The same `respawned` kind the 45 s respawn raises, so every copy of the map learns the
## breakable is whole and the door back. Replaced at each call.
var last_round_reset_events: Array[Dictionary] = []
var last_activators: Dictionary = {}
## `{due_ms, entity_id, target, actor}`, at most one per entity: `Use_Target_Delay`
## (g_target.c:113-117) overwrites the entity's single `nextthink`.
var _delays: Array[Dictionary] = []
## A class this port ought to run here and does not. Must stay empty.
var unsupported: Array[String] = []
## Unlike `unsupported`, a `declined` line is a decision: out of the port, or waiting on
## named work.
var declined: Array[String] = []
## Re-seeded by `reset`, so a replay re-triggers on the same ticks: the original draws from
## the server's rand() and a copy of the map never re-rolls one.
var _random := RandomNumberGenerator.new()
const RANDOM_SEED: int = 7007

func _init() -> void:
	_random.seed = RANDOM_SEED


func register_entity(id: String, fields: Dictionary, bounds: AABB, material_hint: String = "unknown") -> RefCounted:
	var state: RefCounted = rules.create_state(id, fields, bounds, material_hint)
	states[id] = state
	if state.status == Rules.STATUS_PERIODIC:
		periodic_ids.append(id)
	var targetname := str(fields.get("targetname", "")).to_lower()
	if not targetname.is_empty():
		if not targets.has(targetname): targets[targetname] = []
		targets[targetname].append(id)
	var team := str(fields.get("team", ""))
	if not team.is_empty() and state.kind in ["func_door", "func_door_rotating"]:
		if not teams.has(team): teams[team] = []
		teams[team].append(id)
	if DECLINED_KINDS.has(state.kind):
		declined.append("%s: %s - %s" % [id, state.kind, str(DECLINED_KINDS[state.kind])])
	return state

func finish_registration() -> void:
	# MatchTeam starts each member together while retaining its own trajectory.
	pass

func activate(id: String, actor_source: Vector3, triggered: bool = false) -> Array[Dictionary]:
	if not states.has(id): return []
	var state: RefCounted = states[id]
	if state.kind == "trigger_multiple": return touch_trigger(id, actor_source)
	var group: Array = [id]
	var team := str(state.source_fields.get("team", ""))
	if teams.has(team): group = teams[team]
	var events: Array[Dictionary] = []
	for member: String in group:
		last_activators[member] = actor_source
		events.append_array(rules.activate(states[member], actor_source, triggered))
	return _dispatch(events, actor_source)

## `multi_trigger` (g_trigger.c:46-76). `actor_team` is `sess.sessionTeam`: "red", "blue",
## or "" for TEAM_FREE, for whom a team-restricted trigger never fires, as in the source.
## The re-arm is truncated to an int as the C does; `random >= wait` is first clamped to
## `wait - FRAMETIME` (:89-103), so a positive `wait` never gives a negative delay.
func touch_trigger(id: String, actor_source: Vector3, actor_team: String = "") -> Array[Dictionary]:
	if not states.has(id): return []
	var fields: Dictionary = states[id].source_fields
	# `if (ent->nextthink) return;` comes before the team test, so a refused toucher
	# consumes nothing and the next one is answered on the same tick.
	if elapsed_ms < int(trigger_ready.get(id, 0)): return []
	var flags := int(fields.get("spawnflags", 0))
	if (flags & TRIGGER_RED) != 0 and actor_team != "red": return []
	if (flags & TRIGGER_BLUE) != 0 and actor_team != "blue": return []
	var wait := float(fields.get("wait", 0.5))
	if wait > 0.0:
		var variance := float(fields.get("random", 0.0))
		if variance >= wait:
			variance = wait - float(FRAMETIME_MS) / 1000.0
		trigger_ready[id] = int(float(elapsed_ms) + (wait + variance * _crandom()) * 1000.0)
	else:
		# `wait <= 0` frees the entity a frame later, so it fires exactly once.
		trigger_ready[id] = 9223372036854775807
	return _dispatch([{"kind": "targets", "entity_id": id, "target": str(fields.get("target", "")), "cause": "touch"}], actor_source)


## `hurt_touch` (g_trigger.c:415-441): `{}` while re-arming or inactive. Only the match
## session owns health, so the host applies the damage (`map_entity_host.step_match`).
## `silent` is reported; nothing here plays the electro sound. `no_protection` changes
## nothing, as the port's armour absorbs shot damage only.
func touch_hurt(id: String) -> Dictionary:
	if not states.has(id): return {}
	var state: RefCounted = states[id]
	if state.kind != "trigger_hurt" or state.status != "active": return {}
	if elapsed_ms < int(hurt_ready.get(id, 0)): return {}
	hurt_ready[id] = elapsed_ms + state.wait_ms
	return {
		"entity_id": id,
		"damage": state.hurt_damage,
		"silent": state.hurt_silent,
		"no_protection": state.hurt_no_protection,
	}


func live_kinds() -> Array[String]:
	return LIVE_KINDS.duplicate()


## `Use_Target_Delay` (g_target.c:113-117): a second use before the first fires moves the
## time rather than adding a second firing.
func _schedule_delay(id: String, state: RefCounted, actor_source: Vector3) -> void:
	var variance := float(state.source_fields.get("random", 0.0))
	var due := int(float(elapsed_ms) + float(state.wait_ms) + variance * _crandom() * 1000.0)
	for index in range(_delays.size()):
		if str(_delays[index].entity_id) == id:
			_delays.remove_at(index)
			break
	_delays.append({
		"due_ms": due,
		"entity_id": id,
		"target": str(state.source_fields.get("target", "")),
		"actor": actor_source,
	})


## The source's `crandom()`: `2.0 * (random() - 0.5)`, uniform on [-1, 1].
func _crandom() -> float:
	return _random.randf_range(-1.0, 1.0)

## Whether `step(delta_ms, ...)` now would read this entity's `safe_respawn` answer, which
## costs a host a question to every living actor. Read-only.
func respawn_due(id: String, delta_ms: int) -> bool:
	var state: RefCounted = states.get(id)
	if state == null or not state.broken or not broken_since.has(id):
		return false
	return elapsed_ms + maxi(0, delta_ms) - int(broken_since[id]) >= RESPAWN_DELAY_MS

func step(delta_ms: int, blocked: Dictionary = {}, safe_respawn: Dictionary = {}) -> Array[Dictionary]:
	elapsed_ms += maxi(0, delta_ms)
	var events: Array[Dictionary] = []
	# `Think_Target_Delay` runs before the movers this frame, as G_RunFrame runs every
	# think before it runs the entities' physics.
	if not _delays.is_empty():
		var due: Array[Dictionary] = []
		var waiting: Array[Dictionary] = []
		for entry: Dictionary in _delays:
			if elapsed_ms >= int(entry.due_ms):
				due.append(entry)
			else:
				waiting.append(entry)
		_delays = waiting
		for entry: Dictionary in due:
			events.append_array(_dispatch(
				[{"kind": "targets", "entity_id": str(entry.entity_id), "target": str(entry.target), "cause": "delay"}],
				entry.actor as Vector3))
	# A blocked leaf blocks/reverses the whole authored door team.
	var team_blocked := blocked.duplicate()
	if not blocked.is_empty():
		for group: Array in teams.values():
			if group.any(func(id): return bool(blocked.get(id, false))):
				for id: String in group: team_blocked[id] = true
	# Skips `rules.advance` for entities it would leave untouched, which are most of them
	# on most ticks. The condition must stay exactly the set `advance` can act on: a
	# travelling mover, or one at either end with its return timer armed. The walk keeps
	# registration order and re-reads each status, so a door a door targets moves this tick.
	var advancing: bool = delta_ms > 0
	for id: String in states:
		var state: RefCounted = states[id]
		var status: String = state.status
		var travelling: bool = status == "opening" or status == "closing"
		var returning: bool = (status == "open" or status == "closed") \
			and state.automatic_return and state.wait_remaining_ms >= 0
		if advancing and (travelling or returning):
			var advanced: Array[Dictionary] = rules.advance(state, delta_ms, bool(team_blocked.get(id, false)))
			if not advanced.is_empty():
				events.append_array(_dispatch(advanced, last_activators.get(id, Vector3.ZERO)))
		if state.broken and elapsed_ms - int(broken_since.get(id, elapsed_ms)) >= RESPAWN_DELAY_MS and bool(safe_respawn.get(id, false)):
			rules.reset(state)
			broken_since.erase(id)
			events.append({"kind": "respawned", "entity_id": id})
	if not periodic_ids.is_empty():
		_step_periodic(delta_ms, blocked, events)
	return events


## For the host to ask who is in the way before `step` moves the mover. Read-only.
func periodic_motion(id: String, delta_ms: int) -> Dictionary:
	return rules.periodic_pose(states[id], elapsed_ms + maxi(0, delta_ms))


## G_RunMover for every periodic mover. `elapsed_ms` runs across rounds, not across a restart.
## The original's client reads a shifted trTime from every snapshot; here a reliable event says
## so, at most every FRAMETIME_MS however a wedged player flickers it. The record carries the
## trajectory, so nothing is lost by the wait.
func _step_periodic(delta_ms: int, blocked: Dictionary, events: Array[Dictionary]) -> void:
	for id: String in periodic_ids:
		var state: RefCounted = states[id]
		rules.advance_periodic(state, elapsed_ms, delta_ms, bool(blocked.get(id, false)))
		var unsaid: bool = state.mover_held != state.mover_published_held \
			or (not state.mover_held and state.mover_time_ms != state.mover_published_time_ms)
		if unsaid and elapsed_ms - int(state.mover_published_at_ms) >= FRAMETIME_MS:
			state.mover_published_held = state.mover_held
			state.mover_published_time_ms = state.mover_time_ms
			state.mover_published_at_ms = elapsed_ms
			events.append({"kind": "mover_changed", "entity_id": id})

## `Touch_Button` (g_mover.c:1913-1921) is the whole rule: a client, and the button at
## MOVER_POS1. The one touchable button in the maps is a lever on dm_station.
func touch_button(id: String, actor_source: Vector3) -> Array[Dictionary]:
	if not states.has(id): return []
	var state: RefCounted = states[id]
	if state.kind != "func_button" or state.shootable: return []
	return activate(id, actor_source)


func damage(id: String, amount: float, weapon_class: String, actor_source: Vector3) -> Array[Dictionary]:
	if not states.has(id): return []
	# G_Damage uses an ET_MOVER at MOVER_POS1 instead of hurting it (g_combat.c:1594-1599);
	# a door without `health` is not `takedamage` at all (:1568), and none here has one.
	if states[id].kind == "func_button":
		return activate(id, actor_source) if states[id].shootable and amount > 0.0 else []
	var events: Array[Dictionary] = rules.damage(states[id], amount, weapon_class)
	for event: Dictionary in events:
		if event.kind == "broken": broken_since[id] = elapsed_ms
	return _dispatch(events, actor_source)

func remington_hit(id: String, distance_source: float, actor_source: Vector3, base_damage: float = 23.0) -> Array[Dictionary]:
	# WP_REM58 / Modify_BulletDamage without the torso multiplier: a brush entity. A bullet
	# through a wall brings the base BG_ShootThruWall left it, not the muzzle value.
	var amount := maxf(0.0, base_damage)
	if distance_source > 600.0: amount = maxf(0.0, amount - 2.0 * sqrt(distance_source / 600.0))
	return damage(id, amount, "weapon_remington58", actor_source)

func reset() -> void:
	elapsed_ms = 0
	_random.seed = RANDOM_SEED
	trigger_ready.clear()
	hurt_ready.clear()
	_delays.clear()
	broken_since.clear()
	last_activators.clear()
	for state: RefCounted in states.values(): rules.reset(state)

## A round boundary, `ClearItems` (`g_main.c:2089-2163`): narrower than `reset`. The clock
## runs on, `rand()` is not reseeded, pending `target_delay`s survive (no `ClearItems`
## branch), and an intact but damaged breakable keeps its damage. Returns how many acted on.
func round_reset() -> int:
	last_round_reset_events = []
	for state: RefCounted in states.values():
		if rules.round_reset(state):
			broken_since.erase(state.id)
			last_round_reset_events.append({"kind": "respawned", "entity_id": str(state.id), "cause": "round_reset"})
	return last_round_reset_events.size()


func _dispatch(events: Array[Dictionary], actor_source: Vector3) -> Array[Dictionary]:
	var result: Array[Dictionary] = events.duplicate()
	# Bounded, and each recipient visited once per batch, so a target loop terminates.
	var visited := {}
	var cursor := 0
	while cursor < result.size() and cursor < 256:
		var event: Dictionary = result[cursor]
		cursor += 1
		if str(event.get("kind", "")) != "targets": continue
		for id: String in targets.get(str(event.get("target", "")).to_lower(), []):
			if visited.has(id): continue
			visited[id] = true
			last_activators[id] = actor_source
			var state: RefCounted = states[id]
			if state.kind in TARGETABLE_MOVERS:
				var team := str(state.source_fields.get("team", ""))
				for member: String in teams.get(team, [id]):
					if member != id and visited.has(member): continue
					visited[member] = true
					last_activators[member] = actor_source
					result.append_array(rules.activate(states[member], actor_source, true))
			elif state.kind == "target_delay":
				_schedule_delay(id, state, actor_source)
			elif state.kind == "target_relay":
				result.append({"kind": "targets", "entity_id": id, "target": str(state.source_fields.get("target", "")), "cause": "relay"})
	return result
