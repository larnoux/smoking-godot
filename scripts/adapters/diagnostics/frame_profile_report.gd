class_name FrameProfileReport
extends RefCounted
## A capture window as a text or CSV report: frame-time percentiles and engine budget means here,
## section means from FrameProfiler. A report is evidence, so it names build, renderer and size.

const MAX_SAMPLES: int = 8192

var label: String = "capture"

var _wall_ms: PackedFloat32Array = PackedFloat32Array()
var _sums: Dictionary = {}
var _counts: Dictionary = {}
var _frames: int = 0
var _started_unix: int = 0
var _started_usec: int = 0


func _init() -> void:
	reset()


func reset() -> void:
	_wall_ms = PackedFloat32Array()
	_sums = {
		"script_ms": 0.0,
		"render_cpu_ms": 0.0,
		"other_ms": 0.0,
		"render_gpu_ms": 0.0,
	}
	_counts = {}
	_frames = 0
	_started_unix = int(Time.get_unix_time_from_system())
	_started_usec = Time.get_ticks_usec()


func frames() -> int:
	return _frames


## `budget` is EngineFrameMetrics.frame_budget(). A negative (unavailable) bucket is skipped,
## not counted as zero, so an absent GPU reading cannot make the mean look cheap.
func observe(budget: Dictionary, wall_ms: float) -> void:
	_frames += 1
	if _wall_ms.size() < MAX_SAMPLES:
		_wall_ms.append(wall_ms)
	for key: String in _sums.keys():
		var value: float = float(budget.get(key, -1.0))
		if value >= 0.0:
			_sums[key] = float(_sums[key]) + value
			_counts[key] = int(_counts.get(key, 0)) + 1


## Over the frames that reported this bucket.
func average_ms(key: String) -> float:
	var observed: int = int(_counts.get(key, 0))
	if observed <= 0:
		return 0.0
	return float(_sums.get(key, 0.0)) / float(observed)


func percentile_ms(fraction: float) -> float:
	if _wall_ms.is_empty():
		return 0.0
	var sorted: Array[float] = []
	sorted.assign(Array(_wall_ms))
	sorted.sort()
	var index: int = clampi(int(round(fraction * float(sorted.size() - 1))), 0, sorted.size() - 1)
	return sorted[index]


func mean_wall_ms() -> float:
	if _wall_ms.is_empty():
		return 0.0
	var total: float = 0.0
	for value: float in _wall_ms:
		total += value
	return total / float(_wall_ms.size())


