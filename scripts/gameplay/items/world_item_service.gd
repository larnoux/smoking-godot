# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived orchestration: Smokin' Guns v1.1,
# 633725a6276cf2ab1be878d37fde0c953e79668a; code/game/g_cmds.c Cmd_DropWeapon_f
# (2419-2466), g_items.c Touch_Item (677-735) and G_RunItem (1310-1378),
# g_active.c ClientThink's touch pass (258-424).
# Copyright (C) 1999-2005 Id Software, Inc.
# Copyright (C) 2000-2003 Iron Claw Interactive.
# Copyright (C) 2005-2012 Smokin' Guns.
# GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## World items of a match: drops, the touch pass, the item clock and the flights' world trace.

const Rules = preload("res://scripts/domain/items/inventory_item_rules.gd")
const Registry = preload("res://scripts/domain/items/world_item_registry.gd")
const ItemFlight = preload("res://scripts/domain/items/item_flight.gd")
const Catalogue = preload("res://scripts/domain/items/item_catalogue.gd")
const SourceSpace = preload("res://scripts/adapters/combat/source_space.gd")
const MovementSettings = preload("res://scripts/domain/movement/movement_settings.gd")
const MapItemRules = preload("res://scripts/domain/maps/map_item_rules.gd")
const ItemWorldAccess = preload("res://scripts/gameplay/contracts/item_world_access.gd")
const CollisionLayers = preload("res://scripts/domain/combat/collision_layers.gd")

const WORLD_SOLID_MASK: int = CollisionLayers.WORLD_MASK

## `BG_FindItemForWeapon(WP_KNIFE)`, g_missile.c:787.
const KNIFE_ITEM_CLASS: String = "weapon_knife"

const SHOT_MASK: int = CollisionLayers.SHOT_MASK
const BODY_MASK: int = SHOT_MASK & ~WORLD_SOLID_MASK

## Legacy units: the source's trace stops 1/8 unit short of a face.
const SIGHT_SLACK: float = 0.01

## Legacy units; wider than `BG_PlayerTouchesItem`'s 94-unit box.
const TOUCH_COLUMN_X: float = 128.0

var _world: ItemWorldAccess
## Null in a match without one: then nothing is dropped, taken or tossed.
var _economy: RefCounted
var _projectiles: Object
var _now_ms: Callable
var _trace_request: Dictionary = {
	"from": Vector3.ZERO, "to": Vector3.ZERO, "mask": 0, "hit_from_inside": false, "exclude_actor": "",
	"shot": false,
}
var registry := Registry.new()
var _thrown_trace: Callable
var _support: Callable
## Legacy units/s², DEFAULT_GRAVITY (bg_public.h:41); handed in before each `reset_match`.
var trajectory_gravity: float = MovementSettings.TRAJECTORY_GRAVITY:
	set(value):
		trajectory_gravity = value
		registry.trajectory_gravity = value
var rng := RandomNumberGenerator.new()
var map_item_drops: Array[Dictionary] = []
## Read at every restart, as `G_SpawnGEntityFromSpawnVars` asks `g_gametype`.
var gametype: int = MapItemRules.GT_FFA

var _map_rows: Dictionary = {}


func _init(world: ItemWorldAccess, economy: RefCounted, projectiles: Object, now_ms: Callable) -> void:
	_world = world
	_economy = economy
	_projectiles = projectiles
	_now_ms = now_ms
	_thrown_trace = _trace.bind(true)
	_support = Callable(self, &"_supported")


func reset_match(seed_value: int) -> void:
	registry.restart()
	rng.seed = seed_value
	_place_map_items()


## The item half of `ClearItems` (g_main.c:2088-2163). Ids and the RNG stream carry on: a round is not a match.
func round_reset() -> void:
	for record: Dictionary in registry.all():
		var item_id := int(record.item_id)
		if str(record.origin_kind) == Registry.ORIGIN_MAP:
			registry.respawn_now(item_id)
		else:
			registry.remove(item_id, "cleared")


