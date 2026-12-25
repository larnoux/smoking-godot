# SPDX-License-Identifier: GPL-2.0-or-later
## The prediction error view. It shows where this client's own predictions (body, gun,
## trigger, switch, door) disagree with the server, as a ghost and lines in the world plus one
## readout. Every number comes from the counter that already holds it, so nothing is measured
## twice. One legend holds throughout: cyan is the server's word, white the guess.
extends Node3D

const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")
## For the map's own source-to-world conversion, not a copy of it.
const MapEntityBody = preload("res://scripts/adapters/maps/map_entity_body.gd")
const ReadoutText = preload("res://scripts/presentation/debug/prediction_readout_text.gd")

## The ghost moves every frame. The text refreshes at 5 Hz, because a faster number is unreadable.
const REFRESH_MS: float = 200.0
const PEAK_WINDOW_SEC: float = ReadoutText.PEAK_WINDOW_SEC
const GOOD_CM: float = ReadoutText.GOOD_CM
const BAD_CM: float = ReadoutText.BAD_CM

const COLOUR_GOOD: Color = ReadoutText.COLOUR_GOOD
const COLOUR_WARN: Color = ReadoutText.COLOUR_WARN
const COLOUR_BAD: Color = ReadoutText.COLOUR_BAD
const COLOUR_IDLE: Color = ReadoutText.COLOUR_IDLE
const COLOUR_SERVER := Color(0.20, 0.85, 1.0)
const COLOUR_CLIENT := Color(1.0, 1.0, 1.0)
## The shot view's colour for a body that lag compensation rewound.
const COLOUR_REWIND := Color(1.0, 0.25, 0.9)
## Within each family the brighter, greener member is a player struck.
const COLOUR_SERVER_HIT := Color(0.20, 1.0, 0.72)
const COLOUR_CLIENT_MISS := Color(0.78, 0.78, 0.80)

## The readout stays up in all but OFF and names the layer.
enum Layer {ALL, BODY, SHOTS, OFF}
const LAYER_NAMES: Array[String] = ["ALL", "BODY", "SHOTS", "OFF"]

const DOOR_VERDICT_SEC: float = 2.0
const SWITCH_NOTICE_SEC: float = 3.0

## A plain `Node` read through `get`/`call`, because the host preloads this script and
## cannot be preloaded back without a cycle.
var host: Node = null
## The shot debug view this retints and switches rather than redraws. Null for a bot
## client or a roster this client is not in.
var shots: Node = null
## False hides the readout and the ghost and stops the sampling.
var enabled: bool = true
var layer: Layer = Layer.ALL
var sample: Dictionary = {}

var _mesh: ImmediateMesh = null
var _instance: MeshInstance3D = null
var _layer: CanvasLayer = null
var _panel: PanelContainer = null
var _text: RichTextLabel = null
var _accumulator_ms: float = 0.0
var _elapsed_sec: float = 0.0
## `[seconds, metres]`, newest last, pruned to PEAK_WINDOW_SEC.
var _gaps: Array[Vector2] = []
## Since the last refresh, so a peak between two refreshes is not missed.
var _bucket_max_m: float = 0.0
var _gap_m: float = 0.0
var _error_m: float = -1.0
var _error_samples: Array[Vector2] = []
var _error_bucket_m: float = 0.0
var _server_at: Vector3 = Vector3.ZERO
var _predicted_at: Vector3 = Vector3.ZERO
var _have_pair: bool = false
var _box_size: Vector3 = Vector3(0.8, 1.8, 0.8)
var _box_centre_y: float = 0.9
## Entity id -> `{"body", "server": Transform3D, "half": Vector3, "centre": Vector3,
## "verdict": String, "verdict_sec": float}`. `server` is the pose when the press was
## guessed. Only a door at rest is guessed at (g_active.c:400-402).
var _doors: Dictionary = {}
## Read once, because they do not change within a match.
var _door_ids: PackedStringArray = PackedStringArray()
var _door_ids_read: bool = false
var _door_confirmed: int = 0
var _door_rolled_back: int = 0
var _switch_notice: String = ""
var _switch_notice_sec: float = 0.0
var _switch_refusals_seen: int = 0
## So a hidden view clears the mesh once and then costs nothing.
var _drawn: bool = false


