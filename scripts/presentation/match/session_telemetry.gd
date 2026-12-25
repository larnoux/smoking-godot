extends Node
## Whole-session frame telemetry, armed by `--profile-session`: one segment per gate the app
## passes through, and a spike log of every frame slower than SPIKE_MS.

const ROOT := "res://work/profiles"
const SPIKE_MS: float = 25.0
const MAX_SPIKES_PER_SEGMENT: int = 400
const SPIKE_SECTIONS: int = 6
const SPIKE_SECTION_MIN_MS: float = 0.5
## Too frequent to explain a hitch on their own; counted, not listed per spike.
const QUIET_EVENTS: Array[String] = ["stride", "water", "projectile_segment"]
const GATES := {
	# "gameplay" is the settings page of that name, not play: play is "playing".
	"main": "menu", "setup": "menu", "graphics": "menu", "settings": "menu", "audio": "menu", "gameplay": "menu",
	"loading": "loading", "playing": "gameplay", "paused": "paused", "results": "results",
}

## Returns the app's current screen name; the gate is derived from it.
var screen_source: Callable
## Returns the live MultiMatchSession during a match, or null.
var match_source: Callable
## Returns what the screen is doing within its gate (the loading stage), or "".
var stage_source: Callable
var directory: String = ""

var _report: RefCounted
var _segments: Array[Dictionary] = []
var _segment: Dictionary = {}
var _last_usec: int = 0
var _pending_spike: Dictionary = {}
var _events: Array = []
var _event_counts: Dictionary = {}
var _connected_match: Object
var _started: String = ""
var _shown_stage: String = ""


func _ready() -> void:
	name = "SessionTelemetry"
	process_mode = Node.PROCESS_MODE_ALWAYS
	# After the overlay (PerformanceOverlay.PROFILER_PRIORITY), which marks the frame.
	process_priority = 1001
	_started = Time.get_datetime_string_from_system(false, false).replace(":", "").replace("-", "").replace("T", "-")
	directory = "%s/session-%s" % [ROOT, _started]
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(directory))
	_report = FrameProfileReport.new()
	FrameProfiler.set_enabled(true)
	EngineFrameMetrics.enable_render_timing(get_viewport())
	print("SESSION_TELEMETRY %s" % ProjectSettings.globalize_path(directory))


func _process(_delta: float) -> void:
	# The overlay disarms the profiler when it is hidden or set back to summary.
	if not FrameProfiler.enabled:
		FrameProfiler.set_enabled(true)
	if not EngineFrameMetrics.render_timing_enabled():
		EngineFrameMetrics.enable_render_timing(get_viewport())
	var now: int = Time.get_ticks_usec()
	var gate: String = _gate()
	_follow_match()
	# The frame that crosses a gate did the previous gate's closing work (a match
	# being entered, a session being released), so it is recorded there first.
	if not _segment.is_empty() and _last_usec != 0:
		_record_frame(now)
	_last_usec = now
	if _segment.is_empty() or gate != str(_segment.gate):
		_close_segment()
		_open_segment(gate)
		# Writing the previous segment is this recorder's own cost, not the game's.
		_last_usec = Time.get_ticks_usec()


func _record_frame(now: int) -> void:
	var wall: float = float(now - _last_usec) / 1000.0
	# The loading screen's stage before and after a slow frame brackets the work
	# that blocked it.
	var stage_before: String = _shown_stage
	_shown_stage = str(stage_source.call()) if stage_source.is_valid() else ""
	var sample: Dictionary = EngineFrameMetrics.sample()
	_report.call("observe", EngineFrameMetrics.frame_budget(sample, wall, FrameProfiler.attributed_ms()), wall)
	_segment.physics_ticks = int(_segment.physics_ticks) + FrameProfiler.physics_ticks_last_frame()
	_segment.worst_physics_ticks = maxi(int(_segment.worst_physics_ticks), FrameProfiler.physics_ticks_last_frame())
	# A slow gap holds the previous frame's process and render, published last
	# frame, and this frame's physics, published now: a spike is completed a frame
	# later with the sections of both.
	if not _pending_spike.is_empty():
		_merge_sections(_pending_spike, _slow_sections())
		_add_spike(_pending_spike)
		_pending_spike = {}
	while not _events.is_empty() and now - int(_events[0][0]) > 1_000_000:
		_events.pop_front()
	if wall < SPIKE_MS:
		return
	var recent: Dictionary = {}
	for entry: Array in _events:
		if now - int(entry[0]) <= int(wall * 1000.0) + 20_000:
			recent[entry[1]] = int(recent.get(entry[1], 0)) + 1
	_pending_spike = {
		"at_s": snappedf(float(now - int(_segment.started_usec)) / 1_000_000.0, 0.01),
		"wall_ms": snappedf(wall, 0.01),
		"physics_ticks": FrameProfiler.physics_ticks_last_frame(),
		"render_cpu_ms": snappedf(EngineFrameMetrics.render_cpu_ms(), 0.01),
		"render_gpu_ms": snappedf(EngineFrameMetrics.render_gpu_ms(), 0.01),
		"sections": _slow_sections(),
		"events": recent,
	}
	if not stage_before.is_empty() or not _shown_stage.is_empty():
		_pending_spike.stage = "%s -> %s" % [stage_before, _shown_stage]


