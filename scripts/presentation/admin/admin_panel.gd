extends "res://scripts/presentation/admin/admin_tabbed_panel.gd"
## Sends every edit through the host's admin command interface and draws what comes back, with the
## bar of changes that wait for a new match.

signal refused(reason: String, text: String)

const AdminCommand = preload("res://scripts/domain/admin/admin_command.gd")

const PANEL_SIZE := Vector2(1720.0, 920.0)
const MAP_COLUMNS := 4
const POLL_SECONDS := 0.25
const STATUS_SECONDS := 4.0

var _source: Object = null
var _revision: int = -1
var _status := Label.new()
var _poll_timer := Timer.new()
var _status_timer := Timer.new()
var _pending_bar := PanelContainer.new()
var _pending_text := Label.new()
var _apply_now: Button
var _apply_later: Button
var _discard: Button
var _cancel_apply: Button


func _init() -> void:
	super("Server admin", PANEL_SIZE, SeatBoard.ALL_OPS, MAP_COLUMNS)
	name = "AdminPanel"
	_status.name = "StatusLine"
	_status.theme_type_variation = Look.NOTICE_LABEL
	_status.custom_minimum_size.y = UiScale.space(28.0)
	_status.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_status.clip_text = true
	_body.add_child(_status)
	_build_pending_bar()
	_poll_timer.name = "PollTimer"
	_poll_timer.wait_time = POLL_SECONDS
	_poll_timer.timeout.connect(poll)
	add_child(_poll_timer)
	_status_timer.name = "StatusTimer"
	_status_timer.wait_time = STATUS_SECONDS
	_status_timer.one_shot = true
	_status_timer.timeout.connect(func() -> void: _w.text(_status, ""))
	add_child(_status_timer)


## A source without the two contract methods leaves the panel empty and unopenable.
func configure(source: Object) -> void:
	_source = source
	_revision = -1
	if _is_open:
		refresh()


func open() -> void:
	if _is_open or not _offers_contract():
		return
	super()
	_poll_timer.start()


func close() -> void:
	_poll_timer.stop()
	super()


func refresh() -> void:
	if _offers_contract():
		_accept(_source.call("admin_state") as Dictionary)


## Redraws only on a new revision.
func poll() -> void:
	if not _is_open or not _offers_contract():
		return
	var fresh: Dictionary = _source.call("admin_state") as Dictionary
	if int(fresh.get("revision", -1)) != _revision:
		_accept(fresh)


## For a remote source's late verdict: shown as a synchronous refusal is. Redraws nothing;
## the state that follows does.
func show_refusal(reason: String) -> void:
	var words: String = AdminCommand.refusal_text(reason)
	_w.text(_status, words)
	_status_timer.start()
	refused.emit(reason, words)


## Not `_unhandled_input`: the player controller eats Esc there.
func _shortcut_input(event: InputEvent) -> void:
	var key: InputEventKey = event as InputEventKey
	if _is_open and key != null and key.pressed and not key.echo and key.physical_keycode == KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		close()


func _offers_contract() -> bool:
	return is_instance_valid(_source) and _source.has_method("admin_state") and _source.has_method("request_admin")


func _build_pending_bar() -> void:
	_pending_bar.name = "PendingBar"
	_pending_bar.theme_type_variation = MenuLook.PENDING_BAR
	_pending_bar.visible = false
	_body.add_child(_pending_bar)
	var row := HBoxContainer.new()
	row.name = "Row"
	row.add_theme_constant_override("separation", UiScale.gap(10))
	_pending_bar.add_child(row)
	_pending_text.name = "PendingText"
	_pending_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_pending_text.custom_minimum_size.x = UiScale.space(500.0)
	_pending_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_pending_text.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(_pending_text)
	_apply_now = _bar_button(row, "ApplyNowButton", "Apply now", {"op": "apply", "when": "now"})
	_apply_now.theme_type_variation = MenuLook.PRIMARY_BUTTON
	_apply_later = _bar_button(row, "ApplyLaterButton", "After this match", {"op": "apply", "when": "match_end"})
	_discard = _bar_button(row, "DiscardButton", "Discard", {"op": "discard"})
	_cancel_apply = _bar_button(row, "CancelApplyButton", "Cancel", {"op": "cancel_apply"})
	_cancel_apply.visible = false


func _bar_button(parent: Control, button_name: String, label: String, command: Dictionary) -> Button:
	var button := Button.new()
	button.name = button_name
	button.text = label
	button.pressed.connect(_send.bind(command))
	parent.add_child(button)
	return button


## Redraws at once, so a control the source did not honour snaps back.
func _send(command: Dictionary) -> void:
	if not _offers_contract():
		return
	var answer: Dictionary = _source.call("request_admin", command) as Dictionary
	# A pending answer is neither yes nor no: a later state carries the verdict.
	if not bool(answer.get("pending", false)) and not bool(answer.get("accepted", false)):
		show_refusal(str(answer.get("reason", "")))
	refresh()


func _accept(state: Dictionary) -> void:
	_revision = int(state.get("revision", -1))
	_draw_pages(state, Copy.next_mode(state), Copy.staged_map(state), Copy.match_options(state))
	var bar: Dictionary = Copy.pending_bar(state)
	_w.shown(_pending_bar, bool(bar["visible"]))
	_w.text(_pending_text, str(bar["text"]))
	_w.shown(_apply_now, bool(bar["apply_now"]))
	_w.shown(_apply_later, bool(bar["after_match"]))
	_w.shown(_discard, bool(bar["discard"]))
	_w.shown(_cancel_apply, bool(bar["cancel"]))


func view() -> Dictionary:
	return super().merged({
		"revision": _revision, "status": _status.text,
		"pending": {
			"visible": _pending_bar.visible, "text": _pending_text.text,
			"apply_now": _apply_now.visible, "after_match": _apply_later.visible,
			"discard": _discard.visible, "cancel": _cancel_apply.visible,
		},
	})