## `client` is the `network_client`, `shot_view` the `shot_debug_view.gd` or null.
## Safe to call twice.
func configure(client: Node, shot_view: Node = null) -> void:
	host = client
	shots = shot_view
	_adopt_shot_palette()
	var profile: Variant = host.get("_lean_profile") if host != null else null
	if profile != null and (profile as Object).has_method("standing_box_size"):
		var size: Variant = (profile as Object).call("standing_box_size")
		if size is Vector3:
			_box_size = size
		_box_centre_y = float((profile as Object).get("standing_height")) * 0.5
	if _instance == null:
		_build_mesh()
	if _layer == null:
		_build_readout()
	_apply_visibility()


func _build_mesh() -> void:
	_mesh = ImmediateMesh.new()
	_instance = MeshInstance3D.new()
	_instance.name = "PredictionGhost"
	_instance.mesh = _mesh
	# Never culled, never lit and drawn through walls, because a body corrected into cover
	# is the case worth seeing.
	_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_instance.extra_cull_margin = 16384.0
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.vertex_color_use_as_albedo = true
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.no_depth_test = true
	_instance.material_override = material
	add_child(_instance)


func _build_readout() -> void:
	_layer = CanvasLayer.new()
	_layer.name = "PredictionDebugLayer"
	# Over the HUD, which builds its own layer at the default 1.
	_layer.layer = 2
	add_child(_layer)
	_panel = PanelContainer.new()
	_panel.name = "PredictionDebugPanel"
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# Top right, because the HUD's own status text and the buy prompt are on the left.
	_panel.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_panel.offset_left = -UiScale.space(760.0)
	_panel.offset_top = UiScale.space(12.0)
	_panel.offset_right = -UiScale.space(12.0)
	_panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	# The text keeps its colours, which are the overlay's legend.
	MenuLook.dress_readout(_panel)
	_layer.add_child(_panel)
	_text = RichTextLabel.new()
	_text.name = "PredictionDebugText"
	_text.bbcode_enabled = true
	_text.fit_content = true
	_text.scroll_active = false
	_text.autowrap_mode = TextServer.AUTOWRAP_OFF
	_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# Fixed width, so a changing number does not drag its row sideways. The project
	# ships no such font; the system's is asked for, with the default as fallback.
	var mono := SystemFont.new()
	mono.font_names = PackedStringArray(["Consolas", "Cascadia Mono", "Courier New", "monospace"])
	_text.add_theme_font_override("normal_font", mono)
	_text.add_theme_font_override("bold_font", mono)
	_text.add_theme_font_size_override("normal_font_size", UiScale.debug_font(20))
	_text.add_theme_font_size_override("bold_font_size", UiScale.debug_font(20))
	_panel.add_child(_text)


## Alone, the shot view draws the client blue, which cannot be told from cyan. Plain
## `--shot-debug` keeps its own colours.
func _adopt_shot_palette() -> void:
	if shots == null or not is_instance_valid(shots):
		return
	shots.set("colour_server_hit", COLOUR_SERVER_HIT)
	shots.set("colour_server_miss", COLOUR_SERVER)
	shots.set("colour_client_hit", COLOUR_CLIENT)
	shots.set("colour_client_miss", COLOUR_CLIENT_MISS)
	shots.set("colour_rewind", COLOUR_REWIND)


func cycle() -> String:
	layer = ((layer + 1) % Layer.size()) as Layer
	enabled = layer != Layer.OFF
	_apply_visibility()
	_redraw()
	if _text != null and enabled:
		sample = build_sample()
		_text.text = _markup(sample)
	return LAYER_NAMES[layer]


## OFF from any layer, ALL from OFF.
func toggle() -> bool:
	layer = Layer.ALL if layer == Layer.OFF else Layer.OFF
	enabled = layer != Layer.OFF
	_apply_visibility()
	_redraw()
	return enabled


func draws_body() -> bool:
	return layer == Layer.ALL or layer == Layer.BODY


