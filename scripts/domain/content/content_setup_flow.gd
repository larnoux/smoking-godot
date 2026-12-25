# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Use one flow per visit. Callers perform the returned effects and report events and
## completion. Invalid input for the current state produces no change or effect.

const ContentImportEvents := preload("res://scripts/domain/content/content_import_events.gd")
const SetupFields := preload("res://scripts/domain/content/content_setup_fields.gd")

const NEED_SOURCE := "need_source"
const INSPECTING := "inspecting"
const PLANNING := "planning"
const PLANNED := "planned"
const IMPORTING := "importing"
const CANCELLING := "cancelling"
const DONE := "done"
const FAILED := "failed"
const CANCELLED := "cancelled"
## The original game is being downloaded and unpacked.
const DOWNLOADING := "downloading"

const STATES: Array[String] = [NEED_SOURCE, INSPECTING, PLANNING, PLANNED, IMPORTING, CANCELLING,
	DONE, FAILED, CANCELLED, DOWNLOADING]

const COMMAND_INSPECT := "inspect"
const COMMAND_PLAN := "plan"
const COMMAND_IMPORT := "import"
## Not an importer command: the `command` of a failed or cancelled download.
const COMMAND_DOWNLOAD := "download"

const PROFILE := "client"

const UNITS_PLANNED_PHASE := "units_planned"
const UNIT_PHASE := "unit"
const UNIT_RUNNING := "running"
const UNIT_DONE := "done"
const UNIT_REUSED := "reused"
const UNIT_FAILED := "failed"
const UNIT_STATES: Array[String] = [UNIT_RUNNING, UNIT_DONE, UNIT_REUSED, UNIT_FAILED]

## The time left shown to the player changes at most this often.
const ETA_REFRESH_MSEC := 10000

## The step groups the screen counts, in the order it lists them. A unit kind not in
## `KIND_GROUPS` belongs to `GROUP_OTHER`.
const GROUP_PREPARE := "prepare"
const GROUP_GEOMETRY := "geometry"
const GROUP_VISUALS := "visuals"
const GROUP_LIGHTING := "lighting"
const GROUP_VISIBILITY := "visibility"
const GROUP_ROUTES := "routes"
const GROUP_ROUTE_CHECKS := "route_checks"
const GROUP_FINISH := "finish"
const GROUP_FILES := "files"
const GROUP_OTHER := "other"
const GROUP_ORDER: Array[String] = [GROUP_PREPARE, GROUP_GEOMETRY, GROUP_VISUALS, GROUP_LIGHTING,
	GROUP_VISIBILITY, GROUP_ROUTES, GROUP_ROUTE_CHECKS, GROUP_FINISH, GROUP_FILES, GROUP_OTHER]
const KIND_GROUPS := {
	"stage": GROUP_PREPARE, "survey": GROUP_PREPARE,
	"collision": GROUP_GEOMETRY, "play": GROUP_VISUALS, "light_grid": GROUP_LIGHTING,
	"visibility": GROUP_VISIBILITY, "trace": GROUP_ROUTES,
	"check": GROUP_ROUTE_CHECKS, "prune": GROUP_ROUTE_CHECKS,
	"pack": GROUP_FINISH, "verify": GROUP_FINISH, "spawn_survey": GROUP_FINISH, "record": GROUP_FINISH,
	"load": GROUP_FINISH,
	"images": GROUP_FILES, "audio": GROUP_FILES, "actor_facts": GROUP_FILES, "models": GROUP_FILES,
}

## Must equal `STORE_ROOT_MAX_CHARS` in `tools/content_importer/coordinator/store.py`; a test
## compares them.
const STORE_ROOT_MAX_CHARS := 96

const INPUT_CHOOSE_SOURCE := "choose_source"
const INPUT_IMPORTER_UNAVAILABLE := "importer_unavailable"
const INPUT_EVENT := "event_arrived"
const INPUT_RUN_ENDED := "run_ended"
const INPUT_START := "start"
const INPUT_CANCEL := "cancel"
const INPUT_RETRY := "retry"
const INPUT_CHOOSE_ANOTHER := "choose_another"
const INPUT_LEAVE := "leave"
const INPUT_RESTART := "restart"
const INPUT_DOWNLOAD := "download"
const INPUT_DOWNLOAD_ENDED := "download_ended"