## `sample` is an EngineFrameMetrics.sample() taken now.
func to_text(sample: Dictionary, context: Dictionary = {}) -> String:
	var lines: Array[String] = []
	lines.append("FRAME PROFILE — %s" % label)
	lines.append("captured %s  ·  %d frames over %.1f s" % [
		Time.get_datetime_string_from_unix_time(_started_unix, true),
		_frames,
		float(Time.get_ticks_usec() - _started_usec) / 1_000_000.0,
	])
	lines.append("engine %s  ·  renderer %s" % [
		Engine.get_version_info().get("string", "unknown"),
		str(ProjectSettings.get_setting("rendering/renderer/rendering_method", "unknown")),
	])
	for key: String in context.keys():
		lines.append("%s %s" % [key, str(context[key])])
	lines.append("")
	lines.append("FRAME TIME")
	lines.append("  mean %.2f ms (%.0f FPS)   p50 %.2f   p95 %.2f   p99 %.2f   worst %.2f" % [
		mean_wall_ms(),
		(1000.0 / mean_wall_ms()) if mean_wall_ms() > 0.0 else 0.0,
		percentile_ms(0.50), percentile_ms(0.95), percentile_ms(0.99), percentile_ms(1.0),
	])
	lines.append("")
	lines.append("WHERE THE FRAME GOES (mean per rendered frame; these three add up to it)")
	var mean: float = maxf(mean_wall_ms(), 0.0001)
	for row: Array in [
		["instrumented script", average_ms("script_ms")],
		["renderer CPU", average_ms("render_cpu_ms")],
		["idle + uninstrumented engine work", average_ms("other_ms")],
	]:
		lines.append("  %-42s %7.2f ms  %5.1f%%" % [row[0], row[1], 100.0 * float(row[1]) / mean])
	lines.append("")
	lines.append("ALONGSIDE (not part of the sum above)")
	var gpu: float = average_ms("render_gpu_ms")
	lines.append("  %-42s %s" % ["GPU, parallel with the CPU frame", ("%7.2f ms" % gpu) if gpu > 0.0 else "     n/a"])
	lines.append("  %-42s %7.1f Hz over %d ticks" % [
		"physics rate actually achieved", FrameProfiler.physics_hz_in_window(), FrameProfiler.physics_ticks_in_window(),
	])
	lines.append("")
	lines.append("SCRIPT SECTIONS")
	lines.append("  Averaged over the frames the section ran in, not over every frame, so a")
	lines.append("  60 Hz physics section in a 120 FPS capture shows its per-tick cost and a")
	lines.append("  coverage near 50%. \"self\" excludes nested sections; \"total\" includes them.")
	lines.append("  %-38s %9s %9s %9s %8s %6s" % ["section", "self ms", "total ms", "peak ms", "calls/f", "frames"])
	var rows: Array[Dictionary] = FrameProfiler.sections()
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a["window_self_ms"]) > float(b["window_self_ms"]))
	for row: Dictionary in rows:
		if int(row["window_frames"]) <= 0:
			continue
		lines.append("  %-38s %9.3f %9.3f %9.3f %8.1f %5.0f%%" % [
			str(row["name"]), row["window_self_ms"], row["window_total_ms"], row["peak_self_ms"], row["window_calls"],
			100.0 * float(row["window_frames"]) / float(maxi(_frames, 1)),
		])
	if FrameProfiler.unbalanced_scopes() > 0:
		lines.append("  note: %d scopes were closed by the profiler; that frame split is approximate" % FrameProfiler.unbalanced_scopes())
	# Across the window: a counter written once a rendered frame is missing from the
	# frame a gate change is cut on, so a last-frame reading would drop it.
	var counters: Dictionary = FrameProfiler.counter_window()
	var last: Dictionary = FrameProfiler.counters()
	if not counters.is_empty():
		lines.append("")
		lines.append("COUNTERS")
		lines.append("  Averaged over the frames the counter was recorded in, as the sections")
		lines.append("  above are. A frame that never wrote it is not a zero in this mean.")
		lines.append("  %-34s %10s %10s %8s %8s" % ["counter", "mean", "peak", "frames", "last"])
		for name: StringName in FrameProfiler.counter_names():
			if not counters.has(name):
				continue
			var row: Dictionary = counters[name]
			lines.append("  %-34s %10.2f %10.2f %7.0f%% %8s" % [
				str(name), float(row["mean"]), float(row["peak"]),
				100.0 * float(row["frames"]) / float(maxi(_frames, 1)),
				str(last[name]) if last.has(name) else "-",
			])
	lines.append("")
	lines.append("ENGINE MONITORS (last frame)")
	for key: String in ["draw_calls", "objects_drawn", "primitives", "nodes", "orphan_nodes", "objects", "resources", "physics_active", "physics_pairs", "physics_islands"]:
		lines.append("  %-38s %d" % [key, int(sample.get(key, 0))])
	for key: String in ["video_mem", "texture_mem", "static_mem"]:
		lines.append("  %-38s %.1f MiB" % [key, float(sample.get(key, 0.0)) / 1048576.0])
	# Each second's worst step, not a mean: averaging them over the window would read
	# like a steady-state cost.
	lines.append("  %-38s %.2f ms  (worst in the last 1 s)" % ["physics step", float(sample.get("worst_physics_step_ms", 0.0))])
	lines.append("  %-38s %.2f ms  (worst in the last 1 s)" % ["whole main loop", float(sample.get("worst_frame_ms", 0.0))])
	lines.append("")
	return "\n".join(lines)


## Sections, counters, then the capture rows: captures of different lengths and physics rates
## cannot be diffed per frame, and the frames and ticks let a differ normalise per tick.
func to_csv() -> String:
	var lines: Array[String] = ["kind,name,depth,self_ms,total_ms,peak_self_ms,calls_per_frame,frames"]
	for row: Dictionary in FrameProfiler.sections():
		lines.append("section,%s,%d,%.4f,%.4f,%.4f,%.3f,%d" % [
			str(row["name"]), int(row["depth"]), row["window_self_ms"], row["window_total_ms"],
			row["peak_self_ms"], row["window_calls"], int(row["window_frames"]),
		])
	var counters: Dictionary = FrameProfiler.counter_window()
	for name: StringName in FrameProfiler.counter_names():
		if not counters.has(name):
			continue
		var row: Dictionary = counters[name]
		# Mean in `self_ms`, peak in `peak_self_ms`: one column layout for both row kinds.
		lines.append("counter,%s,0,%.4f,%.4f,%.4f,0.000,%d" % [
			str(name), float(row["mean"]), float(row["mean"]), float(row["peak"]), int(row["frames"]),
		])
	lines.append("capture,frames,0,%.4f,%.4f,%.4f,%.3f,%d" % [
		mean_wall_ms(), percentile_ms(0.99), percentile_ms(1.0),
		FrameProfiler.physics_hz_in_window(), _frames,
	])
	lines.append("capture,physics_ticks,0,0.0000,0.0000,0.0000,0.000,%d" % FrameProfiler.physics_ticks_in_window())
	return "\n".join(lines) + "\n"


## Returns the text report's path, or "".
func write_to(directory: String, basename: String, sample: Dictionary, context: Dictionary = {}) -> String:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(directory))
	var text_path: String = "%s/%s.txt" % [directory.rstrip("/"), basename]
	var csv_path: String = "%s/%s.csv" % [directory.rstrip("/"), basename]
	var text_file := FileAccess.open(text_path, FileAccess.WRITE)
	if text_file == null:
		push_warning("FrameProfileReport could not write %s (%d)" % [text_path, FileAccess.get_open_error()])
		return ""
	text_file.store_string(to_text(sample, context))
	text_file.close()
	var csv_file := FileAccess.open(csv_path, FileAccess.WRITE)
	if csv_file != null:
		csv_file.store_string(to_csv())
		csv_file.close()
	return text_path