func draws_shots() -> bool:
	return layer == Layer.ALL or layer == Layer.SHOTS


func _apply_visibility() -> void:
	if _panel != null:
		_panel.visible = enabled
	if _instance != null:
		_instance.visible = enabled
	# Set `drawing` rather than hide it, so a `--shot-debug` switch does not fight this one.
	if shots != null and is_instance_valid(shots):
		shots.set("drawing", draws_shots())


func _process(delta: float) -> void:
	if host == null or not is_instance_valid(host) or not enabled:
		if _drawn:
			_redraw()
		return
	_elapsed_sec += delta
	_measure_gap()
	_track_doors(delta)
	_track_switch(delta)
	_redraw()
	_accumulator_ms += delta * 1000.0
	if _accumulator_ms < REFRESH_MS:
		return
	_accumulator_ms = 0.0
	_gaps.append(Vector2(_elapsed_sec, _bucket_max_m))
	_error_samples.append(Vector2(_elapsed_sec, _error_bucket_m))
	_bucket_max_m = 0.0
	_error_bucket_m = 0.0
	while not _gaps.is_empty() and _elapsed_sec - _gaps[0].x > PEAK_WINDOW_SEC:
		_gaps.pop_front()
	while not _error_samples.is_empty() and _elapsed_sec - _error_samples[0].x > PEAK_WINDOW_SEC:
		_error_samples.pop_front()
	sample = build_sample()
	if _text != null:
		_text.text = _markup(sample)


## The error (the host's, same command) and the gap (body now against the server's last
## word, mostly that word's age on a bad link) are kept apart. Only the gap is measured.
func _measure_gap() -> void:
	_have_pair = false
	_error_m = float(host.get("prediction_error_m"))
	if _error_m >= 0.0:
		_error_bucket_m = maxf(_error_bucket_m, _error_m)
	if not bool(host.get("own_alive")):
		return
	var replica: Variant = host.get("own_replica")
	var body: Variant = host.get("own")
	if replica == null or not (body is Node3D) or not is_instance_valid(body as Node3D):
		return
	var at: Variant = (replica as Object).get("position")
	if not (at is Vector3):
		return
	_server_at = at
	_predicted_at = (body as Node3D).global_position
	_gap_m = _predicted_at.distance_to(_server_at)
	_bucket_max_m = maxf(_bucket_max_m, _gap_m)
	_have_pair = true


## Tracks only doors this client guessed at, since a replicated door has nothing to disagree about.
## The verdict is the adapter's own count, held for DOOR_VERDICT_SEC.
func _track_doors(delta: float) -> void:
	for id: String in _doors.keys():
		var entry: Dictionary = _doors[id]
		if float(entry.get("verdict_sec", 0.0)) <= 0.0:
			continue
		entry.verdict_sec = float(entry.verdict_sec) - delta
		if float(entry.verdict_sec) <= 0.0:
			_doors.erase(id)
	var interactions: Variant = host.get("map_interactions")
	if interactions == null or not is_instance_valid(interactions as Object) or not (interactions as Object).has_method("predicting"):
		return
	var adapter: Object = interactions
	if not _door_ids_read:
		var ids: Variant = adapter.call("replicated_entity_ids")
		if ids is Array:
			for value: Variant in ids as Array:
				_door_ids.append(str(value))
		_door_ids_read = true
	var counted: Variant = adapter.call("prediction_counters")
	var counters: Dictionary = counted if counted is Dictionary else {}
	var confirmed: int = int(counters.get("confirmed", 0))
	var rolled_back: int = int(counters.get("rolled_back", 0))
	var bodies: Variant = adapter.get("bodies")
	if not (bodies is Dictionary):
		return
	for id: String in _door_ids:
		var guessing: bool = bool(adapter.call("predicting", id))
		var known: bool = _doors.has(id)
		if guessing and not known:
			var body: Variant = (bodies as Dictionary).get(id)
			if not (body is Node3D) or not is_instance_valid(body as Node3D):
				continue
			var door: Node3D = body
			var bounds: Variant = door.get("bounds_source")
			_doors[id] = {
				"body": door,
				"server": door.global_transform,
				"half": _source_half_extents(bounds),
				"centre": _source_centre(bounds),
				"verdict": "", "verdict_sec": 0.0,
			}
		elif known and not guessing and str((_doors[id] as Dictionary).get("verdict", "")).is_empty():
			var entry: Dictionary = _doors[id]
			entry.verdict = "rolled back" if rolled_back > _door_rolled_back else (
				"confirmed" if confirmed > _door_confirmed else "settled")
			entry.verdict_sec = DOOR_VERDICT_SEC
	_door_confirmed = confirmed
	_door_rolled_back = rolled_back