## `{"kind": EFFECT_*, ...}`; only `run` carries more: `command`, `source`, `store`, `profile`,
## `run_id`, `report`.
const EFFECT_RUN := "run"
const EFFECT_DOWNLOAD := "download"
const EFFECT_CANCEL := "cancel"
const EFFECT_LEAVE := "leave"
const EFFECT_RESTART := "restart"

## The flow's own reasons; the others are the runner's, the stream's or the importer's.
const SOURCE_INVALID := "source_invalid"
const REPORT_UNREADABLE := "report_unreadable"
const REPORT_PATH_UNAVAILABLE := "report_path_unavailable"
const RUN_ID_INVALID := "run_id_invalid"
const RUN_ID_REUSED := "run_id_reused"
const STORE_PATH_TOO_LONG := "store_path_too_long"
const REASON_CANCELLED := "cancelled"
const IMPORTER_MISSING := "importer_missing"
const INVALID_REQUEST := "invalid_request"

## The download reasons that end it the same way a second time, because the same file comes
## again. They must spell the download adapter's `REASON_*` constants; a test holds them equal.
const DOWNLOAD_SOURCE_UNSET := "download_source_unset"
const DOWNLOAD_FOLDER_UNSAFE := "download_folder_unsafe"
const DOWNLOAD_TOO_LARGE := "download_too_large"
const DOWNLOAD_LACKS_GAME := "download_archive_lacks_game"
const DOWNLOAD_MEMBER_REJECTED := "download_member_rejected"

## Reasons for which a second try of the same command cannot end differently.
const NO_RETRY: Array[String] = [IMPORTER_MISSING, INVALID_REQUEST, REPORT_PATH_UNAVAILABLE,
	STORE_PATH_TOO_LONG, "package_modified", "unsupported_source", "invalid_arguments",
	"invalid_profile", "unknown_profile", "report_inside_source", "store_inside_source",
	"report_inside_store", DOWNLOAD_SOURCE_UNSET, DOWNLOAD_FOLDER_UNSAFE, DOWNLOAD_TOO_LARGE,
	DOWNLOAD_LACKS_GAME, DOWNLOAD_MEMBER_REJECTED]

## Nothing is known of what the run did to the store. `importer_not_started` is not here:
## nothing ran.
const UNTRUSTED_ENDINGS: Array[String] = [ContentImportEvents.IMPORTER_CRASHED,
	ContentImportEvents.TERMINAL_EVENT_MISMATCH, ContentImportEvents.EVENT_NOT_JSON,
	ContentImportEvents.EVENT_NOT_OBJECT, ContentImportEvents.EVENT_SCHEMA_UNKNOWN,
	ContentImportEvents.EVENT_FIELD_MISSING, ContentImportEvents.EVENT_RUN_ID_CHANGED,
	ContentImportEvents.EVENT_SEQUENCE_GAP, ContentImportEvents.EVENT_AFTER_TERMINAL,
	ContentImportEvents.TERMINAL_EVENT_INVALID]

var _store: String = ""
var _next_run_id: Callable
var _report_path_for: Callable
var _state: String = NEED_SOURCE
var _source: String = ""
var _command: String = ""
var _run_id: String = ""
var _report_path: String = ""
var _used_ids: Array[String] = []
var _progress: Dictionary = {}
var _terminal: Dictionary = {}
var _plan: Dictionary = {}
var _active_before: Dictionary = {}
var _failure: Dictionary = {}
var _result: Dictionary = {}
var _refusal: Dictionary = {}
var _blocked: bool = false
var _unchanged: bool = false
var _cancelled_command: String = ""
var _download_offered: bool = false
## unit id -> {"kind", "map", "weight", "state"}; state is "" while only planned.
var _units: Dictionary = {}
var _running_units: Array[String] = []
var _unit_totals: Dictionary = {}
var _units_seen: bool = false
var _first_finished: String = ""
var _eta_shown: float = -1.0
var _eta_shown_msec: int = 0


