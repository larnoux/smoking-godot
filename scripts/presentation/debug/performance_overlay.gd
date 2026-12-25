extends Control
## Measure wall time between render callbacks, including stalls. Run after all other
## process callbacks because this overlay closes the FrameProfiler frame.
## Only the breakdown and detail levels enable profiling.

const FrameBreakdownView = preload("res://scripts/presentation/debug/frame_breakdown_view.gd")
const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")

const HISTORY_SIZE := 120
const GRAPH_SIZE := Vector2(156.0, 36.0)
const PROFILER_PRIORITY := 1000
const REPORT_DIRECTORY := "res://work/profiles"

enum Detail { SUMMARY, BREAKDOWN, DETAIL }

var enabled: bool = true:
	set(value):
		enabled = value
		visible = value

var report_directory: String = REPORT_DIRECTORY
var capture_label: String = "local match"

var _fps_label: Label
var _frame_label: Label
var _graph: PerformanceGraph
var _hide_button: Button
var _breakdown: Control
var _intervals_ms: Array[float] = []
var _last_sample_usec: int = 0
var _detail: Detail = Detail.SUMMARY
var _report: RefCounted = FrameProfileReport.new()
var _last_report_path: String = ""


func _ready() -> void:
	name = "PerformanceOverlay"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	custom_minimum_size = Vector2(GRAPH_SIZE.x, 66.0)
	process_priority = PROFILER_PRIORITY
	var rows := VBoxContainer.new()
	rows.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(rows)
	var title_row := HBoxContainer.new()
	title_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rows.add_child(title_row)
	_fps_label = Label.new()
	_fps_label.name = "PerformanceFPS"
	_fps_label.add_theme_font_size_override("font_size", UiScale.debug_font(18))
	_fps_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_row.add_child(_fps_label)
	_hide_button = Button.new()
	_hide_button.name = "HidePerformanceOverlay"
	_hide_button.text = "×"
	_hide_button.tooltip_text = "Hide diagnostics (the debug panel shows them again)"
	_hide_button.mouse_filter = Control.MOUSE_FILTER_STOP
	_hide_button.pressed.connect(func() -> void: set_enabled(false))
	title_row.add_child(_hide_button)
	_frame_label = Label.new()
	_frame_label.name = "PerformanceFrameTime"
	_frame_label.add_theme_font_size_override("font_size", UiScale.debug_font(16))
	rows.add_child(_frame_label)
	_graph = PerformanceGraph.new()
	_graph.name = "PerformanceFrameGraph"
	_graph.custom_minimum_size = GRAPH_SIZE
	rows.add_child(_graph)
	_breakdown = FrameBreakdownView.new()
	_breakdown.visible = false
	rows.add_child(_breakdown)
	visible = enabled


func set_enabled(value: bool) -> void:
	enabled = value
	_last_sample_usec = 0
	if not value:
		_apply_detail(Detail.SUMMARY)


func detail() -> Detail:
	return _detail


func detail_name() -> String:
	return str(Detail.keys()[_detail]).to_lower()


func cycle_detail() -> void:
	_apply_detail(((_detail + 1) % Detail.size()) as Detail)


func set_detail(level: Detail) -> void:
	_apply_detail(level)


func _apply_detail(level: Detail) -> void:
	if level == _detail:
		return
	_detail = level
	var profiling: bool = _detail != Detail.SUMMARY
	FrameProfiler.set_enabled(profiling)
	if profiling:
		EngineFrameMetrics.enable_render_timing(get_viewport())
		_report.reset()
		_report.label = capture_label
	else:
		EngineFrameMetrics.disable_render_timing()
	if is_instance_valid(_breakdown):
		_breakdown.visible = profiling
		_breakdown.show_all_sections = _detail == Detail.DETAIL
		_breakdown.show_details = _detail == Detail.DETAIL


## After warm-up, so shader compilation and streaming stay out of a steady-state window.
func reset_capture() -> void:
	_report.reset()
	_report.label = capture_label
	FrameProfiler.reset_window()


