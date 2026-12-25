# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Read one JSON line per event and require exactly one terminal result per run.
## Allow unknown fields and phases, but keep the first refusal for every subsequent
## line. A clean exit cannot rescue a malformed or truncated stream.

const SCHEMA := "sg.content.event/1"
const TERMINAL_PHASE := "result"

## Must equal `ExitCode` in `tools/content_importer/coordinator/events.py`; a test compares them.
const EXIT_OK := 0
const EXIT_INVALID_REQUEST := 2
const EXIT_INPUT := 3
const EXIT_CONVERSION := 4
const EXIT_INTEGRITY := 5
const EXIT_BUSY := 6
const EXIT_CANCELLED := 7
const EXIT_INTERNAL := 8

const STATUS_OK := "ok"
const STATUS_FAILED := "failed"
const STATUS_CANCELLED := "cancelled"

const EVENT_NOT_JSON := "event_not_json"
const EVENT_NOT_OBJECT := "event_not_object"
const EVENT_SCHEMA_UNKNOWN := "event_schema_unknown"
const EVENT_FIELD_MISSING := "event_field_missing"
const EVENT_RUN_ID_CHANGED := "event_run_id_changed"
const EVENT_SEQUENCE_GAP := "event_sequence_gap"
const EVENT_AFTER_TERMINAL := "event_after_terminal"
const TERMINAL_EVENT_INVALID := "terminal_event_invalid"

## Reasons `outcome` gives of its own (the others are the stream's or the importer's).
const IMPORTER_NOT_STARTED := "importer_not_started"
const IMPORTER_CRASHED := "importer_crashed"
const TERMINAL_EVENT_MISMATCH := "terminal_event_mismatch"

var _run_id: String = ""
var _next_sequence: int = 0
var _terminal: Dictionary = {}
var _refusal: Dictionary = {}


## `line` has no newline; a trailing carriage return is tolerated. Returns `{"ok": true,
## "event", "terminal": bool}` or `{"ok": false, "reason", "detail"}`. The event's `sequence`
## and `exit_code` come back as ints, not the floats a JSON parse gives.
func accept_line(line: String) -> Dictionary:
	if not _refusal.is_empty():
		return _refused(String(_refusal["reason"]), String(_refusal["detail"]))
	if not _terminal.is_empty():
		return _refuse(EVENT_AFTER_TERMINAL, "a line follows the terminal event")
	var text := line.rstrip("\r")
	if text.strip_edges().is_empty():
		return _refuse(EVENT_NOT_JSON, "the line is empty")
	var parser := JSON.new()
	var parsed := parser.parse(text)
	if parsed != OK:
		return _refuse(EVENT_NOT_JSON, parser.get_error_message())
	if typeof(parser.data) != TYPE_DICTIONARY:
		return _refuse(EVENT_NOT_OBJECT, "the line is JSON, but not an object")
	var event: Dictionary = parser.data
	if not event.has("schema") or typeof(event["schema"]) != TYPE_STRING:
		return _refuse(EVENT_FIELD_MISSING, "schema")
	if String(event["schema"]) != SCHEMA:
		return _refuse(EVENT_SCHEMA_UNKNOWN, "schema '%s', not '%s'" % [event["schema"], SCHEMA])
	if not event.has("run_id") or typeof(event["run_id"]) != TYPE_STRING \
			or String(event["run_id"]).is_empty():
		return _refuse(EVENT_FIELD_MISSING, "run_id")
	if not event.has("sequence") or not _is_number(event["sequence"]):
		return _refuse(EVENT_FIELD_MISSING, "sequence")
	if not event.has("phase") or typeof(event["phase"]) != TYPE_STRING \
			or String(event["phase"]).is_empty():
		return _refuse(EVENT_FIELD_MISSING, "phase")
	var run_id := String(event["run_id"])
	if not _run_id.is_empty() and run_id != _run_id:
		return _refuse(EVENT_RUN_ID_CHANGED, "run_id '%s' after '%s'" % [run_id, _run_id])
	var sequence := _integer_value(event["sequence"])
	if not sequence["ok"] or int(sequence["value"]) != _next_sequence:
		return _refuse(EVENT_SEQUENCE_GAP, "sequence %s where %d was due" % [
			str(event["sequence"]), _next_sequence])
	var accepted := event.duplicate()
	accepted["sequence"] = _next_sequence
	var terminal := String(event["phase"]) == TERMINAL_PHASE
	if terminal:
		var code := _integer_value(event.get("exit_code"))
		if not code["ok"]:
			return _refuse(TERMINAL_EVENT_INVALID, "the terminal event has no integer exit_code")
		if typeof(event.get("status")) != TYPE_STRING:
			return _refuse(TERMINAL_EVENT_INVALID, "the terminal event has no status string")
		accepted["exit_code"] = int(code["value"])
	_run_id = run_id
	_next_sequence += 1
	if terminal:
		_terminal = accepted
	return {"ok": true, "event": accepted, "terminal": terminal}