func _init(store_root: String, next_run_id: Callable, report_path_for: Callable) -> void:
	_store = store_root
	_next_run_id = next_run_id
	_report_path_for = report_path_for


func state() -> String:
	return _state


func source_folder() -> String:
	return _source


func store_path() -> String:
	return _store


func profile() -> String:
	return PROFILE


## The run that is going or went last; "" before the first.
func current_command() -> String:
	return _command


func run_ids() -> Array[String]:
	return _used_ids.duplicate()


func current_run_id() -> String:
	return _run_id


func current_report_path() -> String:
	return _report_path


## `{}` or `{"reason", "detail"}`: why the last folder was refused.
func refusal_info() -> Dictionary:
	return _refusal.duplicate()


## The last event only: `{"phase", "module_id", "asset_id", "node", "reason", "completed",
## "total"}`, each key present only when the event gave it.
func last_progress() -> Dictionary:
	return _progress.duplicate()


## -1.0 unless the last event gave both counts and they make a fraction: never invented.
func fraction() -> float:
	if not _progress.has("completed") or not _progress.has("total"):
		return -1.0
	var completed: int = _progress["completed"]
	var total: int = _progress["total"]
	if total <= 0 or completed < 0 or completed > total:
		return -1.0
	return float(completed) / float(total)


## `{}` before a plan.
func plan_summary() -> Dictionary:
	return _plan.duplicate(true)


## `{}` unless `failed` or `cancelled`. `report_path` is "" when no report was read; `retry`
## is whether a second try can end differently.
func failure_info() -> Dictionary:
	return _failure.duplicate()


## `{}` unless `done`. A value the run did not give is absent.
func result_info() -> Dictionary:
	return _result.duplicate()


## True only when the store had an active generation, the run's ending can be trusted, and its
## report does not say it activated anything.
func installed_unchanged() -> bool:
	return _unchanged and (_state == FAILED or _state == CANCELLED)


## Whether the store had an active generation when the plan was made.
func had_installation() -> bool:
	return String(_active_before.get("state", "")) == "ok"


func can_choose_source() -> bool:
	return _state == NEED_SOURCE


## Without an offer, `download` does nothing. Changes no state.
func set_download_offered(offered: bool) -> void:
	_download_offered = offered


func download_offered() -> bool:
	return _download_offered


func can_download() -> bool:
	return _state == NEED_SOURCE and _download_offered


func can_start() -> bool:
	return _state == PLANNED


func can_cancel() -> bool:
	return _state == INSPECTING or _state == PLANNING or _state == IMPORTING or _state == DOWNLOADING


func can_retry() -> bool:
	if _state == FAILED:
		return bool(_failure.get("retry", false))
	return _state == CANCELLED and _command != ""


func can_choose_another() -> bool:
	if _state == FAILED:
		return not _blocked
	return _state == PLANNED or _state == CANCELLED


func can_leave() -> bool:
	return _state != INSPECTING and _state != PLANNING and _state != IMPORTING and _state != CANCELLING \
		and _state != DOWNLOADING


func can_restart() -> bool:
	return _state == DONE


## `input` is an `INPUT_*` name.
func accepts(input: String) -> bool:
	match input:
		INPUT_CHOOSE_SOURCE:
			return can_choose_source()
		INPUT_IMPORTER_UNAVAILABLE:
			return _state == NEED_SOURCE and _source.is_empty() and _command.is_empty()
		INPUT_EVENT:
			return _is_running_state()
		INPUT_RUN_ENDED:
			return _is_running_state()
		INPUT_START:
			return can_start()
		INPUT_CANCEL:
			return can_cancel()
		INPUT_RETRY:
			return can_retry()
		INPUT_CHOOSE_ANOTHER:
			return can_choose_another()
		INPUT_LEAVE:
			return can_leave()
		INPUT_RESTART:
			return can_restart()
		INPUT_DOWNLOAD:
			return can_download()
		INPUT_DOWNLOAD_ENDED:
			return _is_downloading()
	return false