## g_spawn.c `G_SpawnEntitiesFromString`: resting, outside the dropped-item cap.
func _place_map_items() -> void:
	_map_rows.clear()
	if map_item_drops.is_empty():
		return
	var now_ms: int = int(_now_ms.call())
	for placement: Dictionary in MapItemRules.placements(map_item_drops, gametype):
		var item := {"class": str(placement.item_class), "count": int(placement.count)}
		var launch := {"origin": placement.origin_source as Vector3, "velocity": Vector3.ZERO}
		var record: Dictionary = registry.spawn(item, launch, now_ms, Registry.ORIGIN_MAP)
		if record.is_empty():
			continue
		_map_rows[int(record.item_id)] = placement.fields as Dictionary


func map_row(item_id: int) -> Dictionary:
	return _map_rows.get(item_id, {}) as Dictionary


func drop_selected(id: String) -> Dictionary:
	if _economy == null:
		return {"accepted": false, "reason": "sandbox", "item_id": 0}
	if id.is_empty():
		return {"accepted": false, "reason": "unknown_participant", "item_id": 0}
	var seat: Dictionary = _world.actor_facts(id)
	if seat.is_empty() or bool(seat.vacant):
		return {"accepted": false, "reason": "unknown_participant", "item_id": 0}
	var before: Dictionary = _economy.snapshot(id)
	if before.is_empty():
		return {"accepted": false, "reason": "unknown_participant", "item_id": 0}
	var planned: Dictionary = Rules.plan_drop(before, _drop_context(id))
	if not planned.accepted:
		return {"accepted": false, "reason": str(planned.reason), "item_id": 0}
	var applied: Dictionary = _economy.apply_inventory(id, before, planned.after)
	if not applied.accepted:
		return {"accepted": false, "reason": str(applied.reason), "item_id": 0}
	var item: Dictionary = planned.effects.item
	var record := _launch_drop(id, item)
	return {
		"accepted": true, "reason": "", "item_id": int(record.get("item_id", 0)),
		"item_class": str(item.get("class", "")), "effects": planned.effects,
	}


func _drop_context(id: String) -> Dictionary:
	var blocked: String = str(_world.pickup_context(id).switch_block)
	return {
		"firing": blocked == "firing",
		"reloading": blocked == "reloading",
		# Never set: Duel's no-drop rule is not passed in here.
		"no_drop_mode": false,
	}


## G_dropWeapon. Every caller is G_ThrowWeapon (g_sg_utils.c:209): the item is thrown and passes clip brushes.
func _launch_drop(id: String, item: Dictionary) -> Dictionary:
	var body: Dictionary = _world.actor_facts(id)
	var launch: Dictionary = ItemFlight.drop_launch(SourceSpace.actor_origin(body.origin), SourceSpace.yaw(body.yaw))
	return registry.spawn(item, launch, int(_now_ms.call()), Registry.ORIGIN_DROPPED, id, true)


## Called after the movement pass, as g_active.c runs pickups right after each Pmove.
func step(elapsed_ms: int) -> void:
	registry.step(int(_now_ms.call()), elapsed_ms, _trace, _thrown_trace, _support)
	_run_pickups()
	_take_stuck_knives()


## g_items.c:695: whoever the roster reaches first wins a contested item.
func _run_pickups() -> void:
	if _economy == null or registry.size() == 0:
		return
	var items: Array[Dictionary] = registry.list()
	FrameProfiler.gauge(&"world items", float(items.size()))
	var columns: Dictionary = touch_columns(items)
	for id: String in _world.actor_ids():
		var facts: Dictionary = _world.actor_facts(id)
		if bool(facts.get("vacant", false)) or not bool(facts.get("alive", false)):
			continue
		if not bool(facts.has_body):
			continue
		var origin := SourceSpace.actor_origin(facts.origin)
		for index: int in touch_candidates(columns, origin):
			var record: Dictionary = items[index]
			var item_id := int(record.item_id)
			# A taken map item is hidden, not removed: without both checks a second player is paid too.
			if not registry.has(item_id) or registry.is_hidden(item_id):
				continue
			var item_origin: Vector3 = record.origin
			if not Rules.player_touches_item(origin, item_origin):
				continue
			if _bag_out_of_sight(id, origin, item_origin, str(record.item_class)):
				continue
			_try_pickup(id, item_id, record)


