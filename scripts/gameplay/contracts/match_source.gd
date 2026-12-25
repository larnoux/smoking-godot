## A presenter checks the match source once at configuration and rejects missing methods
## or signals. Any object satisfying both lists can supply the HUD.
extends RefCounted

const METHODS: Dictionary = {
	"owner_id": 0,
	"participant_ids": 0,
	"replica_of": 2,
	"match_replica": 0,
	"economy_snapshot": 1,
	"is_inventory_open": 1,
	"request_respawn": 1,
	"request_suicide": 1,
	"set_inventory_open": 2,
	"select_weapon": 2,
	"select_instance": 2,
	"select_pistol_pair": 3,
	"purchase": 2,
}

const SIGNALS: Dictionary = {
	"combat_event": 1,
	"participant_respawned": 1,
	"match_finished": 1,
}

const OPTIONAL_SIGNALS: Dictionary = {
	"purchase_resolved": 1,
	"selection_refused": 1,
	"admin_state_changed": 0,
	"admin_result": 3,
}

const OPTIONAL_METHODS: Dictionary = {
	"request_drop": 1,
	"request_team_switch": 2,
	"team_switch_wait_ms": 1,
	"request_take_over": 2,
	"can_take_over": 2,
	"view_owner_id": 0,
	"item_list": 0,
	"gatling_list": 0,
	"display_name": 1,
	"admin_state": 0,
	"request_admin": 1,
	"admin_allowed": 0,
	"admin_rematch_held": 0,
}


## `member` is "gatling_list" or "signal purchase_resolved"; it must have the contract's arity.
static func offers(source: Object, member: String) -> bool:
	if source == null:
		return false
	if member.begins_with("signal "):
		var signal_name: String = member.trim_prefix("signal ")
		return OPTIONAL_SIGNALS.has(signal_name) and source.has_signal(signal_name) and _signal_argument_count(source, signal_name) == int(OPTIONAL_SIGNALS[signal_name])
	return OPTIONAL_METHODS.has(member) and source.has_method(member) and source.get_method_argument_count(member) == int(OPTIONAL_METHODS[member])


static func offered(source: Object) -> Array[String]:
	var result: Array[String] = []
	for method: String in OPTIONAL_METHODS:
		if offers(source, method):
			result.append(method)
	for signal_name: String in OPTIONAL_SIGNALS:
		if offers(source, "signal " + signal_name):
			result.append("signal " + signal_name)
	return result


## An absent member is named bare ("signal match_finished"); a wrong arity is named too, so a
## single-argument `set_inventory_open(open)` cannot pass for the id-keyed one.
static func missing(source: Object) -> Array[String]:
	var result: Array[String] = []
	if source == null:
		for method: String in METHODS:
			result.append(method)
		for signal_name: String in SIGNALS:
			result.append("signal " + signal_name)
		return result
	for method: String in METHODS:
		var expected: int = int(METHODS[method])
		if not source.has_method(method):
			result.append(method)
			continue
		var count: int = source.get_method_argument_count(method)
		if count != expected:
			result.append("%s takes %d arguments, the contract passes %d" % [method, count, expected])
	for signal_name: String in SIGNALS:
		var expected_signal: int = int(SIGNALS[signal_name])
		if not source.has_signal(signal_name):
			result.append("signal " + signal_name)
			continue
		var carried: int = _signal_argument_count(source, signal_name)
		if carried != expected_signal:
			result.append("signal %s carries %d arguments, the contract emits %d" % [signal_name, carried, expected_signal])
	return result


## -1 when the object will not describe the signal.
static func _signal_argument_count(source: Object, signal_name: String) -> int:
	for entry: Dictionary in source.get_signal_list():
		if str(entry.get("name", "")) == signal_name:
			var args: Variant = entry.get("args", [])
			return (args as Array).size() if args is Array else -1
	return -1
