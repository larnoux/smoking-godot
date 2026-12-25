# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## One bot's brain: the parts it thinks with, what its last think left for the replay ticks,
## and what the host and the mode directors leave on it. A reset keeps the parts and clears the
## held decision. The parts are typed RefCounted so suites can put stand-ins in.

const GoalOffer = preload("res://scripts/gameplay/ai/goal_offer.gd")

## Radians the replayed aim may be off the held aim before a held trigger fires, for a brain
## whose think has not set its own. `MatchBotDriver.REPLAY_GATE_RAD` is this value.
const REPLAY_GATE_RAD: float = 0.015

## Shares the profile every bot of the match uses.
var policy: RefCounted = null
## Seeded with the bot's own seed.
var memory: RefCounted = null
var follower: RefCounted = null
var selector: RefCounted = null
## Null since a reset.
var last_observation: RefCounted = null
var reason: String = "idle"
## Buys and chooses only when enabled.
var loadout: RefCounted = null

var since_think_ms: int = 0
## Held by the replay ticks until the next think; null makes the bot think on its next turn.
var held: RefCounted = null
## The one command the replay updates in place.
var replay: RefCounted = null
## `ThinkDeal.wait_ms`: the replay reads it for the steps its aim has left.
var next_think_ms: int = 0
var gate_rad: float = REPLAY_GATE_RAD
## Whether the replay steers along the route each tick.
var steers: bool = false
## Only `to_dictionary` reads these two, to leave out keys the brain has not written yet.
var thought: bool = false
var was_reset: bool = false
## True once for an owed think that has just landed (`MatchBotDriver.take_fresh`).
var fresh: bool = false

var goal_offer: GoalOffer = null
## Made at the first roam offer and never rewound.
var roam_random: RandomNumberGenerator = null
## `planned` is false while the plans are inactive: a reflex then reads the neutral temperament.
var plan: String = ""
var temperament: Dictionary = {}
var planned: bool = false
## An explore choice was put off: no roam point meanwhile.
var explore_pending: bool = false


func set_plan(plan_name: String, drawn: Dictionary) -> void:
	plan = plan_name
	temperament = drawn
	planned = true


func clear_plan() -> void:
	plan = ""
	temperament = {}
	planned = false


## For the bot labels and lab views, which read `brains` by key. Values are not copied, and a
## key appears only once written (held/replay/since_think_ms after a reset or think; gate_rad,
## next_think_ms and steers after a think), in the order of a first think.
func to_dictionary() -> Dictionary:
	var shape: Dictionary = {
		"policy": policy, "memory": memory, "follower": follower, "selector": selector,
		"last_observation": last_observation, "reason": reason, "loadout": loadout,
	}
	if thought or was_reset:
		shape["since_think_ms"] = since_think_ms
	if goal_offer != null:
		shape["goal_offer"] = goal_offer.to_dictionary()
	if roam_random != null:
		shape["roam_random"] = roam_random
	if planned:
		shape["plan"] = plan
		shape["temperament"] = temperament
	if explore_pending:
		shape["explore_pending"] = true
	if thought:
		shape["gate_rad"] = gate_rad
		shape["next_think_ms"] = next_think_ms
	if thought or was_reset:
		shape["held"] = held
		shape["replay"] = replay
	if thought:
		shape["steers"] = steers
	if fresh:
		shape["fresh"] = true
	return shape