## g_active.c:316-333: the moneybag alone needs a clear horizontal MASK_SHOT trace at its height.
func _bag_out_of_sight(actor_id: String, player_origin: Vector3, item_origin: Vector3, item_class: String) -> bool:
	if Catalogue.kind(item_class) != "money":
		return false
	var muzzle := Vector3(player_origin.x, player_origin.y, item_origin.z)
	var from: Vector3 = SourceSpace.godot_point(muzzle)
	var to: Vector3 = SourceSpace.godot_point(item_origin)
	if from.is_equal_approx(to):
		return false
	_trace_request["from"] = from
	_trace_request["to"] = to
	_trace_request["mask"] = SHOT_MASK
	_trace_request["hit_from_inside"] = true
	_trace_request["exclude_actor"] = actor_id
	_trace_request["shot"] = true
	FrameProfiler.count(&"space queries")
	var hit: Dictionary = _world.trace(_trace_request)
	if hit.is_empty():
		return false
	var hit_position: Vector3 = hit.position
	return from.distance_to(to) - from.distance_to(hit_position) > SIGHT_SLACK / SourceSpace.UNITS_PER_METRE


## Plain arrays: a PackedInt32Array read out of a Dictionary is a copy, so appends would vanish.
static func touch_columns(records: Array[Dictionary]) -> Dictionary:
	var columns: Dictionary = {}
	for index: int in records.size():
		var key: int = int(floor(float((records[index] as Dictionary).origin.x) / TOUCH_COLUMN_X))
		if columns.has(key):
			(columns[key] as Array).append(index)
		else:
			columns[key] = [index]
	return columns


## A superset of `player_touches_item`, in the records' order, which decides which item the player takes.
static func touch_candidates(columns: Dictionary, origin: Vector3) -> Array:
	# The box is asymmetric in x.
	var first: int = int(floor((origin.x - Rules.TOUCH_MAX_X) / TOUCH_COLUMN_X))
	var last: int = int(floor((origin.x - Rules.TOUCH_MIN_X) / TOUCH_COLUMN_X))
	if first == last:
		return columns.get(first, []) as Array
	var near: Array = []
	for key: int in range(first, last + 1):
		if columns.has(key):
			near.append_array(columns[key] as Array)
	near.sort()
	return near


func _try_pickup(id: String, item_id: int, record: Dictionary) -> void:
	var before: Dictionary = _economy.snapshot(id)
	if before.is_empty():
		return
	var item := {"class": str(record.item_class), "count": int(record.count)}
	var taken: Dictionary = Rules.grab(before, item, _grab_context(id))
	if not taken.accepted:
		return
	var applied: Dictionary = _economy.apply_inventory(id, before, taken.after)
	if not applied.accepted:
		return
	if str(record.origin_kind) == Registry.ORIGIN_MAP:
		_hide_until_respawn(item_id)
	else:
		registry.remove(item_id, "picked")
	_world.publish({
		"kind": "item_pickup", "actor_id": id, "item_id": item_id,
		"item_class": str(record.item_class), "count": int(record.count),
		"position": SourceSpace.godot_point(record.origin),
	})


## What `BG_CanItemBeGrabbed` and `Touch_Item` know beyond the inventory (bg_misc.c:2464-2478, g_items.c:118-146).
## The side is `PERS_ROBBER`'s round-start snapshot (g_main.c:2304-2307).
func _grab_context(id: String) -> Dictionary:
	var context := {"gametype": gametype}
	if _economy != null:
		context["maximum_money"] = int(_economy.rules.maximum_money)
	if gametype != MapItemRules.GT_BR:
		return context
	var facts: Dictionary = _world.pickup_context(id)
	if bool(facts.has_session_team):
		context["session_team"] = int(facts.session_team)
	if bool(facts.has_robber_side):
		context["robber_side"] = int(facts.robber_side)
	return context


func _take_stuck_knives() -> void:
	if _economy == null or not is_instance_valid(_projectiles):
		return
	var knives: Array[Dictionary] = _projectiles.knife_items()
	if knives.is_empty():
		return
	var taken_ids: Dictionary = {}
	for id: String in _world.actor_ids():
		var facts: Dictionary = _world.actor_facts(id)
		if bool(facts.get("vacant", false)) or not bool(facts.get("alive", false)):
			continue
		if not bool(facts.has_body):
			continue
		var origin := SourceSpace.actor_origin(facts.origin)
		for row: Dictionary in knives:
			var missile_id: String = str(row.missile_id)
			if taken_ids.has(missile_id):
				continue
			var position: Vector3 = row.position
			if not Rules.player_touches_item(origin, SourceSpace.point(position)):
				continue
			if not _take_knife(id, missile_id, position):
				continue
			taken_ids[missile_id] = true