## What the text module needs to say the current state.
func facts() -> Dictionary:
	return {"command": _command, "source": _source, "store": _store, "plan": plan_summary(),
		"refusal": refusal_info(), "failure": failure_info(), "result": result_info(),
		"installed_unchanged": installed_unchanged(), "had_installation": had_installation()}


func has_units() -> bool:
	return _units_seen


## `{}` until a unit event has arrived. `percent` rounds down, so it is 100 only when finished.
func unit_progress() -> Dictionary:
	if not _units_seen:
		return {}
	var done := 0
	var reused := 0
	var weight_done := 0.0
	var weight_sum := 0.0
	var totals := {}
	var done_by_group := {}
	var failed: Array[Dictionary] = []
	for id: String in _units:
		var unit: Dictionary = _units[id]
		var group := group_of(String(unit["kind"]))
		totals[group] = int(totals.get(group, 0)) + 1
		weight_sum += float(unit["weight"])
		var state := String(unit["state"])
		if state == UNIT_DONE or state == UNIT_REUSED:
			done += 1
			weight_done += float(unit["weight"])
			done_by_group[group] = int(done_by_group.get(group, 0)) + 1
			if state == UNIT_REUSED:
				reused += 1
		elif state == UNIT_FAILED:
			failed.append(_unit_row(id))
	var groups: Array[Dictionary] = []
	for group: String in GROUP_ORDER:
		if totals.has(group):
			groups.append({"group": group, "done": int(done_by_group.get(group, 0)), "total": int(totals[group])})
	var running: Array[Dictionary] = []
	for id: String in _running_units:
		running.append(_unit_row(id))
	var units_done := int(_unit_totals.get("units_done", done))
	var units_total := int(_unit_totals.get("units_total", _units.size()))
	var shown_done := float(_unit_totals.get("weight_done", weight_done))
	var shown_total := float(_unit_totals.get("weight_total", weight_sum))
	var fraction := 0.0
	if shown_total > 0.0:
		fraction = clampf(shown_done / shown_total, 0.0, 1.0)
	elif units_total > 0:
		fraction = clampf(float(units_done) / float(units_total), 0.0, 1.0)
	return {"units_done": units_done, "units_total": units_total, "weight_done": shown_done,
		"weight_total": shown_total, "fraction": fraction, "percent": int(floor(fraction * 100.0)),
		"groups": groups, "running": running, "failed": failed, "reused": reused,
		"resuming": _first_finished == UNIT_REUSED and reused > 0, "eta_seconds": _eta_shown}


static func group_of(kind: String) -> String:
	return String(KIND_GROUPS.get(kind, GROUP_OTHER))


func _unit_row(id: String) -> Dictionary:
	var unit: Dictionary = _units[id]
	return {"unit": id, "kind": String(unit["kind"]), "map": String(unit["map"])}


func choose_source(path: String) -> Array[Dictionary]:
	if _state != NEED_SOURCE:
		return _none()
	var cleaned := SetupFields.clean_path(path)
	_refusal = {}
	if cleaned.is_empty():
		_refusal = {"reason": SOURCE_INVALID, "detail": "no folder was chosen"}
		return _none()
	if cleaned.contains("://") or not cleaned.is_absolute_path():
		_refusal = {"reason": SOURCE_INVALID,
			"detail": "'%s' is not the absolute path of a folder" % path}
		return _none()
	_source = cleaned
	if _store.length() > STORE_ROOT_MAX_CHARS:
		_blocked = true
		return _fail_now("", STORE_PATH_TOO_LONG,
			"the store path %s is %d characters long, over the %d an import allows" % [
				_store, _store.length(), STORE_ROOT_MAX_CHARS], -1, false)
	return _begin(COMMAND_INSPECT)


## Opens in `failed` with no retry and no other folder to choose. Only in a fresh `need_source`.
func importer_unavailable(reason: String, detail: String) -> Array[Dictionary]:
	if not accepts(INPUT_IMPORTER_UNAVAILABLE):
		return _none()
	_blocked = true
	return _fail_now("", reason, detail, -1, false)


