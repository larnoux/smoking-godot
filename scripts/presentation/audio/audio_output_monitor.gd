# SPDX-License-Identifier: GPL-2.0-or-later
extends Node
## Reports a run whose sounds never reach the player, telling a dead output device from
## banks that dispatched nothing, from a listener far from every source, and from an
## owner whose own weapon (the one non-positional voice) never sounded. It plays and
## silences nothing: it prints one error when counters and the Master peak meter disagree.
## A hidden-desktop run (Dummy driver plus SMOKING_HIDDEN_RUN=1) turns off only the
## "no driver" check: the Dummy driver still mixes and drives the peak meter.

const SourceAttenuation = preload("res://scripts/presentation/audio/source_attenuation.gd")
const DevSwitches = preload("res://scripts/adapters/settings/dev_switches.gd")
const HIDDEN_RUN_ENV := DevSwitches.HIDDEN_RUN

const HEARD_PEAK_DB := -100.0
## A bus at or under this is a mistake rather than a quiet mix.
const SILENCED_BUS_DB := -60.0
## Past this the source curve is exactly silent.
const EARSHOT_METRES := SourceAttenuation.MAX_UNITS / SourceAttenuation.UNITS_PER_METRE + SourceAttenuation.GRACE_UNITS / SourceAttenuation.UNITS_PER_METRE
## Distant samples, none near, before a silence report adds distance. A sample is a
## bank's last position at a poll, not one sound.
const OUT_OF_EARSHOT_LIMIT := 8
const GRACE_MS := 5000
## The owner's equip cue plays once they have a loadout: silence this long means they have none.
const OWNER_SILENT_MS := 15000
const POLL_MS := 250

var peak_db := -200.0
var heard := false
var dispatched := 0
var out_of_earshot := 0
var in_earshot := 0
var owner_heard := false
## One line, not one per frame.
var reported := false
## Empty when the output looks usable.
var device_fault := ""
## Printed by a silent hidden run instead of a device fault.
var silent_run_note := ""

## Read in _ready; null means the real flag, display server and driver. A suite sets
## them instead of changing the process environment later suites inherit.
var hidden_run_override: Variant = null
var display_name_override: Variant = null
var driver_name_override: Variant = null

static var _hidden_run_known := false
static var _hidden_run := false

var _banks: Array[Node] = []
var _owner_banks: Array[Node] = []
var _seen: Dictionary = {}
var _last_positional_sample: Dictionary = {}
var _poll_ms := 0.0
## Sampled time, not wall clock, so a suite can step the grace period.
var _elapsed_ms := 0.0
var _first_dispatch_ms := -1.0


func _ready() -> void:
	# A paused match still mixes, and a pause is exactly when someone looks.
	process_mode = Node.PROCESS_MODE_ALWAYS
	device_fault = _device_fault()
	if not device_fault.is_empty():
		reported = true
		push_error("[audio] %s (%s)" % [device_fault, describe_output()])
	elif not silent_run_note.is_empty():
		print(silent_run_note)


static func is_hidden_run() -> bool:
	if not _hidden_run_known:
		_hidden_run = DevSwitches.flag(DevSwitches.HIDDEN_RUN)
		_hidden_run_known = true
	return _hidden_run


## A bank carries a `dispatched` counter, directly or in `get_diagnostics()`; one with
## `last_position` also has its distance from the listener sampled.
func watch(bank: Node) -> void:
	if is_instance_valid(bank) and not _banks.has(bank):
		_banks.append(bank)


func watch_owner(bank: Node) -> void:
	watch(bank)
	if is_instance_valid(bank) and not _owner_banks.has(bank):
		_owner_banks.append(bank)


func describe_output() -> String:
	if AudioServer.get_bus_count() < 1:
		return "driver=%s device=%s buses=0" % [AudioServer.get_driver_name(), AudioServer.get_output_device()]
	return "driver=%s device=%s mix_rate=%.0f buses=%d bus0=%s volume=%.1fdB mute=%s" % [
		AudioServer.get_driver_name(),
		AudioServer.get_output_device(),
		AudioServer.get_mix_rate(),
		AudioServer.get_bus_count(),
		AudioServer.get_bus_name(0),
		AudioServer.get_bus_volume_db(0),
		str(AudioServer.is_bus_mute(0)),
	]


func get_diagnostics() -> Dictionary:
	return {
		"peak_db": peak_db,
		"heard": heard,
		"dispatched": dispatched,
		"in_earshot": in_earshot,
		"out_of_earshot": out_of_earshot,
		"owner_heard": owner_heard,
		"listener_position": SourceAttenuation.listener_of(self),
		"last_positional_sample": _last_positional_sample.duplicate(),
		"reported": reported,
		"fault": fault(),
		"output": describe_output(),
	}