func _take_knife(id: String, missile_id: String, position: Vector3) -> bool:
	var before: Dictionary = _economy.snapshot(id)
	if before.is_empty():
		return false
	# The missile carries no count: one knife (Pickup_Weapon g_items.c:326-337; bg_misc.c:1889).
	var item := {"class": KNIFE_ITEM_CLASS, "count": Catalogue.COUNT_MEANS_DEFAULT}
	var taken: Dictionary = Rules.grab(before, item)
	if not taken.accepted:
		return false
	var granted: int = int((taken.get("effects", {}) as Dictionary).get("granted_quantity", 0))
	if granted <= 0:
		return false
	if not bool(_economy.apply_inventory(id, before, taken.after).get("accepted", false)):
		return false
	if not bool(_projectiles.remove_missile(missile_id)):
		return false
	_world.publish({
		"kind": "item_pickup", "actor_id": id, "missile_id": missile_id,
		"item_class": KNIFE_ITEM_CLASS, "count": granted,
		"position": position,
	})
	return true


func _hide_until_respawn(item_id: int) -> void:
	var fields: Dictionary = map_row(item_id)
	var seconds: int = MapItemRules.respawn_seconds(
		fields, gametype, rng.randi_range(0, MapItemRules.POWERUP_JITTER - 1), rng.randf_range(-1.0, 1.0)
	)
	if seconds == MapItemRules.NEVER:
		registry.hide(item_id, Registry.NO_RESPAWN)
		return
	registry.hide(item_id, int(_now_ms.call()) + seconds * 1000)


## Call before the loadout is torn down: the toss is planned from what the player died holding.
func on_death(id: String) -> void:
	if _economy == null:
		return
	# Lent: nothing between here and its last read asks this port again.
	var body: Dictionary = _world.actor_facts(id)
	if body.is_empty():
		return
	var before: Dictionary = _economy.snapshot(id)
	if before.is_empty():
		return
	var planned: Dictionary = Rules.plan_death_toss(before, {"lit": false})
	if not planned.accepted:
		return
	if not bool(body.has_body):
		return
	var body_origin := SourceSpace.actor_origin(body.origin)
	var body_yaw := SourceSpace.yaw(body.yaw)
	for entry: Dictionary in planned.items:
		# Not thrown: Drop_Item sets FL_DROPPED_ITEM alone (g_items.c:889), so it meets clip brushes.
		var launch: Dictionary = ItemFlight.toss_launch(body_origin, body_yaw, int(entry.fan_step), rng.randf_range(-1.0, 1.0))
		registry.spawn(entry, launch, int(_now_ms.call()), Registry.ORIGIN_TOSSED, id)
	if int(before.equipment.get("armor", 0)) > 0:
		_economy.set_armor(id, 0)
	# The toss zeroes PW_GOLD (g_combat.c:248), or a corpse, never respawned mid-round, stays the carrier.
	if bool(before.equipment.get(Rules.MONEYBAG_KEY, false)):
		_economy.clear_moneybag(id)


## g_cmds.c:2605-2631.
func on_purchase_replaced(id: String, transaction: Dictionary) -> void:
	var effects: Dictionary = transaction.get("effects", {})
	var replaced: Array = effects.get("replaced_instance_ids", [])
	if replaced.is_empty() or not bool(_world.actor_facts(id).get("has_body", false)):
		return
	var before: Dictionary = transaction.get("before", {})
	for instance_id: String in replaced:
		var row := _instance_row(before, instance_id)
		if row.is_empty():
			continue
		var item_class := Catalogue.class_for_weapon(str(row.type))
		if item_class.is_empty():
			continue
		# G_ThrowWeapon: the rounds in it, with no magazine clamp.
		_launch_drop(id, {"class": item_class, "count": Catalogue.count_for(int(row.loaded))})


