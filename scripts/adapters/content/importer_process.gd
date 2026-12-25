# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Run the importer by absolute path. Drain both pipes without blocking so the child can
## finish. Report completion only after both streams close and the process exits.

const ContentImportEvents := preload("res://scripts/domain/content/content_import_events.gd")

const IMPORTER_ARGUMENT := "--content-importer"
const CONTROL_FLAG := "--control-stdin"
const CANCEL_LINE := "cancel"
const PACKAGE_FOLDER := "SmokinGunsContent"
const PACKAGE_EXECUTABLE := "SmokinGunsContent.exe"

const INVALID_REQUEST := "invalid_request"
const IMPORTER_MISSING := "importer_missing"
const IMPORTER_NOT_STARTED := "importer_not_started"

## `close()` waits this long for a child whose input was closed, then again after killing it.
const CLOSE_WAIT_MSEC := 5000
const KILL_WAIT_MSEC := 5000
const WAIT_STEP_MSEC := 5
## A reader thread's sleep when its pipe has nothing.
const IDLE_MSEC := 10
const READ_BYTES := 65536

## The characters that make the engine wrap a Windows argument in double quotes, found by
## sending every printable ASCII character.
const ENGINE_QUOTES_ON := " !&'()+,;=[]^`{}~"

## The only platform whose command line the engine builds as one string.
const WINDOWS_PLATFORM := "Windows"

var _run: Run = null
var _reader: ContentImportEvents = null
var _outcome: Dictionary = {}
var _launched: bool = false


## A separate object because a script method can no longer be called on an object being freed:
## the owner's `_notification` reaches `shutdown()` through it. The threads touch only what is
## behind the mutex.
class Run extends RefCounted:
	var pid: int = -1
	var io_pipe: FileAccess = null
	var err_pipe: FileAccess = null
	var closed: bool = false
	var _out_thread: Thread = null
	var _err_thread: Thread = null
	var _mutex := Mutex.new()
	var _lines: Array = []
	var _out_ended: bool = false
	var _err_ended: bool = false
	var _stopping: bool = false


	## "" when it started, else why not; nothing is left running then.
	func begin(program: String, arguments: PackedStringArray) -> String:
		var info := OS.execute_with_pipe(program, arguments, false)
		if info.is_empty() or not info.has("pid") or not info.has("stdio") or not info.has("stderr"):
			return "the operating system did not start '%s'" % program
		pid = int(info["pid"])
		io_pipe = info["stdio"]
		err_pipe = info["stderr"]
		_out_thread = Thread.new()
		_err_thread = Thread.new()
		if _out_thread.start(pump.bind(io_pipe, true)) != OK \
				or _err_thread.start(pump.bind(err_pipe, false)) != OK:
			shutdown()
			return "a reader thread could not be started for '%s'" % program
		return ""


	## Thread body. Whether the child runs is asked before each round of reads, so an empty round
	## after the child was seen gone has read everything it wrote. Once the owner is closing,
	## nothing is read and what had arrived is dropped.
	func pump(file: FileAccess, is_stdout: bool) -> void:
		var pending := PackedByteArray()
		while true:
			var running := child_running()
			var received := false
			while not _is_stopping():
				var chunk := _read(file)
				if chunk.is_empty():
					break
				received = true
				var from := pending.size()
				pending.append_array(chunk)
				var start := 0
				var newline := pending.find(10, from)
				while newline >= 0:
					_push(is_stdout, pending.slice(start, newline).get_string_from_utf8().rstrip("\r"))
					start = newline + 1
					newline = pending.find(10, start)
				if start > 0:
					pending = pending.slice(start)
			if _is_stopping():
				break
			if not running and not received:
				if not pending.is_empty():
					_push(is_stdout, pending.get_string_from_utf8().rstrip("\r"))
				break
			if not received:
				OS.delay_msec(IDLE_MSEC)
		_mutex.lock()
		if is_stdout:
			_out_ended = true
		else:
			_err_ended = true
		_mutex.unlock()


	## One step, so an ended flag read here means every line of that pipe is already in `lines`.
	func take() -> Dictionary:
		_mutex.lock()
		var taken := {"lines": _lines, "out_ended": _out_ended, "err_ended": _err_ended}
		_lines = []
		_mutex.unlock()
		return taken


	func child_running() -> bool:
		return pid > 0 and OS.is_process_running(pid)


	func shutdown() -> void:
		if closed:
			return
		closed = true
		_mutex.lock()
		_stopping = true
		_mutex.unlock()
		# The readers leave at their next round now that the owner is closing; join them first so
		# nothing reads a pipe that is being closed.
		for thread: Thread in [_out_thread, _err_thread]:
			if thread != null and thread.is_started():
				thread.wait_to_finish()
		if child_running():
			# The end of the child's input; with `--control-stdin` that is a cancellation.
			_close_pipe(io_pipe)
			if not _wait_for_exit(CLOSE_WAIT_MSEC):
				OS.kill(pid)
				_wait_for_exit(KILL_WAIT_MSEC)
		_close_pipe(io_pipe)
		_close_pipe(err_pipe)


	func _close_pipe(file: FileAccess) -> void:
		if file != null and file.is_open():
			file.close()


	func _read(file: FileAccess) -> PackedByteArray:
		if not file.is_open():
			return PackedByteArray()
		return file.get_buffer(READ_BYTES)


	func _wait_for_exit(msec: int) -> bool:
		var deadline := Time.get_ticks_msec() + msec
		while OS.is_process_running(pid):
			if Time.get_ticks_msec() >= deadline:
				return false
			OS.delay_msec(WAIT_STEP_MSEC)
		return true


	func _is_stopping() -> bool:
		_mutex.lock()
		var value := _stopping
		_mutex.unlock()
		return value


	func _push(is_stdout: bool, line: String) -> void:
		_mutex.lock()
		_lines.append([is_stdout, line])
		_mutex.unlock()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _run != null:
		_run.shutdown()


