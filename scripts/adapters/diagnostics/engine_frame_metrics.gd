class_name EngineFrameMetrics
extends RefCounted
## Collects engine counters and render times outside profiler scopes. Enable timing only
## for diagnosis because it adds two GPU timestamps per frame. A zero GPU reading on
## gl_compatibility can mean timing is unavailable.

static var _measured_viewport: RID = RID()


## Safe to call repeatedly.
static func enable_render_timing(viewport: Viewport) -> void:
	if viewport == null:
		return
	var rid: RID = viewport.get_viewport_rid()
	if rid == _measured_viewport:
		return
	disable_render_timing()
	RenderingServer.viewport_set_measure_render_time(rid, true)
	_measured_viewport = rid


static func disable_render_timing() -> void:
	if _measured_viewport.is_valid():
		RenderingServer.viewport_set_measure_render_time(_measured_viewport, false)
	_measured_viewport = RID()


static func render_timing_enabled() -> bool:
	return _measured_viewport.is_valid()


## -1.0 when measurement is off.
static func render_cpu_ms() -> float:
	if not _measured_viewport.is_valid():
		return -1.0
	return RenderingServer.viewport_get_measured_render_time_cpu(_measured_viewport) + RenderingServer.get_frame_setup_time_cpu()


## -1.0 when measurement is off or the renderer does not report it.
static func render_gpu_ms() -> float:
	if not _measured_viewport.is_valid():
		return -1.0
	var gpu: float = RenderingServer.viewport_get_measured_render_time_gpu(_measured_viewport)
	return gpu if gpu > 0.0 else -1.0


## Times in ms, memory in bytes, the rest raw counts. `worst_frame_ms`, `worst_physics_step_ms`
## and `navigation_ms` refresh about once a second and report that second's WORST step, not the
## mean; `worst_frame_ms` includes the vsync wait. Only renderer timings and counts are per frame.
static func sample() -> Dictionary:
	return {
		"fps": Performance.get_monitor(Performance.TIME_FPS),
		"worst_frame_ms": Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
		"worst_physics_step_ms": Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0,
		"navigation_ms": Performance.get_monitor(Performance.TIME_NAVIGATION_PROCESS) * 1000.0,
		"render_cpu_ms": render_cpu_ms(),
		"render_gpu_ms": render_gpu_ms(),
		"draw_calls": Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
		"objects_drawn": Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME),
		"primitives": Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME),
		"video_mem": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED),
		"texture_mem": Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED),
		"static_mem": Performance.get_monitor(Performance.MEMORY_STATIC),
		"nodes": Performance.get_monitor(Performance.OBJECT_NODE_COUNT),
		"orphan_nodes": Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT),
		"objects": Performance.get_monitor(Performance.OBJECT_COUNT),
		"resources": Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT),
		"physics_active": Performance.get_monitor(Performance.PHYSICS_3D_ACTIVE_OBJECTS),
		"physics_pairs": Performance.get_monitor(Performance.PHYSICS_3D_COLLISION_PAIRS),
		"physics_islands": Performance.get_monitor(Performance.PHYSICS_3D_ISLAND_COUNT),
		"audio_latency_ms": Performance.get_monitor(Performance.AUDIO_OUTPUT_LATENCY) * 1000.0,
	}


## Splits a wall-clock frame into FrameProfiler script time, renderer CPU time and `other_ms`
## (vsync wait, uninstrumented script, audio, input), which is mostly idle on a capped frame.
## GPU time runs in parallel and the `worst_*` readings span a second, so neither is summed.
static func frame_budget(sample_data: Dictionary, wall_ms: float, script_ms: float) -> Dictionary:
	var render_cpu: float = float(sample_data.get("render_cpu_ms", -1.0))
	var accounted: float = maxf(script_ms, 0.0) + maxf(render_cpu, 0.0)
	return {
		"wall_ms": wall_ms,
		"script_ms": maxf(script_ms, 0.0),
		"render_cpu_ms": render_cpu,
		"other_ms": maxf(0.0, wall_ms - accounted),
		"render_gpu_ms": float(sample_data.get("render_gpu_ms", -1.0)),
		"worst_physics_step_ms": float(sample_data.get("worst_physics_step_ms", 0.0)),
		"worst_frame_ms": float(sample_data.get("worst_frame_ms", 0.0)),
	}
