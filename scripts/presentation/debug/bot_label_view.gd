extends Node3D
## Show each bot's last decision without feeding it back into play. Allocate labels
## only when shown. Follow positions every frame but change text only when necessary
## because every text assignment lays out the label again.

const BotLabel = preload("res://scripts/domain/ai/bot_label.gd")

const REFRESH_HZ: float = 10.0
## Above the actor's origin (24 source units above the feet), a hand over a standing head.
## The text's bottom edge sits here, so the label never covers the bot.
const HEAD_OFFSET_M: float = 1.4
## With `fixed_size` the on-screen em is `FONT_SIZE * PIXEL_SIZE` at any distance. A large
## font at a tiny pixel size is minified until the glyphs fill in, so both are small. The
## outline stays under a quarter of the font, or it eats the strokes.
const FONT_SIZE: int = 24
const PIXEL_SIZE: float = 0.0006
const OUTLINE_SIZE: int = 4

## The text does not name the behaviour: every one has its own colour; unknown is magenta.
const COLOURS: Dictionary = {
	BotLabel.FIGHT: Color(1.0, 0.42, 0.36),
	BotLabel.GO: Color(1.0, 0.86, 0.35),
	BotLabel.ROAM: Color(0.55, 0.92, 0.5),
	BotLabel.EXPLORE: Color(0.5, 0.86, 1.0),
	BotLabel.GUARD: Color(0.72, 0.72, 0.72),
	BotLabel.EVADE: Color(1.0, 0.65, 0.25),
	BotLabel.RETREAT: Color(0.78, 0.62, 1.0),
	BotLabel.DESTROY: Color(0.95, 0.95, 0.95),
	BotLabel.UNKNOWN: Color(1.0, 0.5, 1.0),
}

## A MultiMatchSession, or anything with `brains`, `actors` and `match_state.alive`.
var session: Node3D = null

var _enabled: bool = false
var _labels: Dictionary = {}
var _shown: Dictionary = {}
var _accumulator_s: float = 0.0
## Shows a suite that text is refreshed at a rate, not every frame.
var text_sets: int = 0
var refreshes: int = 0


func _ready() -> void:
	set_process(_enabled)


func configure(new_session: Node3D) -> void:
	session = new_session
	_clear()
	_enabled = _enabled and is_instance_valid(session)
	set_process(_enabled)
	if _enabled:
		refresh()


func is_enabled() -> bool:
	return _enabled


func set_enabled(enabled: bool) -> void:
	if enabled and not is_instance_valid(session):
		enabled = false
	if enabled == _enabled:
		return
	_enabled = enabled
	set_process(enabled)
	if enabled:
		refresh()
	else:
		_clear()


func toggle() -> bool:
	set_enabled(not _enabled)
	return _enabled


## Zero while the view is off.
func label_count() -> int:
	return _labels.size()


func label_for(id: String) -> Label3D:
	return _labels.get(id) as Label3D


func shown_labels() -> Array:
	var rows: Array = []
	if not _enabled:
		return rows
	for id: String in _shown:
		var row: Dictionary = (_shown[id] as Dictionary).duplicate()
		row["id"] = id
		if is_instance_valid(session) and session.has_method("display_name"):
			row["name"] = str(session.call("display_name", id))
		rows.append(row)
	return rows


func attach_to_report(report: Object) -> void:
	if report != null and report.has_method("set_metadata_section"):
		report.call("set_metadata_section", "bot_labels", Callable(self, "shown_labels"))


func _process(delta: float) -> void:
	if not _enabled:
		return
	_accumulator_s += delta
	# While the thinks run on a worker the brains and actors are theirs: wait for the batch.
	if is_instance_valid(session) and session.has_method("think_in_flight") and bool(session.call("think_in_flight")):
		return
	var interval_s: float = 1.0 / REFRESH_HZ
	if _accumulator_s >= interval_s - 0.0001:
		# The remainder is kept: at 60 fps a reset to zero gives nine refreshes a second.
		_accumulator_s = minf(_accumulator_s - interval_s, interval_s)
		refresh()
	_follow_bodies()


func refresh() -> void:
	if not _enabled or not is_instance_valid(session):
		return
	refreshes += 1
	var brains: Dictionary = session.get("brains") as Dictionary
	var actors: Dictionary = session.get("actors") as Dictionary
	var alive: Dictionary = {}
	var state: Variant = session.get("match_state")
	if state is Object:
		alive = (state as Object).get("alive") as Dictionary
	var vacant: Dictionary = {}
	var vacant_value: Variant = session.get("vacant")
	if vacant_value is Dictionary:
		vacant = vacant_value
	_shown.clear()
	for id: String in _labels.keys():
		if not brains.has(id):
			(_labels[id] as Label3D).queue_free()
			_labels.erase(id)
	for id: String in brains:
		var actor: Node3D = actors.get(id) as Node3D
		if not is_instance_valid(actor):
			_hide(id)
			continue
		var label: Label3D = _labels.get(id) as Label3D
		if label == null:
			label = _make_label(id)
		var brain: Dictionary = brains[id]
		var description: Dictionary = BotLabel.describe(str(brain.get("reason", "")), brain.get("memory") as RefCounted, actor.global_position)
		# No plan in Classic, in a mode with no table or with `bot_plans` off: none is claimed.
		description = BotLabel.with_plan(description, str(brain.get("plan", "")), brain.get("temperament", {}) as Dictionary)
		# A hidden (out, spectating), dead or vacant bot's label would hang in the air where it fell.
		var present: bool = actor.is_visible_in_tree() and bool(alive.get(id, false)) and not vacant.has(id)
		label.visible = present
		if not present:
			continue
		_shown[id] = description
		var text: String = BotLabel.text(description)
		if label.text != text:
			label.text = text
			text_sets += 1
		var colour: Color = COLOURS.get(str(description.behaviour), COLOURS[BotLabel.UNKNOWN])
		if label.modulate != colour:
			label.modulate = colour
	_follow_bodies()


func _follow_bodies() -> void:
	if not is_instance_valid(session):
		return
	var actors: Dictionary = session.get("actors") as Dictionary
	for id: String in _labels:
		var label: Label3D = _labels[id]
		if not label.visible:
			continue
		var actor: Node3D = actors.get(id) as Node3D
		if is_instance_valid(actor):
			label.global_position = actor.global_position + Vector3.UP * HEAD_OFFSET_M


func _make_label(id: String) -> Label3D:
	var label := Label3D.new()
	label.name = "BotLabel_%s" % id
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.no_depth_test = true
	label.fixed_size = true
	label.shaded = false
	label.double_sided = true
	label.pixel_size = PIXEL_SIZE
	label.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	label.font_size = FONT_SIZE
	label.outline_size = OUTLINE_SIZE
	label.outline_modulate = Color(0.0, 0.0, 0.0, 0.9)
	label.render_priority = 100
	label.outline_render_priority = 99
	label.visible = false
	label.top_level = true
	add_child(label)
	_labels[id] = label
	return label


func _hide(id: String) -> void:
	var label: Label3D = _labels.get(id) as Label3D
	if label != null:
		label.visible = false


func _clear() -> void:
	for label: Label3D in _labels.values():
		if is_instance_valid(label):
			label.queue_free()
	_labels.clear()
	_shown.clear()
