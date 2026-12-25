# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Which source answers for a seat's command, and the numbering of what it answers. Owns the
## provider table, the precedence between the sources, the two sequence numbers and the slot
## for the host's local input; no movement, rules, RNG, perception or UI, and reads no device.
## A source that answers null ends the seat's turn with no step; nothing here turns null into
## an empty command.

const Command = preload("res://scripts/domain/participants/participant_command.gd")
const CommandClock = preload("res://scripts/domain/participants/command_clock.gd")
const CallableProvider = preload("res://scripts/adapters/input/callable_command_provider.gd")

const ROUTE_PENDING: int = 0
const ROUTE_BRAIN: int = 1
const ROUTE_PROVIDER: int = 2
const ROUTE_DRIVER_IDLE: int = 3
const ROUTE_LOCAL: int = 4

## Pushed, with the seat's id, the first time a seat needs the local input and none is bound.
const UNBOUND_LOCAL_SOURCE: String = "multi_match_session: no local input source bound for %s"

## participant id -> an object answering the source contract, or a bare
## `Callable(id, elapsed_ms)`. The session's public `command_providers` is this very
## Dictionary. Any other entry is a source that never answers: the seat waits. A null entry is
## no source for the precedence, though `has` still reports the key.
var providers: Dictionary = {}
## bot id -> the source `alias` replaced, put back by `restore`.
var prior_providers: Dictionary = {}

var _local_source: RefCounted = null
var _unbound_reported: bool = false
## participant id -> the CallableProvider around that seat's Callable, kept while the entry is
## that Callable.
var _wrapped: Dictionary = {}


## True for a null entry too.
func has(id: String) -> bool:
	return providers.has(id)


func clear(id: String) -> void:
	providers.erase(id)
	_wrapped.erase(id)


## A bare Callable comes back wrapped, the same wrapper on every tick the entry stays that
## Callable. The loop holds the answer for the whole turn, catch-up included, so a change to
## the table made by the seat's own step does not change who is asked.
func source_for(id: String) -> Variant:
	var entry: Variant = providers.get(id)
	if not entry is Callable:
		return entry
	var wrapper: CallableProvider = _wrapped.get(id)
	if wrapper == null or wrapper.callable != entry:
		wrapper = CallableProvider.new(entry as Callable)
		_wrapped[id] = wrapper
	return wrapper


## Puts a player's own provider onto the bot they take over, remembering what the bot had. False,
## and nothing moved, when `from_id` has none.
func alias(from_id: String, to_id: String) -> bool:
	if not providers.has(from_id):
		return false
	if providers.has(to_id):
		prior_providers[to_id] = providers[to_id]
	providers[to_id] = providers[from_id]
	return true


## The end of a takeover: an aliased bot's prior source is put back, or its entry taken off.
func restore(id: String, aliased: bool) -> void:
	if aliased:
		if prior_providers.has(id):
			providers[id] = prior_providers[id]
		else:
			providers.erase(id)
	prior_providers.erase(id)


## `driver_seat`: a player drives this bot. `keyboard_seat` is read only for a driver's seat.
static func route(pending: bool, is_bot: bool, has_source: bool, driver_seat: bool, keyboard_seat: bool) -> int:
	if pending:
		return ROUTE_PENDING
	if is_bot and not has_source and not driver_seat:
		return ROUTE_BRAIN
	if has_source:
		return ROUTE_PROVIDER
	if driver_seat and not keyboard_seat:
		return ROUTE_DRIVER_IDLE
	return ROUTE_LOCAL


## Null for anything that is not a command source.
func next_command(source: Variant, id: String, elapsed_ms: int) -> RefCounted:
	if not (source is RefCounted and (source as RefCounted).has_method(&"next_command")):
		return null
	var provided: Variant = (source as RefCounted).call(&"next_command", id, elapsed_ms)
	return provided if provided is Command else null


## Whether `source` asks for one more step in this tick. Never for a wrapped Callable.
func wants_catch_up(source: Variant) -> bool:
	return source is RefCounted and (source as RefCounted).has_method(&"wants_catch_up") \
			and bool((source as RefCounted).call(&"wants_catch_up"))


## Null when the seat's validation refused it. `replay` is a bot's held command between two
## thinks: it only turns and steers a decision the think already validated, so it is numbered
## and taken as it is.
func numbered(state: RefCounted, command: RefCounted, replay: bool) -> RefCounted:
	command.sequence = state.sequence + 1
	if replay:
		state.sequence = command.sequence
		return command
	if not state.submit_command(command):
		return null
	return state.consume_pending_command()


## The number a remote client gave the command, which its events are stamped with. Not
## `command.sequence`: that also counts the neutral commands run for ticks nothing arrived on,
## so on a slow link it drifts ahead and the shooter cannot match their own shot.
func wire_sequence(id: String, command: RefCounted) -> int:
	var source: Variant = providers.get(id)
	if source is RefCounted:
		var consumed: Variant = (source as RefCounted).get(&"last_consumed_seq")
		if consumed is int and int(consumed) >= 0:
			return int(consumed)
	return int(command.sequence)


## The milliseconds this command gives the gun. A remote client's command stands for the time
## the client's prediction gave it, from its own number; the tick's carried 16 or 17 would put repeat
## shots and a reload's end on other commands than it predicted. Others keep the tick's.
func weapon_elapsed(id: String, elapsed_ms: int, delta: float) -> int:
	var source: Variant = providers.get(id)
	if source is RefCounted and delta > 0.0 and (source as RefCounted).get(&"last_was_neutral") == false:
		var consumed: Variant = (source as RefCounted).get(&"last_consumed_seq")
		if consumed is int and int(consumed) >= 0:
			return CommandClock.ms_for(int(consumed), roundi(1.0 / delta))
	return elapsed_ms


## Null unbinds. An object that does not answer the three calls is refused and nothing bound.
func bind_local_source(source: RefCounted) -> void:
	if source != null and not (source.has_method(&"local_command") and source.has_method(&"hold_buttons") and source.has_method(&"release_pointer")):
		push_error("participant_command_router: a local input source must answer local_command, hold_buttons and release_pointer")
		source = null
	_local_source = source
	_unbound_reported = false


func has_local_source() -> bool:
	return _local_source != null


## With no local input bound, a configuration failure pushed once; the seat is not stepped and
## no device is read.
func local_command(id: String, actor: CharacterBody3D, buttons_open: bool, dual_wield: bool) -> RefCounted:
	if _local_source == null:
		if not _unbound_reported:
			_unbound_reported = true
			push_error(UNBOUND_LOCAL_SOURCE % id)
		return null
	var sampled: Variant = _local_source.call(&"local_command", actor, buttons_open, dual_wield)
	return sampled if sampled is Command else null


## While the keyboard's seat is not sampled (its player is dead, or its picker has just closed),
## the local input still notices its buttons.
func hold_local_buttons() -> void:
	if _local_source != null:
		_local_source.call(&"hold_buttons")


## When the match has paused, finished or left the tree.
func release_pointer() -> void:
	if _local_source != null:
		_local_source.call(&"release_pointer")