## `now_msec` is any monotonic millisecond clock; -1 shows a new time left at once.
func event_arrived(event: Dictionary, now_msec: int = -1) -> Array[Dictionary]:
	if not _is_running_state():
		return _none()
	var phase := String(event.get("phase", ""))
	if phase == ContentImportEvents.TERMINAL_PHASE:
		_terminal = event.duplicate()
		return _none()
	if phase == UNITS_PLANNED_PHASE:
		_units_planned(event)
		return _none()
	if phase == UNIT_PHASE:
		_unit_event(event, now_msec)
		return _none()
	var seen := {"phase": phase}
	for key: String in ["module_id", "asset_id", "node", "reason"]:
		if typeof(event.get(key)) == TYPE_STRING and not String(event[key]).is_empty():
			seen[key] = String(event[key])
	var completed := SetupFields.whole_number(event.get("done"))
	if completed >= 0:
		seen["completed"] = completed
	var total := SetupFields.whole_number(event.get("total"))
	if total >= 0:
		seen["total"] = total
	_progress = seen
	return _none()


## `outcome` is `ContentImportEvents.outcome`'s; `report` is {} when none was read.
func run_ended(outcome: Dictionary, report: Dictionary = {}) -> Array[Dictionary]:
	if not _is_running_state():
		return _none()
	var was_cancelling := _state == CANCELLING
	var command := _cancelled_command if was_cancelling else _command
	var status := String(outcome.get("status", ""))
	if status == ContentImportEvents.STATUS_OK:
		if was_cancelling and command != COMMAND_IMPORT:
			_finish(CANCELLED, outcome, report, REASON_CANCELLED,
				"the %s step had finished when the cancel arrived, so nothing further was started"
				% command)
			return _none()
		match command:
			COMMAND_INSPECT:
				_progress = {}
				return _begin(COMMAND_PLAN)
			COMMAND_PLAN:
				return _plan_finished(outcome, report)
			COMMAND_IMPORT:
				_import_finished(report)
				return _none()
		return _none()
	if status == ContentImportEvents.STATUS_CANCELLED:
		_finish(CANCELLED, outcome, report)
		return _none()
	_finish(FAILED, outcome, report)
	return _none()


func start() -> Array[Dictionary]:
	if _state != PLANNED:
		return _none()
	return _begin(COMMAND_IMPORT)


## The final state comes with `run_ended` or `download_ended`.
func cancel() -> Array[Dictionary]:
	if not can_cancel():
		return _none()
	_cancelled_command = _command
	_state = CANCELLING
	return [{"kind": EFFECT_CANCEL}]


## The same command again, with a new run id.
func retry() -> Array[Dictionary]:
	if not can_retry():
		return _none()
	var command := String(_failure.get("command", ""))
	if command.is_empty():
		command = _command
	if command.is_empty():
		return _none()
	if command == COMMAND_DOWNLOAD:
		return _begin_download()
	return _begin(command)


func download() -> Array[Dictionary]:
	if not can_download():
		return _none()
	_refusal = {}
	return _begin_download()


## `outcome` is the adapter's `{"status", "reason", "detail", "folder"}`. An ok that arrives
## after a cancel is `cancelled`; its unpacked folder is found on the next visit.
func download_ended(outcome: Dictionary) -> Array[Dictionary]:
	if not _is_downloading():
		return _none()
	var was_cancelling := _state == CANCELLING
	var status := String(outcome.get("status", ""))
	if status == ContentImportEvents.STATUS_OK and not was_cancelling:
		_state = NEED_SOURCE
		_command = ""
		return choose_source(String(outcome.get("folder", "")))
	if status == ContentImportEvents.STATUS_OK:
		_finish(CANCELLED, {}, {}, REASON_CANCELLED,
			"the download had finished when the cancel arrived, so nothing further was started")
		return _none()
	if status == ContentImportEvents.STATUS_CANCELLED:
		_finish(CANCELLED, outcome, {})
		return _none()
	_finish(FAILED, outcome, {})
	return _none()


## Nothing of the old folder is kept.
func choose_another() -> Array[Dictionary]:
	if not can_choose_another():
		return _none()
	_reset_for_new_source()
	_state = NEED_SOURCE
	return _none()