## `to_godot` flips axes, so both corners are converted and the extent taken from them.
static func _source_half_extents(bounds: Variant) -> Vector3:
	if not (bounds is AABB):
		return Vector3(0.5, 1.0, 0.5)
	var box: AABB = bounds
	var low: Vector3 = MapEntityBody.to_godot(box.position)
	var high: Vector3 = MapEntityBody.to_godot(box.end)
	return (high - low).abs() * 0.5


## Relative to the body's own origin, in world axes.
static func _source_centre(bounds: Variant) -> Vector3:
	if not (bounds is AABB):
		return Vector3.ZERO
	var box: AABB = bounds
	return (MapEntityBody.to_godot(box.position) + MapEntityBody.to_godot(box.end)) * 0.5


## Feeds the readout only. The disagreement is which gun, not where, so nothing is drawn.
func _track_switch(delta: float) -> void:
	if _switch_notice_sec > 0.0:
		_switch_notice_sec -= delta
		if _switch_notice_sec <= 0.0:
			_switch_notice = ""
	var counters: Dictionary = _host_dictionary("counters")
	var refusals: int = int(counters.get("selections_refused", 0))
	if refusals <= _switch_refusals_seen:
		return
	_switch_refusals_seen = refusals
	var refused: Dictionary = _host_dictionary("last_intent_result")
	var drawn: String = ""
	var presenter: Variant = host.get("presenter")
	if presenter != null and is_instance_valid(presenter as Object) and bool((presenter as Object).get("configured")):
		var state: Variant = (presenter as Object).call("owner_weapon_switch_state")
		if state is Dictionary:
			drawn = str((state as Dictionary).get("drawn_weapon", ""))
	_switch_notice = "the server refused the gun you asked for (%s); %s is drawn" % [
		str(refused.get("reason", "no reason given")), drawn if not drawn.is_empty() else "the old one"]
	_switch_notice_sec = SWITCH_NOTICE_SEC


## The readout as plain numbers, which suites assert against instead of the text.
func build_sample() -> Dictionary:
	if host == null or not is_instance_valid(host):
		return {}
	var counters: Dictionary = _host_dictionary("counters")
	var corrections: int = int(counters.get("corrections", 0))
	var minutes: float = _elapsed_sec / 60.0
	var body := {
		"error_cm": _error_m * 100.0,
		"error_peak_cm": _peak_of(_error_samples, _error_bucket_m) * 100.0,
		"gap_cm": _gap_m * 100.0,
		"peak_cm": _peak_of(_gaps, _bucket_max_m) * 100.0,
		"corrections": corrections,
		"per_minute": float(corrections) / minutes if minutes > 0.0 else 0.0,
		"mean_cm": float(counters.get("correction_sum", 0.0)) / float(corrections) * 100.0 if corrections > 0 else 0.0,
		"worst_cm": float(counters.get("max_correction", 0.0)) * 100.0,
		"replayed": int(counters.get("replayed", 0)),
		"near_player": int(counters.get("corrections_near_player", 0)),
		"predicting": bool(host.get("predict")),
	}
	var trigger_latency: Dictionary = _host_dictionary("trigger_latency")
	var trigger := {
		"predicted": int(counters.get("weapon_events_predicted", 0)),
		"suppressed": int(counters.get("weapon_events_suppressed", 0)),
		"unpredicted": int(counters.get("weapon_events_unpredicted", 0)),
		"ammo_corrections": int(counters.get("weapon_corrections", 0)),
		"predicted_ms": float(host.call("trigger_latency_average_ms", true)),
		"server_ms": float(host.call("trigger_latency_average_ms", false)),
		"predicted_count": int(trigger_latency.get("predicted_count", 0)),
		"server_count": int(trigger_latency.get("server_count", 0)),
		"enabled": bool(host.get("predict_weapon")),
	}
	var switch_latency: Dictionary = _host_dictionary("switch_latency")
	var switch_state: Dictionary = {}
	var presenter: Variant = host.get("presenter")
	if presenter != null and is_instance_valid(presenter as Object) and bool((presenter as Object).get("configured")):
		var drawn: Variant = (presenter as Object).call("owner_weapon_switch_state")
		if drawn is Dictionary:
			switch_state = drawn
	var switching := {
		"requests": int(switch_latency.get("requests", 0)),
		"animated": int(switch_latency.get("count", 0)),
		"refused": int(counters.get("selections_refused", 0)),
		"mean_ms": float(host.call("switch_latency_average_ms")),
		"phase": str(switch_state.get("phase", "")),
		"drawn_weapon": str(switch_state.get("drawn_weapon", "")),
		"target_weapon": str(switch_state.get("target_weapon", "")),
		"enabled": bool(host.get("predict_weapon_switch")),
	}
	return {
		"layer": LAYER_NAMES[layer],
		"body": body,
		"gun": _gun_sample(),
		"trigger": trigger,
		"shot": _shot_sample(),
		"switch": switching,
		"door": _door_sample(),
		"link": _link_sample(counters),
	}


