# SPDX-License-Identifier: GPL-2.0-or-later
# Smokin' Guns 1.1 match orchestration (633725a6276cf2ab1be878d37fde0c953e79668a):
# g_combat.c, g_active.c, g_main.c, g_weapon.c, bg_misc.c. Domain and adapter notices apply.
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GPL version 2 or later, WITHOUT ANY WARRANTY.
## Builds fresh participant and match replicas from four read ports.
## Both reads require configure to succeed first.
extends RefCounted

const MatchSource = preload("res://scripts/gameplay/contracts/match_source.gd")
const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")

## Every method of each port, with the number of arguments it is called with.
const ROSTER_READ: Dictionary = {"ids": 0, "slot_of": 1}
const PARTICIPANT_READ: Dictionary = {"fill_public": 2, "fill_owner": 2}
const MODE_READ: Dictionary = {"fill_match": 1, "fill_round": 1, "fill_duel": 1}
const INVENTORY_READ: Dictionary = {"snapshot": 1}

## In `configure`'s argument order.
const PORTS: Dictionary = {
	"roster_read": ROSTER_READ,
	"participant_read": PARTICIPANT_READ,
	"mode_read": MODE_READ,
	"inventory_read": INVENTORY_READ,
}

var _roster_read: RefCounted = null
var _participant_read: RefCounted = null
var _mode_read: RefCounted = null
var _inventory_read: RefCounted = null


## "" when all four are accepted, else every refusal, each naming its port, joined by "; ".
## The parameters are untyped. A typed one would turn a wrong argument into a script error at
## the call, where this answers with the reason.
func configure(roster_read: Variant, participant_read: Variant, mode_read: Variant, inventory_read: Variant) -> String:
	var problems: Array[String] = []
	problems.append_array(port_problems("roster_read", roster_read))
	problems.append_array(port_problems("participant_read", participant_read))
	problems.append_array(port_problems("mode_read", mode_read))
	problems.append_array(port_problems("inventory_read", inventory_read))
	if not problems.is_empty():
		return "; ".join(problems)
	_roster_read = roster_read as RefCounted
	_participant_read = participant_read as RefCounted
	_mode_read = mode_read as RefCounted
	_inventory_read = inventory_read as RefCounted
	return ""


## All four ports are held, or none is.
func is_configured() -> bool:
	return _roster_read != null and _participant_read != null and _mode_read != null and _inventory_read != null


## Builds a fresh replica on every call. The host asks every tick and the server every second
## tick, and a shared instance would hand one of them the other's stale pose. Without
## `include_owner` neither `fill_owner` nor the inventory port is asked, so nothing of the
## owner's can reach the record; a per-tick caller that wants only a pose passes false. For an
## id outside the roster the replica holds its id and slot -1 and nothing else.
func replica_of(id: String, include_owner: bool = true) -> ParticipantReplica:
	var replica: ParticipantReplica = ParticipantReplica.new()
	replica.id = id
	replica.slot = _roster_read.slot_of(id)
	if not _participant_read.fill_public(id, replica):
		return replica
	if not include_owner:
		return replica
	_participant_read.fill_owner(id, replica)
	var wallet: Dictionary = _inventory_read.snapshot(id)
	if wallet.is_empty():
		return replica
	replica.money = int(wallet.get("money", 0))
	var equipment: Variant = wallet.get("equipment", {})
	if equipment is Dictionary:
		replica.armor = int((equipment as Dictionary).get("armor", 0))
		# A yes/no powerup carried as a count, so the codec has one integer shape for all three.
		replica.belt = 1 if bool((equipment as Dictionary).get("belt", false)) else 0
	return replica


## The order matters because Duel and round both write `round_index`, and the round's value
## must win. Each call builds a fresh record.
func match_replica() -> MatchReplica:
	var replica: MatchReplica = MatchReplica.new()
	_mode_read.fill_match(replica)
	_mode_read.fill_duel(replica)
	_mode_read.fill_round(replica)
	return replica


## Empty when `candidate` can serve. An object of the wrong kind is not also asked for its
## methods.
static func port_problems(port_name: String, candidate: Variant) -> Array[String]:
	var problems: Array[String] = []
	if not PORTS.has(port_name):
		problems.append("%s is not a port of the read model" % port_name)
		return problems
	if typeof(candidate) == TYPE_NIL:
		problems.append("%s is null" % port_name)
		return problems
	if typeof(candidate) != TYPE_OBJECT:
		problems.append("%s is a value of type %s, a port is a RefCounted" % [port_name, type_string(typeof(candidate))])
		return problems
	# A freed object compares equal to null, so the type test above tells it apart.
	if not is_instance_valid(candidate):
		problems.append("%s is a freed object" % port_name)
		return problems
	var port: Object = candidate as Object
	# Before the Node test, so the session is told what it is rather than what it extends.
	var source_methods: Array[String] = []
	for method: String in MatchSource.METHODS:
		if port.has_method(method):
			source_methods.append(method)
	if not source_methods.is_empty():
		problems.append("%s is a match source (it answers %s); the read model is handed ports, never the session" % [port_name, ", ".join(source_methods)])
		return problems
	if port is Node:
		problems.append("%s is a Node (%s), a port is a RefCounted" % [port_name, port.get_class()])
		return problems
	if not port is RefCounted:
		problems.append("%s is an instance of %s, a port is a RefCounted" % [port_name, port.get_class()])
		return problems
	var surface: Dictionary = PORTS[port_name]
	for method: String in surface:
		var expected: int = int(surface[method])
		if not port.has_method(method):
			problems.append("%s lacks %s" % [port_name, method])
			continue
		var count: int = port.get_method_argument_count(method)
		if count != expected:
			problems.append("%s.%s takes %d arguments, the read model passes %d" % [port_name, method, count, expected])
	return problems
