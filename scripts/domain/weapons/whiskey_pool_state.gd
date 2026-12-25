# SPDX-License-Identifier: GPL-2.0-or-later
# SG v1.1 g_missile.c WhiskeyThink/WhiskeyBurn/SetWhiskeyPool; GPL2 or later.
# Id Software1999-2005; Iron Claw Interactive2000-2003; Smokin' Guns2005-2012.
# WITHOUT ANY WARRANTY.
extends RefCounted
const Pattern = preload("res://scripts/domain/weapons/whiskey_pattern.gd")
var pools: Array[Dictionary] = []
var _damage_cooldowns: Dictionary = {}
var _spread_clock := 0
var _next_id := 0
## 100 ms WhiskeyThink ticks the last `step_many` ran. A caller runs a burning pool's
## other think work on them (the dynamite it sets off, g_missile.c:410-413).
var think_ticks := 0


## WhiskeyDie (g_missile.c:421-434): only MOD_DYNAMITE damage lights an unlit pool;
## other damage only restores health. Answers whether the pool caught fire.
func ignite(id: int) -> bool:
	for pool: Dictionary in pools:
		if int(pool.id) == id and not bool(pool.lit):
			pool.lit = true
			pool.remaining_ms = Pattern.pool_lifetime_ms(true)
			return true
	return false


func burning_pools() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for pool: Dictionary in pools:
		if bool(pool.lit):
			result.append(pool)
	return result
func add_pool(position_legacy: Vector3, lit: bool, owner_id: String = "") -> int:
	_next_id += 1
	pools.append({"id": _next_id, "position": position_legacy, "lit": lit, "remaining_ms": Pattern.pool_lifetime_ms(lit), "owner_id": owner_id})
	return _next_id
func step(elapsed_ms: int, target_min: Vector3, target_max: Vector3, damage_draw: int) -> Array[Dictionary]:
	return step_many(elapsed_ms, [{"id": "legacy", "bounds_min": target_min, "bounds_max": target_max}], {"legacy": damage_draw})


func step_many(elapsed_ms: int, targets: Array[Dictionary], damage_draws: Dictionary = {}) -> Array[Dictionary]:
	var events: Array[Dictionary] = []
	var elapsed := maxi(0, elapsed_ms)
	for target_id: String in _damage_cooldowns.keys():
		_damage_cooldowns[target_id] = maxi(0, int(_damage_cooldowns[target_id]) - elapsed)
	_spread_clock += elapsed
	think_ticks = 0
	for index: int in range(pools.size() - 1, -1, -1):
		pools[index].remaining_ms -= elapsed
		if int(pools[index].remaining_ms) <= 0:
			events.append({"kind": "expired", "id": pools[index].id})
			pools.remove_at(index)
	if _spread_clock >= 100:
		think_ticks = _spread_clock / 100
		_spread_clock %= 100
		for burning: Dictionary in pools:
			if not bool(burning.lit):
				continue
			for other: Dictionary in pools:
				if not bool(other.lit) and _overlap(other.position, burning.position - Vector3.ONE * 30.0, burning.position + Vector3.ONE * 30.0):
					other.lit = true
					other.remaining_ms = Pattern.pool_lifetime_ms(true)
					events.append({"kind": "ignited", "id": other.id})
	for target: Dictionary in targets:
		var target_id: String = str(target.get("id", ""))
		if target_id.is_empty() or int(_damage_cooldowns.get(target_id, 0)) > 0:
			continue
		var target_min: Vector3 = target.get("bounds_min", Vector3.ZERO)
		var target_max: Vector3 = target.get("bounds_max", Vector3.ZERO)
		for pool: Dictionary in pools:
			if bool(pool.lit) and _overlap(pool.position, target_min, target_max):
				_damage_cooldowns[target_id] = 200 # Source FRAMETIME*2, actor-wide across flames.
				events.append({"kind": "burn", "id": pool.id, "pool_id": pool.id, "owner_id": str(pool.get("owner_id", "")), "target_id": target_id, "damage": Pattern.burn_damage(int(damage_draws.get(target_id, 0)))})
				break
	return events
func _overlap(center: Vector3, minimum: Vector3, maximum: Vector3) -> bool:
	var radius := Vector3.ONE * 30.0
	return center.x + radius.x >= minimum.x and center.x - radius.x <= maximum.x and center.y + radius.y >= minimum.y and center.y - radius.y <= maximum.y and center.z + radius.z >= minimum.z and center.z - radius.z <= maximum.z
