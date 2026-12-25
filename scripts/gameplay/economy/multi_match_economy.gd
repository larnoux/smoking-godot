# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Wallet/equipment orchestration; physical inventories belong exclusively to participants.
const Rules = preload("res://scripts/domain/loadouts/deathmatch_economy.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const DuelSchedule = preload("res://scripts/domain/modes/duel_schedule.gd")
const TeamDeathmatchRules = preload("res://scripts/domain/modes/team_deathmatch_rules.gd")
const RoundSettlement = preload("res://scripts/domain/modes/round_settlement.gd")
const InventoryItemRules = preload("res://scripts/domain/items/inventory_item_rules.gd")
const InventoryAccess = preload("res://scripts/gameplay/contracts/inventory_access.gd")
## All this is given of the match. Its facts dictionaries are lent for one read.
var _access: InventoryAccess
var rules := Rules.new()
var accounts: Dictionary = {}
## `g_moneyRespawn` (`g_main.c:255`): whether a teamkill's 14 goes to the victim or is destroyed.
var money_respawn: int = TeamDeathmatchRules.DEFAULT_MONEY_RESPAWN
var _teamkill_rules := TeamDeathmatchRules.new()
## Whether `purchase` may return a refusal already planned for this exact snapshot and item.
## Off only as the reference the memory is checked against.
var remember_refusals: bool = true
var refusals_reused: int = 0
## Per account: the snapshot refused against, and its refusals by item. Valid because
## `plan_purchase` depends only on the snapshot, the item and the rules' configuration.
var _refusal_before: Dictionary = {}
var _refusals: Dictionary = {}

func _init(access: InventoryAccess) -> void:
	_access = access

## The mode is asked, never assumed, and the planner is handed facts, not a gametype:
## Duel's from `g_client.c:2226-2323`, the round modes' from `:2157-2290`.
func _sync_spawn_policy() -> void:
	var gametype: int = int(_access.mode_facts("").gametype)
	var duel: bool = gametype == Gametype.GT_DUEL
	var round_mode: bool = gametype == Gametype.GT_RTP or gametype == Gametype.GT_BR
	rules.configure_spawn({
		"respawn_money_floor": Rules.FLOOR_FLAT if duel else Rules.FLOOR_RESPAWN_FORMULA,
		"flat_money_floor": DuelSchedule.DU_MIN_MONEY if duel else 0,
		"respawn_money_deduction": RoundSettlement.ROUND_LOSE_MONEY if round_mode else 0,
		"spawn_draws": duel,
		"spawn_keeps_kit": RoundSettlement.keeps_loadout(gametype, false),
		"spawn_fills_ammunition": duel,
	})
	# Duel sells pistols and ammunition only (`g_cmds.c:2593-2598`); a belt there would let
	# Duel's kept-kit `ammo[clip] = maxAmmo` push a doubled reserve back down.
	rules.configure_purchase({
		"weapons_limited_to_pistols": duel,
		"non_weapons_refused": duel,
	})
	_forget_refusals()

func reset_match() -> void:
	_sync_spawn_policy()
	accounts.clear()
	_forget_refusals()
	for id: String in _access.mode_facts("").participant_ids:
		reset_account(id)

## A player joining a match in progress gets a new-match wallet and kit; nobody else's is touched.
func reset_account(id: String) -> void:
	_sync_spawn_policy()
	_forget_refusals()
	# LoadoutState rejects a rewind of its instance serial, so a new match continues the count.
	var serial: int = int(_access.loadout_for(id).next_instance_serial())
	_apply_initial(id, rules.new_match(rules.empty_snapshot(Rules.PROFILE_ECONOMY, serial)).after)

func snapshot(id: String = "") -> Dictionary:
	if id.is_empty(): id = _access.mode_facts("").default_id
	if not accounts.has(id): return {}
	var result: Dictionary = _access.loadout_for(id).export_economy_inventory()
	result.merge({"profile": Rules.PROFILE_ECONOMY, "alive": bool(_access.actor_facts(id).get("alive", false)), "spectator": false, "money": accounts[id].money, "equipment": accounts[id].equipment.duplicate(true), "unavailable_items": {}}, true)
	return result

func purchase(item: String, id: String = "") -> Dictionary:
	# `mode` is lent until the next `mode_facts`; the only one before its last read is
	# `snapshot`'s for an empty id, which has no account and returns first.
	var mode: Dictionary = _access.mode_facts(id)
	if id.is_empty(): id = mode.default_id
	var before := snapshot(id)
	if before.is_empty(): return _reject(before, "unknown_participant")
	if bool(mode.paused): return _reject(before, "paused")
	if str(mode.phase) != "playing": return _reject(before, "match_not_playing")
	# The remembered object itself is returned: callers only read or copy it.
	var remembered: Dictionary = _remembered_refusal(id, before, item) if remember_refusals else {}
	if not remembered.is_empty():
		refusals_reused += 1
		return remembered
	var transaction: Dictionary = rules.plan_purchase(before, item)
	if not transaction.accepted:
		if remember_refusals: _remember_refusal(id, before, item, transaction)
		return transaction
	var applied: Dictionary = _access.loadout_for(id).apply_economy_inventory(before, transaction.after)
	if not applied.accepted: return _reject(before, str(applied.reason))
	_commit(id, transaction.after)
	return transaction

## Drop, toss and pickup plan the same `after` snapshot a purchase does, so every
## inventory change commits through this one path.
func apply_inventory(id: String, before: Dictionary, after: Dictionary) -> Dictionary:
	if not accounts.has(id):
		return _reject(before, "unknown_participant")
	var applied: Dictionary = _access.loadout_for(id).apply_economy_inventory(before, after)
	if not applied.accepted:
		return _reject(before, str(applied.reason))
	_commit(id, after)
	_access.publish({"kind": "selection", "actor_id": id})
	return {"accepted": true, "reason": "", "before": before.duplicate(true), "after": after.duplicate(true), "effects": {}}

## `ClientSpawn`'s wallet and kit, nothing of `Setup_NewRound`. `after_death` is `player_died`,
## `round_reset` is `newround`/`ClearMedals`. The bag is cleared on every spawn (`g_client.c:2167`),
## here because inventory_item_rules reads the planner.
func prepare_respawn(id: String, after_death: bool = true, round_reset: bool = false) -> Dictionary:
	_sync_spawn_policy()
	var transaction: Dictionary = rules.respawn(snapshot(id), after_death, round_reset)
	if bool(transaction.accepted):
		transaction["after"] = InventoryItemRules.cleared_moneybag(transaction.after)
	return transaction


## `Setup_NewRound`'s per-client body for a player who did not die (`g_main.c:2283-2299`):
## [method prepare_respawn], then `if (STAT_ARMOR) STAT_ARMOR = BOILER_PLATE`, which belongs to
## the round's wave, so a Duel survivor and a mid-round respawn do not get it.
func prepare_round_survivor(id: String) -> Dictionary:
	var transaction: Dictionary = prepare_respawn(id, false, false)
	if not bool(transaction.accepted):
		return transaction
	var equipment: Dictionary = transaction.after.equipment
	var refilled: bool = int(equipment.armor) != 0
	if refilled:
		equipment["armor"] = Rules.BOILER_PLATE
	(transaction.effects as Dictionary)["survivor"] = true
	(transaction.effects as Dictionary)["armor_refilled"] = refilled
	return transaction

func respawn_actor(id: String, transaction: Dictionary) -> void:
	assert(bool(transaction.get("accepted", false)), "Economy respawn planning failed")
	_apply_initial(id, transaction.after)

## `player_die`'s money block (`g_combat.c:1012-1101`), after the score is applied, as
## `AddScore` (`:731-744`) runs before the reward (`:1045`): suicide pays nothing, a teamkill
## docks the killer and returns (`:1026-1042`), anything else pays the rank-scaled reward.
func actor_died(id: String, killer: String, kill_kind: String = "enemy") -> void:
	var gametype: int = int(_access.mode_facts("").gametype)
	var duel: bool = gametype == Gametype.GT_DUEL
	if killer == id or not accounts.has(killer): return
	if kill_kind == "teamkill" and gametype >= Gametype.GT_TEAM:
		_apply_teamkill(id, killer)
		return
	var award: Dictionary = rules.award_kill(snapshot(killer), _reward_rank(id, duel), _reward_population(), kill_kind, duel)
	if award.accepted: _commit(killer, award.after)


## `g_combat.c:1026-1042`, for every mode `>= GT_TEAM`: the branch has no round exception.
## Deviation: the victim is capped at `maximum_money`, though the source returns before its
## clamp (`:1096-1097`), because the planner cannot hold a wallet above it.
func _apply_teamkill(victim: String, killer: String) -> void:
	_teamkill_rules.money_respawn = money_respawn
	var killer_money: int = money_of(killer)
	var gift: int = _teamkill_rules.teamkill_money_transfer(killer_money)
	accounts[killer].money = _teamkill_rules.teamkill_money_after_penalty(killer_money)
	if gift > 0 and accounts.has(victim):
		accounts[victim].money = mini(int(rules.maximum_money), money_of(victim) + gift)


## `rank` (`g_combat.c:1046-1054`): 1 plus every other slot scoring above the victim, empty
## slots and spectators included. Duel ranks by the port's kill tally. A `dormant` slot has no
## 1.1 counterpart and is not counted, so the reward does not fall with spare capacity.
func _reward_rank(victim: String, duel: bool) -> int:
	# One ask serves the roster and the victim's score: nothing asks `mode_facts` before `score` is read.
	var mode: Dictionary = _access.mode_facts(victim)
	var ids: Array[String] = mode.participant_ids
	var rank := 1
	if duel:
		var victim_frags: int = _access.kill_tally_of(victim)
		for index: int in ids.size():
			if ids[index] != victim and not bool(_access.actor_facts(ids[index]).get("dormant", false)) and _access.kill_tally_of(ids[index]) > victim_frags: rank += 1
		return rank
	var victim_score: int = int(mode.score)
	for other: String in ids:
		if other != victim and not bool(_access.actor_facts(other).get("dormant", false)) and int(_access.mode_facts(other).score) > victim_score: rank += 1
	return rank


## `players` (`g_combat.c:1058-1061`): every connected player who is not a plain spectator.
## A team spectator, a round mode's corpse still on their side, is counted.
func _reward_population() -> int:
	var ids: Array[String] = _access.mode_facts("").participant_ids
	var counted := 0
	for index: int in ids.size():
		var id: String = ids[index]
		var facts: Dictionary = _access.actor_facts(id)
		if bool(facts.get("vacant", false)): continue
		if bool(facts.get("spectating", false)) and not bool(facts.get("team_spectator", false)): continue
		counted += 1
	return counted


func money_of(id: String) -> int:
	return int(accounts[id].money) if accounts.has(id) else 0


## Not a transaction: a Duel spectator's saved wallet returns by assignment (`g_cmds.c:769`).
func set_money(id: String, value: int) -> void:
	if accounts.has(id):
		accounts[id].money = maxi(0, value)


## `ps.powerups[PW_GOLD]`, read off the account: the escape sweep asks every tick, and a
## snapshot would copy the whole inventory.
func carries_moneybag(id: String) -> bool:
	if not accounts.has(id):
		return false
	return bool((accounts[id].equipment as Dictionary).get("gold", false))


## STAT_ARMOR. The damage path reads and writes it; the economy only keeps it.
func armor_of(id: String) -> int:
	return int(accounts[id].equipment.armor) if accounts.has(id) else 0


func set_armor(id: String, value: int) -> void:
	if accounts.has(id):
		accounts[id].equipment.armor = maxi(0, value)


## The death's own clear of PW_GOLD at the bag's toss (`g_combat.c:248`).
func clear_moneybag(id: String) -> void:
	if accounts.has(id):
		accounts[id].equipment[InventoryItemRules.MONEYBAG_KEY] = false


func _apply_initial(id: String, values: Dictionary) -> void:
	var result: Dictionary = _access.loadout_for(id).initialize_economy_inventory(values)
	assert(bool(result.accepted), "Economy inventory initialization failed: %s" % result.reason)
	_commit(id, values)

func _commit(id: String, values: Dictionary) -> void:
	accounts[id] = {"money": int(values.money), "equipment": values.equipment.duplicate(true)}
	# PW_SCOPE lives in the account; the weapon states are told every time it is written.
	var loadout: Variant = _access.loadout_for(id)
	if loadout != null and loadout.has_method("set_scope_carried"):
		loadout.set_scope_carried(bool((values.equipment as Dictionary).get("scope", false)))

func _reject(before: Dictionary, reason: String) -> Dictionary:
	return {"accepted": false, "reason": reason, "before": before.duplicate(true), "after": before.duplicate(true), "effects": {}}


## A `before` that differs in any value forgets this account's refusals.
func _remembered_refusal(id: String, before: Dictionary, item: String) -> Dictionary:
	if not _refusal_before.has(id):
		return {}
	if _refusal_before[id] != before:
		_refusal_before.erase(id)
		_refusals.erase(id)
		return {}
	return (_refusals[id] as Dictionary).get(item, {})


func _remember_refusal(id: String, before: Dictionary, item: String, refusal: Dictionary) -> void:
	if not _refusal_before.has(id) or _refusal_before[id] != before:
		_refusal_before[id] = before
		_refusals[id] = {}
	(_refusals[id] as Dictionary)[item] = refusal


func _forget_refusals() -> void:
	_refusal_before.clear()
	_refusals.clear()