func _exit_tree() -> void:
	_close_segment()


## Closes the running segment by hand, for a caller that is about to quit.
func finish() -> void:
	_close_segment()


func _gate() -> String:
	var screen: String = str(screen_source.call()) if screen_source.is_valid() else "main"
	return str(GATES.get(screen, screen))


func _open_segment(gate: String) -> void:
	_report.call("reset")
	_report.set("label", gate)
	FrameProfiler.reset_window()
	_pending_spike = {}
	_event_counts = {}
	_events.clear()
	_segment = {
		"index": _segments.size() + 1, "gate": gate, "started_usec": Time.get_ticks_usec(),
		"started_s": snappedf(float(Time.get_ticks_usec()) / 1_000_000.0, 0.01),
		"physics_ticks": 0, "worst_physics_ticks": 0, "spikes": [], "spikes_dropped": 0,
	}


func _close_segment() -> void:
	if _segment.is_empty():
		return
	var closing: Dictionary = _segment
	_segment = {}
	if not _pending_spike.is_empty():
		closing.spikes.append(_pending_spike)
		_pending_spike = {}
	var frames: int = int(_report.call("frames"))
	var seconds: float = float(Time.get_ticks_usec() - int(closing.started_usec)) / 1_000_000.0
	if frames == 0 and seconds < 0.5:
		return
	closing.erase("started_usec")
	closing.seconds = snappedf(seconds, 0.01)
	closing.frames = frames
	closing.mean_ms = float(_report.call("mean_wall_ms"))
	closing.p50_ms = float(_report.call("percentile_ms", 0.5))
	closing.p95_ms = float(_report.call("percentile_ms", 0.95))
	closing.p99_ms = float(_report.call("percentile_ms", 0.99))
	closing.worst_ms = float(_report.call("percentile_ms", 1.0))
	closing.physics_hz = float(closing.physics_ticks) / seconds if seconds > 0.0 else 0.0
	closing.script_ms = float(_report.call("average_ms", "script_ms"))
	closing.render_ms = float(_report.call("average_ms", "render_cpu_ms"))
	closing.other_ms = float(_report.call("average_ms", "other_ms"))
	closing.gpu_ms = float(_report.call("average_ms", "render_gpu_ms"))
	closing.events = _event_counts.duplicate()
	var basename: String = "%02d-%s" % [int(closing.index), str(closing.gate)]
	closing.report = str(_report.call("write_to", directory, basename, EngineFrameMetrics.sample(), {
		"segment": "%s, %.1f s" % [closing.gate, seconds],
		"physics tick rate configured": str(Engine.physics_ticks_per_second),
	})).get_file()
	_segments.append(closing)
	_write_summary()


## Listens to the match while one is live, so gameplay spikes carry what happened.
func _follow_match() -> void:
	var live: Object = match_source.call() if match_source.is_valid() else null
	if live == _connected_match:
		return
	if is_instance_valid(_connected_match) and _connected_match.is_connected("combat_event", _on_combat_event):
		_connected_match.disconnect("combat_event", _on_combat_event)
	_connected_match = live
	if live != null and live.has_signal("combat_event"):
		live.connect("combat_event", _on_combat_event)
		if live.has_signal("participant_respawned"):
			live.connect("participant_respawned", _on_respawned)


func _on_combat_event(event: Dictionary) -> void:
	FrameProfiler.begin(&"emit/telemetry")
	var kind: String = str(event.get("kind", ""))
	if kind == "weapon":
		kind = "weapon:" + str((event.get("event", {}) as Dictionary).get("kind", ""))
	elif kind == "shot":
		kind = "kill" if bool(event.get("killed", false)) else ("hit" if not str(event.get("victim_id", "")).is_empty() else "miss")
	_count(kind)
	FrameProfiler.end(&"emit/telemetry")


func _on_respawned(_id: String) -> void:
	_count("respawn")


func _count(kind: String) -> void:
	_event_counts[kind] = int(_event_counts.get(kind, 0)) + 1
	if kind not in QUIET_EVENTS:
		_events.append([Time.get_ticks_usec(), kind])