## `{}`, or the first refusal as `{"reason", "detail"}`.
func stream_error() -> Dictionary:
	return _refusal.duplicate()


## `{}` until the terminal event was accepted.
func terminal_event() -> Dictionary:
	return _terminal.duplicate()


func run_id() -> String:
	return _run_id


## `stream_refusal` and `terminal` are `stream_error()` and `terminal_event()`. The first
## rule that applies wins, so a refused stream fails whatever the exit code says.
static func outcome(started: bool, stream_refusal: Dictionary, terminal: Dictionary,
		exit_code: int) -> Dictionary:
	if not started:
		return _outcome(STATUS_FAILED, IMPORTER_NOT_STARTED, "the importer was not started", exit_code)
	if not stream_refusal.is_empty():
		return _outcome(STATUS_FAILED, String(stream_refusal.get("reason", "")),
			String(stream_refusal.get("detail", "")), exit_code)
	if terminal.is_empty():
		return _outcome(STATUS_FAILED, IMPORTER_CRASHED,
			"the importer ended with exit code %d and no terminal event" % exit_code, exit_code)
	var reported := _integer_value(terminal.get("exit_code"))
	if not reported["ok"] or int(reported["value"]) != exit_code:
		return _outcome(STATUS_FAILED, TERMINAL_EVENT_MISMATCH,
			"the terminal event says exit code %s, the process exited with %d" % [
				str(terminal.get("exit_code")), exit_code], exit_code)
	var reason := str(terminal.get("reason", ""))
	var detail := str(terminal.get("message", ""))
	if exit_code == EXIT_OK:
		return _outcome(STATUS_OK, "", "", exit_code)
	if exit_code == EXIT_CANCELLED:
		return _outcome(STATUS_CANCELLED, reason if not reason.is_empty() else "cancelled", detail,
			exit_code)
	return _outcome(STATUS_FAILED, reason if not reason.is_empty() else str(terminal.get("status", "")),
		detail, exit_code)


static func _outcome(status: String, reason: String, detail: String, exit_code: int) -> Dictionary:
	return {"status": status, "reason": reason, "detail": detail, "exit_code": exit_code}


func _refuse(reason: String, detail: String) -> Dictionary:
	_refusal = {"reason": reason, "detail": detail}
	return _refused(reason, detail)


static func _refused(reason: String, detail: String) -> Dictionary:
	return {"ok": false, "reason": reason, "detail": detail}


static func _is_number(value: Variant) -> bool:
	return typeof(value) == TYPE_INT or typeof(value) == TYPE_FLOAT


static func _integer_value(value: Variant) -> Dictionary:
	if typeof(value) == TYPE_INT:
		return {"ok": true, "value": value}
	if typeof(value) == TYPE_FLOAT:
		var number: float = value
		if is_finite(number) and number == floorf(number) and absf(number) < 9007199254740992.0:
			return {"ok": true, "value": int(number)}
	return {"ok": false, "value": 0}