func leave() -> Array[Dictionary]:
	if not can_leave():
		return _none()
	return [{"kind": EFFECT_LEAVE}]


func restart() -> Array[Dictionary]:
	if not can_restart():
		return _none()
	return [{"kind": EFFECT_RESTART}]


## Whether an importer run's events and end are expected.
func _is_running_state() -> bool:
	return _state == INSPECTING or _state == PLANNING or _state == IMPORTING \
		or (_state == CANCELLING and _cancelled_command != COMMAND_DOWNLOAD)


func _is_downloading() -> bool:
	return _state == DOWNLOADING or (_state == CANCELLING and _cancelled_command == COMMAND_DOWNLOAD)


## No run id: the importer is not involved.
func _begin_download() -> Array[Dictionary]:
	_command = COMMAND_DOWNLOAD
	_source = ""
	_progress = {}
	_terminal = {}
	_reset_units()
	_failure = {}
	_unchanged = false
	_cancelled_command = ""
	_state = DOWNLOADING
	return [{"kind": EFFECT_DOWNLOAD}]


static func _none() -> Array[Dictionary]:
	var nothing: Array[Dictionary] = []
	return nothing


static func _state_for(command: String) -> String:
	match command:
		COMMAND_INSPECT:
			return INSPECTING
		COMMAND_PLAN:
			return PLANNING
	return IMPORTING


func _reset_for_new_source() -> void:
	_source = ""
	_command = ""
	_run_id = ""
	_report_path = ""
	_progress = {}
	_terminal = {}
	_plan = {}
	_active_before = {}
	_failure = {}
	_result = {}
	_refusal = {}
	_unchanged = false
	_cancelled_command = ""
	_reset_units()


## A run that cannot be started (no valid fresh id, no safe report path) fails at once.
func _begin(command: String) -> Array[Dictionary]:
	_command = command
	_progress = {}
	_terminal = {}
	_reset_units()
	_failure = {}
	_unchanged = false
	_cancelled_command = ""
	var token := String(_next_run_id.call())
	if not SetupFields.valid_run_id(token):
		return _fail_now(command, RUN_ID_INVALID,
			"'%s' is not a run id the importer accepts" % token, -1, true)
	if _used_ids.has(token):
		return _fail_now(command, RUN_ID_REUSED, "the run id '%s' was used before in this visit" % token,
			-1, true)
	_used_ids.append(token)
	_run_id = token
	var report := String(_report_path_for.call(token, _source, _store))
	_report_path = report
	if report.is_empty():
		return _fail_now(command, REPORT_PATH_UNAVAILABLE,
			"there is no safe place to write the installer's report", -1, false)
	_state = _state_for(command)
	return [{"kind": EFFECT_RUN, "command": command, "source": _source, "store": _store,
		"profile": PROFILE, "run_id": token, "report": report}]


func _fail_now(command: String, reason: String, detail: String, exit_code: int,
		may_retry: bool) -> Array[Dictionary]:
	_state = FAILED
	_failure = {"reason": reason, "detail": detail, "exit_code": exit_code, "command": command,
		"report_path": "", "retry": may_retry and not NO_RETRY.has(reason)}
	return _none()


func _finish(ending: String, outcome: Dictionary, report: Dictionary, reason: String = "",
		detail: String = "") -> void:
	var code := String(outcome.get("reason", "")) if reason.is_empty() else reason
	var text := String(outcome.get("detail", "")) if detail.is_empty() else detail
	var command := _cancelled_command if not _cancelled_command.is_empty() else _command
	_state = ending
	_unchanged = _unchanged_claim(code, report)
	_failure = {"reason": code, "detail": text, "exit_code": int(outcome.get("exit_code", -1)),
		"command": command, "report_path": _report_path if not report.is_empty() else "",
		"retry": not NO_RETRY.has(code)}
	if ending == CANCELLED:
		_failure["retry"] = true
	_command = command
	_cancelled_command = ""


func _unchanged_claim(reason: String, report: Dictionary) -> bool:
	var before := _active_before
	if report.get("active_before") is Dictionary and not (report["active_before"] as Dictionary).is_empty():
		before = report["active_before"]
	if String(before.get("state", "")) != "ok":
		return false
	if UNTRUSTED_ENDINGS.has(reason):
		return false
	if report.get("result") is Dictionary and bool((report["result"] as Dictionary).get("activated", false)):
		return false
	return true