## With no search: `--content-importer` among `user_arguments`, else the packaged importer
## beside `executable_path`.
static func locate(executable_path: String, user_arguments: PackedStringArray) -> Dictionary:
	var found := 0
	var value := ""
	var i := 0
	while i < user_arguments.size():
		var argument := user_arguments[i]
		if argument == IMPORTER_ARGUMENT:
			found += 1
			if i + 1 >= user_arguments.size():
				return _refusal(INVALID_REQUEST, "%s has no value" % IMPORTER_ARGUMENT)
			value = user_arguments[i + 1]
			i += 1
		elif argument.begins_with(IMPORTER_ARGUMENT + "="):
			found += 1
			value = argument.substr(IMPORTER_ARGUMENT.length() + 1)
		i += 1
		if found > 1:
			return _refusal(INVALID_REQUEST, "%s is given more than once" % IMPORTER_ARGUMENT)
	var path := ""
	if found == 0:
		var base := executable_path.replace("\\", "/")
		if base.is_empty() or not base.is_absolute_path() or base.contains("://"):
			return _refusal(IMPORTER_MISSING, "the game's own path is not known, so the packaged "
				+ "importer cannot be found")
		path = base.get_base_dir().path_join(PACKAGE_FOLDER).path_join(PACKAGE_EXECUTABLE)
	else:
		path = value.replace("\\", "/")
		if path.is_empty():
			return _refusal(INVALID_REQUEST, "%s has an empty value" % IMPORTER_ARGUMENT)
		if path.contains("://") or not path.is_absolute_path():
			return _refusal(INVALID_REQUEST, "%s must be an absolute path, not '%s'" % [
				IMPORTER_ARGUMENT, value])
		while path.length() > 1 and path.ends_with("/") and not path.ends_with(":/"):
			path = path.substr(0, path.length() - 1)
	if not FileAccess.file_exists(path):
		return _refusal(IMPORTER_MISSING, "there is no importer at '%s'" % path)
	return {"ok": true, "path": path}


## Paths are passed as given: no quoting, no shell.
static func inspect_arguments(source: String, report: String = "") -> PackedStringArray:
	var arguments := PackedStringArray(["inspect", "--source", source])
	_append_option(arguments, "--report", report)
	arguments.append(CONTROL_FLAG)
	return arguments


static func plan_arguments(source: String, store: String, profile: String,
		report: String = "") -> PackedStringArray:
	var arguments := PackedStringArray(["plan", "--source", source, "--store", store,
		"--profile", profile])
	_append_option(arguments, "--report", report)
	arguments.append(CONTROL_FLAG)
	return arguments


static func import_arguments(source: String, store: String, profile: String, run_id: String = "",
		report: String = "") -> PackedStringArray:
	var arguments := PackedStringArray(["import", "--source", source, "--store", store,
		"--profile", profile])
	_append_option(arguments, "--run-id", run_id)
	_append_option(arguments, "--report", report)
	arguments.append(CONTROL_FLAG)
	return arguments