func _add_spike(spike: Dictionary) -> void:
	if (_segment.spikes as Array).size() < MAX_SPIKES_PER_SEGMENT:
		_segment.spikes.append(spike)
	else:
		_segment.spikes_dropped = int(_segment.spikes_dropped) + 1


func _slow_sections() -> Dictionary:
	var rows: Array[Dictionary] = FrameProfiler.sections()
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a.self_ms) > float(b.self_ms))
	var slow: Dictionary = {}
	for row: Dictionary in rows.slice(0, SPIKE_SECTIONS):
		if float(row.self_ms) >= SPIKE_SECTION_MIN_MS:
			slow[str(row.name)] = snappedf(float(row.self_ms), 0.01)
	return slow


func _merge_sections(spike: Dictionary, later: Dictionary) -> void:
	var sections: Dictionary = spike.sections
	for key: String in later:
		sections[key] = maxf(float(sections.get(key, 0.0)), float(later[key]))


func _write_summary() -> void:
	var json := FileAccess.open(directory + "/session.json", FileAccess.WRITE)
	if json != null:
		json.store_string(JSON.stringify({
			"started": _started, "engine": Engine.get_version_info().string,
			"renderer": str(ProjectSettings.get_setting("rendering/renderer/rendering_method")),
			"gpu": RenderingServer.get_video_adapter_name(), "window": "%s" % DisplayServer.window_get_size(),
			"fullscreen": DisplayServer.window_get_mode() >= DisplayServer.WINDOW_MODE_FULLSCREEN,
			"vsync": DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED,
			"refresh_hz": DisplayServer.screen_get_refresh_rate(), "spike_ms": SPIKE_MS, "segments": _segments,
		}, "  "))
		json.close()
	var lines: Array[String] = []
	lines.append("SESSION TELEMETRY — %s" % _started)
	lines.append("%s  ·  %s  ·  %s  ·  window %s%s  ·  vsync %s at %.0f Hz" % [
		Engine.get_version_info().string, ProjectSettings.get_setting("rendering/renderer/rendering_method"),
		RenderingServer.get_video_adapter_name(), DisplayServer.window_get_size(),
		" fullscreen" if DisplayServer.window_get_mode() >= DisplayServer.WINDOW_MODE_FULLSCREEN else "",
		"on" if DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED else "off",
		DisplayServer.screen_get_refresh_rate(),
	])
	lines.append("")
	lines.append("%-3s %-9s %7s %6s %8s %7s %7s %7s %8s %7s %8s %7s %7s %6s %6s" % ["#", "gate", "seconds", "frames", "mean", "p50", "p95", "p99", "worst", "physHz", "maxTick", "script", "render", "gpu", "spikes"])
	for segment: Dictionary in _segments:
		lines.append("%-3d %-9s %7.1f %6d %8.2f %7.2f %7.2f %7.2f %8.1f %7.1f %8d %7.2f %7.2f %6.2f %6d" % [
			segment.index, segment.gate, segment.seconds, segment.frames, segment.mean_ms, segment.p50_ms, segment.p95_ms,
			segment.p99_ms, segment.worst_ms, segment.physics_hz, segment.worst_physics_ticks, segment.script_ms,
			segment.render_ms, segment.gpu_ms, (segment.spikes as Array).size() + int(segment.spikes_dropped),
		])
	for segment: Dictionary in _segments:
		var spikes: Array = (segment.spikes as Array).duplicate()
		if spikes.is_empty() and (segment.events as Dictionary).is_empty():
			continue
		lines.append("")
		lines.append("%02d %s — %d frames over %.0f ms" % [segment.index, str(segment.gate).to_upper(), spikes.size() + int(segment.spikes_dropped), SPIKE_MS])
		if not (segment.events as Dictionary).is_empty():
			lines.append("  events: " + _describe(segment.events, "%d"))
		spikes.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a.wall_ms) > float(b.wall_ms))
		for spike: Dictionary in spikes.slice(0, 25):
			lines.append("  %7.2fs %8.1f ms  ticks %d  render cpu %5.1f gpu %5.1f  | %s | %s%s" % [
				spike.at_s, spike.wall_ms, spike.physics_ticks, spike.render_cpu_ms, spike.render_gpu_ms,
				_describe(spike.sections, "%.1f"), _describe(spike.events, "%d"),
				(" | loading %s" % spike.stage) if spike.has("stage") else "",
			])
	var text := FileAccess.open(directory + "/session.txt", FileAccess.WRITE)
	if text != null:
		text.store_string("\n".join(lines) + "\n")
		text.close()


func _describe(values: Dictionary, format: String) -> String:
	if values.is_empty():
		return "-"
	var parts: Array[String] = []
	for key: String in values:
		parts.append(("%s " + format) % [key, values[key]])
	return ", ".join(parts)