func _reset_units() -> void:
	_units = {}
	_running_units = []
	_unit_totals = {}
	_units_seen = false
	_first_finished = ""
	_eta_shown = -1.0
	_eta_shown_msec = 0


## A second one replaces the first.
func _units_planned(event: Dictionary) -> void:
	_reset_units()
	_units_seen = true
	var listed: Variant = event.get("units")
	if listed is Array:
		for item: Variant in listed:
			if not item is Dictionary:
				continue
			var row: Dictionary = item
			var id := SetupFields.text_field(row, "unit")
			if id.is_empty() or _units.has(id):
				continue
			_units[id] = SetupFields.new_unit(row)
	var total := SetupFields.non_negative(event.get("weight_total"))
	if total > 0.0:
		_unit_totals["weight_total"] = total
	_unit_totals["units_total"] = _units.size()


## A unit the plan did not list is added as it arrives.
func _unit_event(event: Dictionary, now_msec: int) -> void:
	var id := SetupFields.text_field(event, "unit")
	var state := SetupFields.text_field(event, "state")
	if id.is_empty() or not UNIT_STATES.has(state):
		return
	_units_seen = true
	if not _units.has(id):
		_units[id] = SetupFields.new_unit(event)
	var unit: Dictionary = _units[id]
	unit["state"] = state
	if state == UNIT_RUNNING:
		if not _running_units.has(id):
			_running_units.append(id)
	else:
		_running_units.erase(id)
		if _first_finished.is_empty() and state != UNIT_FAILED:
			_first_finished = state
	for key: String in ["units_done", "units_total"]:
		var count := SetupFields.whole_number(event.get(key))
		if count >= 0:
			_unit_totals[key] = count
	for key: String in ["weight_done", "weight_total"]:
		var amount := SetupFields.non_negative(event.get(key))
		if amount >= 0.0:
			_unit_totals[key] = amount
	_note_eta(SetupFields.non_negative(event.get("eta_seconds")), now_msec)


## A new estimate replaces the shown one only after `ETA_REFRESH_MSEC`; no estimate (null)
## takes the line away at once.
func _note_eta(seconds: float, now_msec: int) -> void:
	if seconds < 0.0:
		_eta_shown = -1.0
		return
	if _eta_shown < 0.0 or now_msec < 0 or now_msec - _eta_shown_msec >= ETA_REFRESH_MSEC:
		_eta_shown = seconds
		_eta_shown_msec = maxi(now_msec, 0)


func _plan_finished(outcome: Dictionary, report: Dictionary) -> Array[Dictionary]:
	var summary := SetupFields.summarise_plan(report)
	if summary.is_empty():
		_command = COMMAND_PLAN
		_state = FAILED
		_failure = {"reason": REPORT_UNREADABLE,
			"detail": "the planning run finished, but its report holds no usable plan",
			"exit_code": int(outcome.get("exit_code", 0)), "command": COMMAND_PLAN,
			"report_path": "", "retry": true}
		return _none()
	_plan = summary
	var before: Variant = report.get("active_before")
	_active_before = (before as Dictionary).duplicate() if before is Dictionary else {}
	_progress = {}
	_state = PLANNED
	return _none()


func _import_finished(report: Dictionary) -> void:
	var found := {}
	var section: Variant = report.get("result")
	var source: Dictionary = section if section is Dictionary else {}
	if typeof(source.get("generation_id")) != TYPE_STRING:
		source = _terminal
	if typeof(source.get("generation_id")) == TYPE_STRING and not String(source["generation_id"]).is_empty():
		found["generation_id"] = String(source["generation_id"])
	if typeof(source.get("activated")) == TYPE_BOOL:
		found["activated"] = bool(source["activated"])
	if typeof(source.get("generation_reused")) == TYPE_BOOL:
		found["generation_reused"] = bool(source["generation_reused"])
	_result = found
	_failure = {}
	_state = DONE