## What to hand `OS.execute_with_pipe` so the child reads exactly `arguments`. On Windows the
## engine wraps some arguments in quotes and escapes nothing, so this escapes for the child's
## parser and refuses an argument it cannot carry intact. Elsewhere it returns them unchanged.
static func command_line_arguments(arguments: PackedStringArray,
		platform: String = OS.get_name()) -> Dictionary:
	if platform != WINDOWS_PLATFORM:
		return {"ok": true, "arguments": arguments}
	var prepared := PackedStringArray()
	for index in arguments.size():
		var argument := arguments[index]
		var wrapped := false
		for position in argument.length():
			if ENGINE_QUOTES_ON.contains(argument[position]):
				wrapped = true
				break
		if not wrapped and (argument.is_empty() or argument.contains("\t")):
			return _not_started("argument %d is empty or holds a tab, which the operating system's "
				% index + "command line cannot carry intact")
		prepared.append(_escaped(argument, wrapped))
	return {"ok": true, "arguments": prepared}


## Returns at once. A run can be started once on an instance.
func start(program: String, arguments: PackedStringArray) -> Dictionary:
	if _launched:
		return _not_started("this runner was started already")
	_launched = true
	var failure := ""
	if program.contains("://") or not program.is_absolute_path():
		failure = "the program must be an absolute path, not '%s'" % program
	elif not FileAccess.file_exists(program):
		failure = "there is no program at '%s'" % program
	var run := Run.new()
	if failure.is_empty():
		var prepared := command_line_arguments(arguments)
		if prepared["ok"]:
			failure = run.begin(program, prepared["arguments"])
		else:
			failure = String(prepared["detail"])
	if not failure.is_empty():
		_outcome = ContentImportEvents.outcome(false, {}, {}, -1)
		_outcome["detail"] = failure
		return _not_started(failure)
	_run = run
	_reader = ContentImportEvents.new()
	return {"ok": true}


## Main thread, every frame: `{"kind": "event", "event"}` or `{"kind": "diagnostic", "text"}`
## items, in order. A refused line gives nothing; the outcome says why.
func poll() -> Array[Dictionary]:
	var items: Array[Dictionary] = []
	if _run == null or _run.closed:
		return items
	var taken := _run.take()
	for entry: Array in taken["lines"]:
		if entry[0]:
			if not _outcome.is_empty():
				continue
			var accepted := _reader.accept_line(String(entry[1]))
			if accepted["ok"]:
				items.append({"kind": "event", "event": accepted["event"]})
		else:
			items.append({"kind": "diagnostic", "text": String(entry[1])})
	if _outcome.is_empty() and taken["out_ended"] and taken["err_ended"] and not _run.child_running():
		_outcome = ContentImportEvents.outcome(true, _reader.stream_error(),
			_reader.terminal_event(), OS.get_process_exit_code(_run.pid))
	return items


func is_running() -> bool:
	return _run != null and not _run.closed and _outcome.is_empty()


## `{}` until the run's outcome is known; a failed start has it at once.
func outcome() -> Dictionary:
	return _outcome.duplicate()


## The importer ends the run itself; keep polling for the outcome.
func request_cancel() -> bool:
	if not is_running() or not _run.io_pipe.is_open() or not _run.child_running():
		return false
	var wrote := _run.io_pipe.store_string(CANCEL_LINE + "\n")
	_run.io_pipe.flush()
	return wrote


## Last resort, by pid; `poll()` then gives the outcome `importer_crashed`.
func kill() -> void:
	if _run != null and not _run.closed and _run.child_running():
		OS.kill(_run.pid)


## Also called when the object is freed. A running child sees its input end, which cancels it,
## and is killed after `CLOSE_WAIT_MSEC`. An outcome already known stays.
func close() -> void:
	if _run != null:
		_run.shutdown()


## -1 before a successful start.
func pid() -> int:
	return _run.pid if _run != null else -1


static func _escaped(argument: String, wrapped: bool) -> String:
	var text := ""
	var backslashes := 0
	for position in argument.length():
		var character := argument[position]
		if character == "\\":
			backslashes += 1
			continue
		if character == "\"":
			text += "\\".repeat(backslashes * 2) + "\\\""
		else:
			text += "\\".repeat(backslashes) + character
		backslashes = 0
	return text + "\\".repeat(backslashes * 2 if wrapped else backslashes)


static func _append_option(arguments: PackedStringArray, name: String, value: String) -> void:
	if not value.is_empty():
		arguments.append(name)
		arguments.append(value)


static func _refusal(reason: String, detail: String) -> Dictionary:
	return {"ok": false, "reason": reason, "detail": detail}


static func _not_started(detail: String) -> Dictionary:
	return _refusal(IMPORTER_NOT_STARTED, detail)