## `rewound` is lag compensation working; `disagreements` (a different victim for the
## same trigger pull) is the fault.
func _shot_sample() -> Dictionary:
	if shots == null or not is_instance_valid(shots):
		return {"present": false}
	var counted: Variant = shots.get("counters")
	var stats: Dictionary = counted if counted is Dictionary else {}
	var records: Variant = shots.get("records")
	return {
		"present": true,
		"drawing": draws_shots(),
		"client_rays": int(stats.get("client_rays", 0)),
		"server_shots": int(stats.get("server_shots", 0)),
		"paired": int(stats.get("paired", 0)),
		"rewound": int(stats.get("rewound", 0)),
		"disagreements": int(stats.get("disagreements", 0)),
		"spread_explained": int(stats.get("spread_explained", 0)),
		"coincident": int(stats.get("coincident", 0)),
		"unclaimed": int(stats.get("unclaimed", 0)),
		"on_screen": (records as Array).size() if records is Array else 0,
	}


func _gun_sample() -> Dictionary:
	var report: Variant = host.call("aim_prediction_report")
	var stats: Dictionary = report if report is Dictionary else {}
	var owed: float = 0.0
	var predictor: Variant = host.get("aim_predictor")
	if predictor != null and (predictor as Object).has_method("pending_settle"):
		var pending: Variant = (predictor as Object).call("pending_settle")
		if pending is Dictionary:
			for hand: Variant in (pending as Dictionary).keys():
				owed = maxf(owed, absf(float((pending as Dictionary)[hand])))
	return {
		"enabled": bool(stats.get("enabled", false)),
		"reason": str(stats.get("reason", "")),
		"reconciled": int(stats.get("reconciled", 0)),
		"settles": int(stats.get("settles", 0)),
		"owed_blend": owed,
		"mean_settle_deg": float(stats.get("mean_settle_deg", 0.0)),
		"max_settle_deg": float(stats.get("max_settle_deg", 0.0)),
		"max_settle_mm": float(stats.get("max_settle_mm", 0.0)),
		"max_blend_error": float(stats.get("max_blend_error", 0.0)),
		"shots_behind": int(stats.get("max_shots_behind", 0)),
		"revision_mismatches": int(stats.get("revision_mismatches", 0)),
		"refused": int(stats.get("refused", 0)),
	}