## Returns the text report's path; "" at SUMMARY.
func write_report() -> String:
	if _detail == Detail.SUMMARY:
		return ""
	var basename: String = "%s-%s" % [
		capture_label.to_snake_case().replace(" ", "_"),
		Time.get_datetime_string_from_system(false, false).replace(":", "").replace("-", "").replace("T", "-"),
	]
	_last_report_path = _report.write_to(report_directory, basename, EngineFrameMetrics.sample(), {
		"window": "%d frames since the last reset" % _report.frames(),
		"physics tick rate configured": str(Engine.physics_ticks_per_second),
	})
	return _last_report_path


func _process(_delta: float) -> void:
	if not enabled:
		if FrameProfiler.enabled:
			FrameProfiler.mark_frame()
		return
	FrameProfiler.begin(&"diagnostics/overlay")
	var now: int = Time.get_ticks_usec()
	if _last_sample_usec == 0:
		_last_sample_usec = now
		FrameProfiler.end(&"diagnostics/overlay")
		FrameProfiler.mark_frame()
		return
	var milliseconds := float(now - _last_sample_usec) / 1000.0
	_last_sample_usec = now
	_intervals_ms.append(milliseconds)
	if _intervals_ms.size() > HISTORY_SIZE:
		_intervals_ms.pop_front()
	_fps_label.text = "FPS: %d" % int(Engine.get_frames_per_second())
	_frame_label.text = "Frame: %.1f ms · peak %.1f ms" % [milliseconds, _intervals_ms.max()]
	_graph.set_intervals(_intervals_ms)
	FrameProfiler.end(&"diagnostics/overlay")
	# Every other _process() has run (highest process_priority): the frame is complete.
	FrameProfiler.mark_frame()
	if _detail != Detail.SUMMARY:
		# Charting is work too: it is counted in the next frame's overlay row.
		FrameProfiler.begin(&"diagnostics/overlay")
		_update_breakdown(milliseconds)
		FrameProfiler.end(&"diagnostics/overlay")


func _update_breakdown(wall_ms: float) -> void:
	var sample: Dictionary = EngineFrameMetrics.sample()
	var budget: Dictionary = EngineFrameMetrics.frame_budget(sample, wall_ms, FrameProfiler.attributed_ms())
	_report.observe(budget, wall_ms)
	if is_instance_valid(_breakdown):
		_breakdown.update_frame(
			budget,
			FrameProfiler.sections(),
			FrameProfiler.counters(),
			FrameProfiler.counter_names(),
			sample,
			FrameProfiler.physics_ticks_last_frame(),
			FrameProfiler.unbalanced_scopes(),
		)


func _exit_tree() -> void:
	if FrameProfiler.enabled:
		FrameProfiler.set_enabled(false)
	EngineFrameMetrics.disable_render_timing()


class PerformanceGraph extends Control:
	var intervals_ms: Array[float] = []

	func set_intervals(values: Array[float]) -> void:
		intervals_ms = values.duplicate()
		queue_redraw()

	func _draw() -> void:
		var bounds := Rect2(Vector2.ZERO, size)
		draw_rect(bounds, Color("1d1712cc"), true)
		draw_rect(bounds, Color("87633d"), false, 1.0)
		if intervals_ms.is_empty() or size.x <= 0.0 or size.y <= 0.0:
			return
		var maximum := maxf(33.0, intervals_ms.max())
		var width_per_sample := size.x / float(HISTORY_SIZE)
		for index: int in intervals_ms.size():
			var value := intervals_ms[index]
			var height := clampf(value / maximum, 0.0, 1.0) * size.y
			var x := (HISTORY_SIZE - intervals_ms.size() + index) * width_per_sample
			draw_rect(Rect2(x, size.y - height, maxf(1.0, width_per_sample - 1.0), height), Color("e26d55") if value > 33.3 else Color("dfb86e"), true)