## The error line's sentence, or "". A dead output explains everything else, so it
## comes first; then the most specific answer.
func fault() -> String:
	if not device_fault.is_empty():
		return device_fault
	if _owner_silent():
		return "%d sounds into the match the owner's own weapon has still made none: this client never got a loadout" % dispatched
	if dispatched > 0 and not heard and _since_first_dispatch_ms() >= GRACE_MS:
		var silence := "%d sounds dispatched, nothing reached the Master bus" % dispatched
		if in_earshot == 0 and out_of_earshot >= OUT_OF_EARSHOT_LIMIT:
			silence += "; %d sampled bank positions were beyond %d m (listener %s, last source %s); distance alone cannot establish listener placement" % [out_of_earshot, int(EARSHOT_METRES), str(_last_positional_sample.get("listener_position")), str(_last_positional_sample.get("source_position"))]
		return silence
	return ""


## Public so a suite can step it without real frames.
func sample(delta_ms: float) -> void:
	if AudioServer.get_bus_count() > 0:
		peak_db = maxf(peak_db, maxf(AudioServer.get_bus_peak_volume_left_db(0, 0), AudioServer.get_bus_peak_volume_right_db(0, 0)))
		heard = heard or peak_db > HEARD_PEAK_DB
	_elapsed_ms += delta_ms
	_poll_ms += delta_ms
	if _poll_ms < POLL_MS:
		return
	_poll_ms = 0.0
	_poll_banks()
	if reported:
		return
	var complaint: String = fault()
	if complaint.is_empty():
		return
	reported = true
	push_error("[audio] %s (peak %.1f dB, %s)" % [complaint, peak_db, describe_output()])


func _process(delta: float) -> void:
	sample(delta * 1000.0)


func _poll_banks() -> void:
	var listener: Variant = SourceAttenuation.listener_of(self)
	var total := 0
	for bank: Node in _banks:
		if not is_instance_valid(bank):
			continue
		var count: int = _dispatched_by(bank)
		total += count
		if count <= int(_seen.get(bank.get_instance_id(), 0)):
			continue
		_seen[bank.get_instance_id()] = count
		var at: Variant = bank.get("last_position")
		if listener == null or not (at is Vector3) or (at as Vector3).is_zero_approx():
			continue
		var distance: float = (at as Vector3).distance_to(listener as Vector3)
		_last_positional_sample = {
			"bank": str(bank.get_path()),
			"dispatch_count": count,
			"listener_position": listener,
			"source_position": at,
			"distance_metres": distance,
		}
		if distance > EARSHOT_METRES:
			out_of_earshot += 1
		else:
			in_earshot += 1
	if total > dispatched and _first_dispatch_ms < 0.0:
		_first_dispatch_ms = _elapsed_ms
	dispatched = maxi(dispatched, total)
	for bank: Node in _owner_banks:
		if is_instance_valid(bank) and _dispatched_by(bank) > 0:
			# Sticky: a bank's own counter goes back to zero on a death or a
			# weapon change, and that is not the same as never having sounded.
			owner_heard = true


## -1 before the first dispatch.
func _since_first_dispatch_ms() -> float:
	return -1.0 if _first_dispatch_ms < 0.0 else _elapsed_ms - _first_dispatch_ms


func _owner_silent() -> bool:
	return not _owner_banks.is_empty() and not owner_heard and dispatched > 0 \
		and _since_first_dispatch_ms() >= OWNER_SILENT_MS


func _device_fault() -> String:
	silent_run_note = ""
	if AudioServer.get_bus_count() < 1:
		return "no audio bus: nothing can be mixed"
	# Headless is meant to be silent; a windowed run on Dummy has lost its device,
	# unless the hidden-desktop runner asked for Dummy.
	var display_name: String = str(display_name_override) if display_name_override != null else DisplayServer.get_name()
	var driver_name: String = str(driver_name_override) if driver_name_override != null else AudioServer.get_driver_name()
	if display_name != "headless" and driver_name == "Dummy":
		var hidden_run: bool = bool(hidden_run_override) if hidden_run_override != null else is_hidden_run()
		if not hidden_run:
			return "no audio driver in a run with a window: the output device did not open"
		silent_run_note = "[audio] silent hidden run: %s=1, driver=Dummy, device check off (Dummy still mixes, bus checks stay on)" % HIDDEN_RUN_ENV
	if AudioServer.is_bus_mute(0):
		return "the Master bus is muted"
	if AudioServer.get_bus_volume_db(0) <= SILENCED_BUS_DB:
		return "the Master bus is turned down to silence"
	return ""


func _dispatched_by(bank: Node) -> int:
	var direct: Variant = bank.get("dispatched")
	if direct is int:
		return direct
	if bank.has_method("get_diagnostics"):
		var diagnostics: Variant = bank.call("get_diagnostics")
		if diagnostics is Dictionary:
			return int((diagnostics as Dictionary).get("dispatched", 0))
	return 0