func _door_sample() -> Dictionary:
	var interactions: Variant = host.get("map_interactions")
	if interactions == null or not is_instance_valid(interactions as Object) or not (interactions as Object).has_method("prediction_counters"):
		return {"present": false, "enabled": bool(host.get("predict_door_press"))}
	var counted: Variant = (interactions as Object).call("prediction_counters")
	var stats: Dictionary = counted if counted is Dictionary else {}
	return {
		"present": true,
		"enabled": bool(stats.get("enabled", false)),
		"made": int(stats.get("made", 0)),
		"confirmed": int(stats.get("confirmed", 0)),
		"rolled_back": int(stats.get("rolled_back", 0)),
		"refused": int(stats.get("refused", 0)),
		"outstanding": int(stats.get("outstanding", 0)),
		"last_refusal": str(stats.get("last_refusal", "")),
	}


func _link_sample(counters: Dictionary) -> Dictionary:
	var rtt: Variant = host.call("input_rtt_summary")
	var input_rtt: Dictionary = rtt if rtt is Dictionary else {}
	return {
		"enet_rtt_ms": int(host.call("rtt_ms")),
		"input_rtt_ms": float(input_rtt.get("mean", -1.0)),
		"input_rtt_p95_ms": float(input_rtt.get("p95", -1.0)),
		"queue_target": int(host.get("queue_target")),
		"max_queue_target": int(host.get("_max_queue_target")),
		"loss": float(host.call("snapshot_loss")),
		"stale": int(counters.get("stale_snapshots", 0)),
		"frozen": int(counters.get("frozen_ticks", 0)),
		"skips": int(counters.get("paced_skips", 0)),
		"description": str(host.call("link_description")),
	}


func _host_dictionary(property: String) -> Dictionary:
	var value: Variant = host.get(property)
	return value if value is Dictionary else {}


static func _peak_of(samples: Array[Vector2], bucket: float) -> float:
	var peak: float = bucket
	for entry: Vector2 in samples:
		peak = maxf(peak, entry.y)
	return peak


func _markup(numbers: Dictionary) -> String:
	if numbers.is_empty():
		return ""
	var lines: Array[String] = []
	lines.append("[b]PREDICTED vs SERVER[/b]   drawing %s   [color=#8894a4]the debug panel cycles all/body/shots/off[/color]" % [
		ReadoutText.tint(str(numbers.get("layer", "ALL")), COLOUR_IDLE)])
	lines.append("         %s is what the server says (%s = it hit), %s is what your client guessed, %s is a body it rewound" % [
		ReadoutText.tint("cyan", COLOUR_SERVER), ReadoutText.tint("green", COLOUR_SERVER_HIT),
		ReadoutText.tint("white", COLOUR_CLIENT), ReadoutText.tint("magenta", COLOUR_REWIND)])
	lines.append("         the line joining a pair is the disagreement itself: %s under %d cm, %s, %s over %d cm" % [
		ReadoutText.tint("green", COLOUR_GOOD), int(GOOD_CM), ReadoutText.tint("amber", COLOUR_WARN),
		ReadoutText.tint("red", COLOUR_BAD), int(BAD_CM)])
	for line: String in ReadoutText.body_markup(numbers.get("body", {})):
		lines.append(line)
	for line: String in ReadoutText.gun_markup(numbers.get("gun", {})):
		lines.append(line)
	for line: String in ReadoutText.trigger_markup(numbers.get("trigger", {})):
		lines.append(line)
	lines.append(ReadoutText.shot_markup(numbers.get("shot", {})))
	lines.append(ReadoutText.switch_markup(numbers.get("switch", {})))
	lines.append(ReadoutText.door_markup(numbers.get("door", {})))
	lines.append(ReadoutText.link_markup(numbers.get("link", {})))
	if not _switch_notice.is_empty():
		lines.append("         " + ReadoutText.tint(_switch_notice, COLOUR_BAD))
	return "\n".join(lines)


## Without the markup, for the log and the suites.
func lines() -> PackedStringArray:
	var plain := PackedStringArray()
	for line: String in _markup(sample if not sample.is_empty() else build_sample()).split("\n"):
		var stripped: String = line
		while stripped.contains("[") and stripped.contains("]"):
			var open: int = stripped.find("[")
			var close: int = stripped.find("]", open)
			if close < 0:
				break
			stripped = stripped.substr(0, open) + stripped.substr(close + 1)
		plain.append(stripped)
	return plain