func _instance_row(snapshot: Dictionary, instance_id: String) -> Dictionary:
	for pistol: Dictionary in snapshot.get("pistols", []):
		if str(pistol.get("instance_id", "")) == instance_id:
			return pistol
	var special: Dictionary = snapshot.get("special", {})
	if str(special.get("instance_id", "")) == instance_id:
		return special
	return {}


func item_list() -> Array[Dictionary]:
	return registry.list()


func take_events() -> Array[Dictionary]:
	return registry.take_events()


## Legacy units. G_RunItem's mask (g_items.c:1334-1337); a thrown one (`shot`) is MASK_SHOT, skipping nobody.
func _trace(from_source: Vector3, to_source: Vector3, shot: bool = false) -> Dictionary:
	var from: Vector3 = SourceSpace.godot_point(from_source)
	var to: Vector3 = SourceSpace.godot_point(to_source)
	if from.is_equal_approx(to):
		return {"fraction": 1.0}
	if shot:
		return _shot_trace(from, to, from_source, to_source)
	return _as_trace(from, to, _ray(from, to, WORLD_SOLID_MASK, false, false))


## G_RunItem's `startsolid` and `allsolid` handling (g_items.c:1346-1350).
func _shot_trace(from: Vector3, to: Vector3, from_source: Vector3, to_source: Vector3) -> Dictionary:
	var first: Dictionary = _ray(from, to, SHOT_MASK, true, true)
	if first.is_empty():
		return {"fraction": 1.0}
	var first_normal: Vector3 = first.normal
	if not first_normal.is_zero_approx():
		return _as_trace(from, to, first)
	var in_body: Dictionary = _ray(from, to, BODY_MASK, true, false)
	var body_normal: Vector3 = Vector3.ONE if in_body.is_empty() else in_body.normal
	if not body_normal.is_zero_approx():
		return _as_trace(from, to, _ray(from, to, SHOT_MASK, false, true))
	var end_inside: Dictionary = _ray(to, from, BODY_MASK, true, false)
	var end_normal: Vector3 = Vector3.ONE if end_inside.is_empty() else end_inside.normal
	if end_normal.is_zero_approx():
		return {"fraction": 0.0, "position": from_source, "normal": Vector3.ZERO}
	var past: Dictionary = _ray(from, to, SHOT_MASK, false, true)
	if past.is_empty():
		return {"fraction": 0.0, "position": to_source, "normal": Vector3.ZERO}
	var answer: Dictionary = _as_trace(from, to, past)
	answer["fraction"] = 0.0
	return answer


## `reach` in legacy units. Deviation: 1.1 floats the item on when the body goes
## (g_mover.c:180-181); this asks `G_KnifeThink`'s test (g_missile.c:30-50) instead.
func _supported(origin_source: Vector3, reach: float, world_only: bool) -> bool:
	var from: Vector3 = SourceSpace.godot_point(origin_source)
	var to: Vector3 = SourceSpace.godot_point(origin_source - ItemFlight.LEGACY_UP * reach)
	if world_only:
		return not _ray(from, to, WORLD_SOLID_MASK, false, true).is_empty()
	return not _ray(from, to, SHOT_MASK, true, true).is_empty()


## The answer is lent: read it before the next ray.
func _ray(from: Vector3, to: Vector3, mask: int, from_inside: bool, shot: bool) -> Dictionary:
	_trace_request["from"] = from
	_trace_request["to"] = to
	_trace_request["mask"] = mask
	_trace_request["hit_from_inside"] = from_inside
	_trace_request["exclude_actor"] = ""
	_trace_request["shot"] = shot
	FrameProfiler.count(&"space queries")
	return _world.trace(_trace_request)


func _as_trace(from: Vector3, to: Vector3, hit: Dictionary) -> Dictionary:
	if hit.is_empty():
		return {"fraction": 1.0}
	var hit_position: Vector3 = hit.position
	var hit_normal: Vector3 = hit.normal
	var length := from.distance_to(to)
	var fraction := 0.0 if is_zero_approx(length) else clampf(from.distance_to(hit_position) / length, 0.0, 1.0)
	return {
		"fraction": fraction,
		"position": SourceSpace.point(hit_position),
		"normal": SourceSpace.vector(hit_normal).normalized(),
	}
