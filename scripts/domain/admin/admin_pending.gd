extends RefCounted
## What the admin has staged on a host and not applied yet. It has no clock and only says
## when a change lands; the rules come from `SeatPlan.apply` and `AdminCommand.refusal`.

const SeatPlan = preload("res://scripts/domain/admin/seat_plan.gd")
const AdminCommand = preload("res://scripts/domain/admin/admin_command.gd")

const DEFAULT_COUNTDOWN_MS := 5000
## Equals `Protocol.MAX_CONFIG_PENDING`, which this layer may not import; a test asserts it.
const MAX_ENTRIES := 32
## Equals `Protocol.MAX_CONFIG_TEXT`: the cut for an entry's wording and author.
const MAX_TEXT := 96

## 0 applies at once (solo).
var duration_ms: int = DEFAULT_COUNTDOWN_MS

var _entries: Array = []
var _countdown_ms: int = 0
var _apply_when: String = ""
var _due: bool = false


func _init(countdown_duration_ms: int = DEFAULT_COUNTDOWN_MS) -> void:
	duration_ms = maxi(0, countdown_duration_ms)


## Stages a `set_map` or a non-live `set_option`; a change back to the live value drops the
## entry. Beyond `AdminCommand.refusal`: `unsupported` for another op, `live_option` (a live
## option lands at once), `too_many`. A refusal changes nothing.
func stage(command: Dictionary, live_state: Dictionary, by: String) -> Dictionary:
	var op: String = str(command.get("op", ""))
	if op != "set_map" and op != "set_option":
		return _verdict("unsupported")
	var scratch: Dictionary = live_state.duplicate(false)
	scratch["pending"] = _entries.duplicate(true)
	var reason: String = AdminCommand.refusal(command, scratch)
	if not reason.is_empty():
		return _verdict(reason)
	if op == "set_option" and bool(AdminCommand.option_for(live_state, str(command["id"])).get("live", false)):
		return _verdict("live_option")
	var outcome: Dictionary = SeatPlan.apply(scratch, command, by)
	var next: Array = (outcome["state"] as Dictionary).get("pending", [])
	if next.size() > MAX_ENTRIES:
		return _verdict("too_many")
	_entries = next
	_forget_if_empty()
	return _verdict("")


## `{"id", "command", "text", "by"}` in staging order, text and author cut to `MAX_TEXT`. A copy.
func entries() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for entry_value: Variant in _entries:
		var row: Dictionary = (entry_value as Dictionary).duplicate(true)
		row["text"] = str(row.get("text", "")).left(MAX_TEXT)
		row["by"] = str(row.get("by", "")).left(MAX_TEXT)
		rows.append(row)
	return rows


func pending_count() -> int:
	return _entries.size()


func fields() -> Dictionary:
	return {"pending": entries(), "apply_countdown_ms": _countdown_ms, "apply_when": _apply_when}


## `due` is true when the change lands at once (zero `duration_ms`). "now" restarts a running
## countdown and leaves `apply_when`; "match_end" leaves the countdown.
func request_apply(when: String) -> Dictionary:
	var reason: String = AdminCommand.refusal({"op": "apply", "when": when}, _view())
	if not reason.is_empty():
		return {"accepted": false, "reason": reason, "due": false}
	if when == "now":
		if duration_ms <= 0:
			_due = true
		else:
			_countdown_ms = duration_ms
	else:
		_apply_when = "match_end"
	return {"accepted": true, "reason": "", "due": _due}


## Stops the countdown and the match-end hold; keeps the entries.
func cancel() -> Dictionary:
	var reason: String = AdminCommand.refusal({"op": "cancel_apply"}, _view())
	if not reason.is_empty():
		return _verdict(reason)
	_countdown_ms = 0
	_apply_when = ""
	_due = false
	return _verdict("")


func discard() -> Dictionary:
	var reason: String = AdminCommand.refusal({"op": "discard"}, _view())
	if not reason.is_empty():
		return _verdict(reason)
	_clear()
	return _verdict("")


## True only on the tick the countdown reaches zero with something staged: the host then
## calls `take_change`.
func advance(elapsed_ms: int) -> bool:
	if _countdown_ms <= 0:
		return false
	_countdown_ms = maxi(0, _countdown_ms - maxi(0, elapsed_ms))
	if _countdown_ms > 0:
		return false
	if _entries.is_empty():
		_clear()
		return false
	_due = true
	return true


func countdown_ms() -> int:
	return _countdown_ms


func apply_when() -> String:
	return _apply_when


## A landing was asked for and not yet taken.
func due() -> bool:
	return _due


## Call when the match finishes; true means apply the held changes now with `take_change()`.
func match_finished() -> bool:
	if _apply_when != "match_end" or _entries.is_empty():
		return false
	_due = true
	return true


## `{"map", "options"}` and clears the holder; `map` is "" when none is staged. It does not
## check `due`: a caller that asks early lands the changes early.
func take_change() -> Dictionary:
	var change: Dictionary = peek_change()
	_clear()
	return change


## `take_change` without clearing, so a refused landing keeps its entries.
func peek_change() -> Dictionary:
	var map_id: String = ""
	var options: Dictionary = {}
	for entry_value: Variant in _entries:
		var command: Dictionary = (entry_value as Dictionary).get("command", {})
		if str(command.get("op", "")) == "set_map":
			map_id = str(command["map"])
		elif str(command.get("op", "")) == "set_option":
			options[str(command["id"])] = command["value"]
	return {"map": map_id, "options": options}


func _view() -> Dictionary:
	return {"pending": _entries, "apply_countdown_ms": _countdown_ms, "apply_when": _apply_when}


func _verdict(reason: String) -> Dictionary:
	return {"accepted": reason.is_empty(), "reason": reason}


func _clear() -> void:
	_entries = []
	_countdown_ms = 0
	_apply_when = ""
	_due = false


## A countdown or a hold with nothing staged would apply a LATER entry on an earlier request.
func _forget_if_empty() -> void:
	if _entries.is_empty():
		_clear()