func _redraw() -> void:
	if _mesh == null:
		return
	_mesh.clear_surfaces()
	_drawn = false
	if not enabled:
		return
	var body: bool = draws_body() and _have_pair
	var doors: bool = draws_body() and not _doors.is_empty()
	if not body and not doors:
		return
	_mesh.surface_begin(Mesh.PRIMITIVE_LINES)
	if body:
		_draw_body()
	if doors:
		_draw_doors()
	_mesh.surface_end()
	_drawn = true


## The boxes keep their identity colours; severity goes on the line joining them.
func _draw_body() -> void:
	var gap_cm: float = _gap_m * 100.0
	var severity: Color = COLOUR_GOOD
	if gap_cm >= BAD_CM:
		severity = COLOUR_BAD
	elif gap_cm >= GOOD_CM:
		severity = COLOUR_WARN
	var half: Vector3 = _box_size * 0.5
	var lift := Vector3(0.0, _box_centre_y, 0.0)
	_box(_server_at + lift, half, COLOUR_SERVER, 1.0)
	# Faint, because it normally surrounds the camera.
	_box(_predicted_at + lift, half, COLOUR_CLIENT, 0.35)
	_line(_predicted_at + lift, _server_at + lift, severity, 0.9)


## The joining line carries the verdict and fades over DOOR_VERDICT_SEC, long enough to
## watch a refused door swing back onto the cyan.
func _draw_doors() -> void:
	for id: String in _doors:
		var entry: Dictionary = _doors[id]
		var door: Variant = entry.get("body")
		if not (door is Node3D) or not is_instance_valid(door as Node3D):
			continue
		var half: Vector3 = entry.get("half")
		var centre: Vector3 = entry.get("centre")
		var verdict: String = str(entry.get("verdict", ""))
		var fade: float = 1.0
		if not verdict.is_empty():
			fade = clampf(float(entry.get("verdict_sec", 0.0)) / DOOR_VERDICT_SEC, 0.0, 1.0)
		var joint: Color = COLOUR_WARN
		if verdict == "rolled back":
			joint = COLOUR_BAD
		elif verdict == "confirmed":
			joint = COLOUR_GOOD
		var drawn: Transform3D = (door as Node3D).global_transform
		var stood: Transform3D = entry.get("server")
		_oriented_box(drawn, centre, half, COLOUR_CLIENT, 0.8 * fade)
		_oriented_box(stood, centre, half, COLOUR_SERVER, 0.8 * fade)
		_line(drawn * centre, stood * centre, joint, 0.9 * fade)


func _line(from: Vector3, to: Vector3, colour: Color, fade: float) -> void:
	var tinted := Color(colour.r, colour.g, colour.b, fade)
	_mesh.surface_set_color(tinted)
	_mesh.surface_add_vertex(from)
	_mesh.surface_set_color(tinted)
	_mesh.surface_add_vertex(to)


## Turned with the transform, so a door on a hinge (`func_door_rotating`) is drawn swung.
func _oriented_box(at: Transform3D, centre: Vector3, half: Vector3, colour: Color, fade: float) -> void:
	var corners: Array[Vector3] = []
	for x: int in [-1, 1]:
		for y: int in [-1, 1]:
			for z: int in [-1, 1]:
				corners.append(at * (centre + Vector3(half.x * float(x), half.y * float(y), half.z * float(z))))
	for a: int in 8:
		for bit: int in [1, 2, 4]:
			var b: int = a | bit
			if b != a:
				_line(corners[a], corners[b], colour, fade)


func _box(at: Vector3, half: Vector3, colour: Color, fade: float) -> void:
	var corners: Array[Vector3] = []
	for x: int in [-1, 1]:
		for y: int in [-1, 1]:
			for z: int in [-1, 1]:
				corners.append(at + Vector3(half.x * float(x), half.y * float(y), half.z * float(z)))
	# Corner index bits: x = 4, y = 2, z = 1. An edge joins two that differ in one.
	for a: int in 8:
		for bit: int in [1, 2, 4]:
			var b: int = a | bit
			if b != a:
				_line(corners[a], corners[b], colour, fade)
