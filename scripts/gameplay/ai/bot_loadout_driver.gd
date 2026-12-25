# SPDX-License-Identifier: GPL-2.0-or-later
# Orchestration for the source-derived planners in scripts/domain/ai/; their own
# Smokin' Guns 1.1 notices and anchors apply. GPL version 2 or later.
extends RefCounted

## Bots buy and choose weapons on their think ticks. Read the kit again after a purchase,
## as BotCheckBuy calls BotChooseWeapon last (ai_dmq3.c:6183). An empty economy snapshot
## disables buying. Prefer the host's narrow choice view when available.

const BuyPolicy = preload("res://scripts/domain/ai/bot_buy_policy.gd")
const WeaponChoice = preload("res://scripts/domain/ai/bot_weapon_choice.gd")

## ai_main.c:1123-1137. Deathmatch buying has no further gate: `bs->buytime` only stalls goal
## selection (ai_dmnet.c:808), and this port has no such goal stack.
const THINK_MS: int = 100
## The gun every sandbox spawn selects (`LoadoutState.reset`).
const SPAWN_WEAPON: String = "remington"

var actor_id: String = ""
## False for hosts that do not run the source economy profile.
var enabled: bool = false
var last_reason: String = "idle"
## What the redraw did when there was no wallet: "drew", "kept", "frozen", "switch_blocked",
## "no_inventory", "no_spawn_weapon" or "rejected".
var last_choice: String = "idle"
var last_attempts: Array[String] = []
var purchases: int = 0
var switches: int = 0
## Off in the game: true reads the full `bot_inventory_snapshot`, the reference the narrow view
## is proved against.
var reference_path: bool = false
var _policy := BuyPolicy.new()
var _random := RandomNumberGenerator.new()
var _seed: int = 0
var _next_think_ms: int = 0


func _init(id: String = "", rng_seed: int = 0) -> void:
	configure(id, rng_seed)


func configure(id: String, rng_seed: int) -> void:
	actor_id = id
	# A stream of its own: buying must not advance the participant or policy streams.
	_seed = posmod(rng_seed * 31 + 25205, 2147483647)
	reset()


func reset() -> void:
	_random.seed = _seed
	_next_think_ms = 0
	last_reason = "idle"
	last_choice = "idle"
	last_attempts = []
	purchases = 0
	switches = 0


func step(host: Object, now_ms: int) -> void:
	if not enabled or host == null or actor_id.is_empty() or now_ms < _next_think_ms:
		return
	_next_think_ms = now_ms + THINK_MS
	last_attempts = []
	FrameProfiler.begin(&"buy/wallet")
	var wallet: Dictionary = host.bot_economy_snapshot(actor_id)
	FrameProfiler.end(&"buy/wallet")
	if wallet.is_empty():
		# No economy, so no ranking either: the sandbox's whole range kit would put a Gatling in
		# every hand. Only a Duel bot's holstered gun is given back.
		FrameProfiler.begin(&"buy/choose")
		_redraw_spawn_weapon(host)
		FrameProfiler.end(&"buy/choose")
		last_reason = "no_wallet"
		return
	FrameProfiler.begin(&"buy/plan")
	var wanted: Array = _policy.plan(wallet, _random)
	FrameProfiler.end(&"buy/plan")
	FrameProfiler.count(&"buy items wanted", wanted.size())
	FrameProfiler.begin(&"buy/purchase")
	for item_id: String in wanted:
		last_attempts.append(item_id)
		if bool(host.bot_purchase(actor_id, item_id)):
			purchases += 1
	FrameProfiler.end(&"buy/purchase")
	FrameProfiler.begin(&"buy/choose")
	_apply_weapon_choice(host)
	FrameProfiler.end(&"buy/choose")


## A Duel intro holsters every duellist (WP_NONE, g_active.c:1583-1585) and the loadout does not
## remember the gun, so the spawn weapon is drawn. A bot still frozen is left alone: it would be
## holstered again on the same tick.
func _redraw_spawn_weapon(host: Object) -> void:
	var inventory: Dictionary = _choice_inventory(host)
	if inventory.is_empty():
		last_choice = "no_inventory"
		return
	if not str(inventory.get("selected_weapon", "")).is_empty():
		last_choice = "kept"
		return
	if host.has_method(&"_duel_intro_frozen") and bool(host.call(&"_duel_intro_frozen", actor_id)):
		last_choice = "frozen"
		return
	if not str(inventory.get("switch_block_reason", "")).is_empty():
		last_choice = "switch_blocked"
		return
	var instance_id: String = ""
	for row_value: Variant in inventory.get("weapons", []) as Array:
		var row: Dictionary = row_value
		if str(row.get("id", "")) == SPAWN_WEAPON and bool(row.get("owned", false)):
			var instances: Array = row.get("instances", []) as Array
			if not instances.is_empty():
				instance_id = str((instances[0] as Dictionary).get("instance_id", ""))
	if instance_id.is_empty():
		last_choice = "no_spawn_weapon"
		return
	if bool(host.bot_select_instance(actor_id, instance_id)):
		last_choice = "drew"
		switches += 1
	else:
		last_choice = "rejected"


func _apply_weapon_choice(host: Object) -> void:
	FrameProfiler.begin(&"buy/inventory")
	var inventory: Dictionary = _choice_inventory(host)
	FrameProfiler.end(&"buy/inventory")
	if inventory.is_empty():
		last_reason = "no_inventory"
		return
	# BotChooseWeapon leaves the selection alone while the current weapon is being
	# raised or dropped; switch_block_reason is this port's equivalent gate.
	if not str(inventory.get("switch_block_reason", "")).is_empty():
		last_reason = "switch_blocked"
		return
	var choice: Dictionary = WeaponChoice.choose(inventory)
	if choice.is_empty():
		last_reason = "keep"
		return
	var dual: bool = bool(inventory.get("dual_wield", false))
	if str(choice.kind) == "akimbo":
		if dual:
			last_reason = "keep"
			return
		var paired: bool = bool(host.bot_equip_pistols(actor_id, str(choice.left_instance_id), str(choice.right_instance_id)))
		last_reason = "akimbo" if paired else "switch_rejected"
		if paired:
			switches += 1
		return
	if not dual and str(inventory.get("selected_instance_id", "")) == str(choice.instance_id):
		last_reason = "keep"
		return
	var switched: bool = bool(host.bot_select_instance(actor_id, str(choice.instance_id)))
	last_reason = "switch" if switched else "switch_rejected"
	if switched:
		switches += 1


func _choice_inventory(host: Object) -> Dictionary:
	if not reference_path and host.has_method(&"bot_choice_view"):
		return host.bot_choice_view(actor_id)
	return host.bot_inventory_snapshot(actor_id)


func snapshot() -> Dictionary:
	return {
		"enabled": enabled,
		"reason": last_reason,
		"attempts": last_attempts.duplicate(),
		"purchases": purchases,
		"switches": switches,
	}
