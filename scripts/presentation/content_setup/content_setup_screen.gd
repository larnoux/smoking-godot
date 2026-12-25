# SPDX-License-Identifier: GPL-2.0-or-later
extends Control

const ContentSetupFlow := preload("res://scripts/domain/content/content_setup_flow.gd")
const SetupCapacity := preload("res://scripts/adapters/content/setup_capacity.gd")
const ContentSetupText := preload("res://scripts/domain/content/content_setup_text.gd")
const ContentSetupProgress := preload("res://scripts/domain/content/content_setup_progress.gd")
const ContentSetupPaths := preload("res://scripts/adapters/content/content_setup_paths.gd")
const ImporterProcess := preload("res://scripts/adapters/content/importer_process.gd")
const GameFolderLocator := preload("res://scripts/adapters/content/game_folder_locator.gd")
const OriginalGameDownload := preload("res://scripts/adapters/content/original_game_download.gd")
const OriginalGameSource := preload("res://scripts/domain/content/original_game_source.gd")
const MenuCleanSkin := preload("res://scripts/presentation/menu/menu_clean_skin.gd")
const UiScale := preload("res://scripts/presentation/ui/ui_scale.gd")
const MenuLook := preload("res://scripts/presentation/ui/menu_look.gd")
const SetupTabletop := preload("res://scripts/presentation/content_setup/setup_tabletop.gd")
const SetupInstallOptions := preload("res://scripts/presentation/content_setup/setup_install_options.gd")
const SetupTabletopCopy := preload("res://scripts/presentation/content_setup/setup_tabletop_copy.gd")

signal leave_requested()
signal restart_requested()
signal shortcut_requested()
signal manage_requested()

## A chatty importer cannot grow the screen without bound.
const MAX_DIAGNOSTIC_LINES := 120
const MAX_DIAGNOSTIC_CHARS := 400

## In screen order, the first shown being primary; a refused folder puts "another" first (`_order_row`).
const ACTIONS: Array[String] = ["restart", "start", "choose", "retry", "cancel", "another", "leave"]

## Base units, fixed across states so the title and buttons never move; a taller state scrolls.
const PANEL_WIDTH_BASE := 1400.0
const PANEL_HEIGHT_BASE := 990.0
const RAIL_WIDTH_BASE := 290.0
const PAD_BASE := MenuLook.PANEL_PAD_X
const FOOTER_PAD_BASE := MenuLook.FOOTER_PAD_Y
const LOG_MAX_LINES := 6
const DETAIL_LINES := 4
## Base units: a main bar a player notices, and thin group bars that do not compete with it.
const BAR_HEIGHT_BASE := 16.0
const GROUP_BAR_HEIGHT_BASE := 7.0
const GROUP_LABEL_BASE := 230.0
const GROUP_COUNT_BASE := 80.0
## "471 / 471 MB" fits on one line.
const DOWNLOAD_COUNT_BASE := 220.0
const CAPTION_BASE := 150.0
const MAX_OFFERS := 3
const OPTION_GAP_BASE := 12.0

## False for a test, which presses the buttons but never shows a window.
var open_dialog_on_choose: bool = true
var locate_on_open: bool = true
var download_source: Dictionary = {"url": OriginalGameSource.URL, "host": OriginalGameSource.HOST,
	"size": OriginalGameSource.SIZE_BYTES, "title": OriginalGameSource.TITLE}
var download_folder: String = ""
var download_settings: Dictionary = {}
## Set before adding the screen to the tree. Null selects the launcher flag.
var use_tabletop: Variant = null
## Free-space probe for the store and the download destination; set by the portable host.
var capacity_probe: Callable
## Previously verified source supplied by the portable host, checked with the other location hints.
var previous_source: String = ""

var _configured: bool = false
var _importer: Dictionary = {}
var _store: String = ""
var _user_data_dir: String = ""
var _prefill: String = ""
var _prefix := PackedStringArray()
var _suffix := PackedStringArray()
var _start_reason: String = ""

var _skin := MenuCleanSkin.new()
var _flow: ContentSetupFlow = null
var _runner: ImporterProcess = null
var _run_counter: int = 0
var _rng := RandomNumberGenerator.new()
var _diagnostics: Array[String] = []
var _log_dirty: bool = false
var _last_state: String = ""
var _log_shown: String = ""

var _buttons: Dictionary = {}
var _dialog: FileDialog = null
var _title: Label = null
var _message: Label = null
var _source_row: HBoxContainer = null
var _source_edit: TextEdit = null
var _plan_label: Label = null
var _plan_card: PanelContainer = null
var _progress_box: VBoxContainer = null
var _phase_label: Label = null
var _item_label: Label = null
var _bar: ProgressBar = null
var _count_label: Label = null
var _status_row: HBoxContainer = null
var _percent_label: Label = null
var _eta_label: Label = null
var _group_bars: HBoxContainer = null
var _group_columns: Array[VBoxContainer] = []
var _group_rows: Dictionary = {}
var _running_label: Label = null
var _resume_label: Label = null
var _failed_label: Label = null
var _log: RichTextLabel = null
var _log_frame: PanelContainer = null
var _failure_box: VBoxContainer = null
var _detail_caption: Label = null
var _detail_edit: TextEdit = null
var _tech_toggle: CheckBox = null
var _tech_box: GridContainer = null
var _reason_edit: TextEdit = null
var _exit_edit: TextEdit = null
var _report_edit: TextEdit = null
var _done_box: HBoxContainer = null
var _generation_edit: TextEdit = null
var _source_options: VBoxContainer = null
var _given := PackedStringArray()
var _has_given: bool = false
var _found := PackedStringArray()
## -1: no search was made.
var _located: int = -1
var _offer_buttons: Array[Button] = []
var _download_button: Button = null
var _downloader: OriginalGameDownload = null
## step -> `{"state", "done", "total"}` as last polled.
var _download_steps: Dictionary = {}
var _download_bars: VBoxContainer = null
var _download_rows: Dictionary = {}
var _steps: Array[Dictionary] = []
var _row: HBoxContainer = null
var _tabletop: SetupTabletop
var _tabletop_panel: PanelContainer
var _portable_download: Button
var _tabletop_body: ScrollContainer
var _install_options: SetupInstallOptions
var allow_destination := false
var _windows_install := OS.get_environment("SG_WINDOWS_INSTALL") == "1"
var _destination: FileDialog
# A locator match is only a hint. Only a verified plan can reach the import button.
var _pending_sources := PackedStringArray()
var _discovering := false
var _import_requested := false
var _searched := false
var _rejected_candidates := false
var _browse_from: String = ""
var _log_toggle: Button
var _download_instead: Button
var _download_confirm: ConfirmationDialog
var _copy_error: Button
var _shortcut_note: Label
var _shortcut_sent: bool = false
var _capacity: Dictionary = {}
var _capacity_key: String = ""
var _capacity_for_download: bool = false
var _help: AcceptDialog

## A thin bar's fill by tone.
var _group_fills: Dictionary = {}


## Anchors set once inside a `Window` parent are not applied: the screen would stay zero-sized.
func _init() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)


func configure(importer: Dictionary, store: String, user_data_dir: String, source: String = "",
		program_prefix: PackedStringArray = PackedStringArray(),
		program_suffix: PackedStringArray = PackedStringArray()) -> void:
	_importer = importer
	_store = store
	_user_data_dir = user_data_dir
	_prefill = source
	_prefix = program_prefix
	_suffix = program_suffix
	_configured = true


## The token the game's start printed when it found no usable content. Safe after `_ready` too.
func set_start_reason(reason: String) -> void:
	_start_reason = reason
	if _flow != null:
		_refresh()


func _ready() -> void:
	_rng.randomize()
	if not _configured:
		_configure_from_arguments()
	var modern := bool(use_tabletop) if use_tabletop != null else OS.get_environment("SG_SETUP_V2") == "1"
	if modern:
		_tabletop = SetupTabletop.new(OS.get_environment("SG_SETUP_ART"))
		theme = _tabletop.theme()
	else:
		theme = MenuLook.theme()
	_group_fills = {ContentSetupProgress.TONE_RUNNING: MenuLook.flat(MenuLook.ACCENT, 2),
		ContentSetupProgress.TONE_WAITING: MenuLook.flat(MenuLook.ACCENT.darkened(0.3), 2),
		ContentSetupProgress.TONE_FINISHED: MenuLook.flat(MenuLook.muted().darkened(0.25), 2)}
	_build()
	_flow = ContentSetupFlow.new(_store, _fresh_run_id, _report_path_for)
	_flow.set_download_offered(not _download_url().is_empty())
	if not bool(_importer.get("ok", false)):
		_apply(_flow.importer_unavailable(String(_importer.get("reason", ContentSetupFlow.IMPORTER_MISSING)),
			String(_importer.get("detail", ""))))
	elif not _prefill.is_empty():
		_apply(_flow.choose_source(_prefill))
	_refresh()


func _exit_tree() -> void:
	# End of input cancels a run; it gets ImporterProcess.CLOSE_WAIT_MSEC before it is killed.
	if _runner != null:
		_runner.close()
		_runner = null
	# Joins the thread once its zip and staging folder are removed; `close` is safe twice.
	if _downloader != null:
		_downloader.close()
		_downloader = null


func _process(_delta: float) -> void:
	var changed := false
	if _downloader != null:
		changed = _poll_download()
	if _runner == null:
		if changed:
			_refresh()
		return
	for item: Dictionary in _runner.poll():
		changed = true
		if String(item["kind"]) == "event":
			_flow.event_arrived(item["event"], Time.get_ticks_msec())
		else:
			_add_diagnostic(String(item["text"]))
	if not _runner.is_running() and not _runner.outcome().is_empty():
		_finish_run()
		changed = true
	if changed:
		_refresh()


func flow() -> ContentSetupFlow:
	return _flow


func action_button(action: String) -> Button:
	return _buttons.get(action) as Button


## The host creates the shortcut only after verified completion.
func wants_shortcut() -> bool:
	return _tabletop != null and _flow != null and _flow.state() == ContentSetupFlow.DONE \
		and _install_options.wants_shortcut()


## A verified source can be persisted on any exit from completion, including the window close.
func verified_source() -> String:
	return _flow.source_folder() if _flow != null and _flow.state() == ContentSetupFlow.DONE else ""


func shortcut_result(ok: bool) -> void:
	if _shortcut_note != null:
		_shortcut_note.text = "Desktop shortcut created." if ok else \
			"The desktop shortcut could not be created. Open Smokin' Guns from the extracted folder."
		_shortcut_note.show()


func folder_dialog() -> FileDialog:
	return _dialog


func diagnostic_lines() -> Array[String]:
	return _diagnostics.duplicate()


func runner_pid() -> int:
	return _runner.pid() if _runner != null else -1


## The folder dialog's `dir_selected`, and an offered folder's button.
func choose_directory(path: String) -> void:
	if _flow == null:
		return
	if _tabletop == null:
		_apply(_flow.choose_source(path))
	elif _flow.can_choose_source() or _flow.can_choose_another():
		_browse_from = path
		var candidates := GameFolderLocator.probe(PackedStringArray([path]))
		if candidates.is_empty():
			candidates.append(path)
		_check_sources(candidates, true)
	_refresh()


func _check_sources(paths: PackedStringArray, requested: bool) -> void:
	_discovering = not requested
	_import_requested = requested
	_pending_sources = paths.duplicate()
	_next_source()


func _next_source() -> void:
	if _flow.can_choose_another():
		_apply(_flow.choose_another())
	var path := _pending_sources[0]
	_pending_sources.remove_at(0)
	_apply(_flow.choose_source(path))


func _after_portable_check() -> void:
	var state := _flow.state()
	if state == ContentSetupFlow.FAILED:
		var failure := _flow.failure_info()
		# A bad original is a reason to check the next match. Never mask a broken importer.
		if failure.get("command") == ContentSetupFlow.COMMAND_INSPECT and failure.get("reason") in [
				"source_missing", "source_invalid", "unsupported_source", "archive_missing", "archive_is_link",
				"archive_unreadable", "source_busy", "too_many_members", "archive_expands_too_large",
				"compression_ratio_too_high", "duplicate_member", "member_is_link"]:
			if not _pending_sources.is_empty():
				_next_source()
				return
			if _discovering:
				_rejected_candidates = true
				_apply(_flow.choose_another())
	elif state == ContentSetupFlow.PLANNED:
		# A folder confirmation or Download & Import is already consent. Detection alone isn't.
		_capacity_key = ""
		if _import_requested and _check_capacity(false):
			_apply(_flow.start())
	elif state != ContentSetupFlow.CANCELLED:
		return
	_pending_sources.clear()
	_discovering = false


## The search's answer, instead of looking. In `need_source` the offers change at once.
func offer_folders(folders: PackedStringArray) -> void:
	_given = folders.duplicate()
	_has_given = true
	if _flow != null and _flow.state() == ContentSetupFlow.NEED_SOURCE:
		_searched = false
		_find_folders()
		_refresh()
		_focus_first()


## All of it, beyond `MAX_OFFERS`; [] when no search was made or outside `need_source`.
func found_folders() -> PackedStringArray:
	return _found.duplicate()


func offer_buttons() -> Array[Button]:
	return _offer_buttons.duplicate()


## Look for downloads from this and earlier installations before the usual locations.
static func locate_extra() -> PackedStringArray:
	var local_data := ContentSetupPaths.local_data_dir()
	var extra := PackedStringArray([ContentSetupPaths.original_folder(local_data)])
	if OS.get_environment("SG_WINDOWS_INSTALL") == "1" and not local_data.is_empty():
		extra.append(local_data.path_join(ContentSetupPaths.VENDOR_FOLDER).path_join(ContentSetupPaths.ORIGINAL_FOLDER))
	return extra


func download_target() -> String:
	if not download_folder.is_empty():
		return download_folder
	return ContentSetupPaths.original_folder(ContentSetupPaths.local_data_dir())


func download_button() -> Button:
	return _download_button


## Null while no download runs.
func downloader() -> Node:
	return _downloader


func _download_url() -> String:
	return String(download_source.get("url", "")).strip_edges()


func _apply(effects: Array[Dictionary]) -> void:
	for effect: Dictionary in effects:
		match String(effect["kind"]):
			ContentSetupFlow.EFFECT_RUN:
				_start_run(effect)
			ContentSetupFlow.EFFECT_DOWNLOAD:
				_start_download()
			ContentSetupFlow.EFFECT_CANCEL:
				# At most one of the two is going.
				if _downloader != null:
					_downloader.cancel()
				elif _runner != null:
					_runner.request_cancel()
			ContentSetupFlow.EFFECT_LEAVE:
				leave_requested.emit()
			ContentSetupFlow.EFFECT_RESTART:
				restart_requested.emit()


func _start_run(effect: Dictionary) -> void:
	_diagnostics.clear()
	_log_dirty = true
	var report := ContentSetupPaths.prepare_report(_user_data_dir, String(effect["run_id"]),
		String(effect["source"]), String(effect["store"]))
	if report.is_empty() or report != String(effect["report"]):
		_apply(_flow.run_ended({"status": "failed", "reason": ContentSetupFlow.REPORT_PATH_UNAVAILABLE,
			"detail": "the folder for the installer's report could not be made", "exit_code": -1}, {}))
		return
	var arguments := PackedStringArray()
	match String(effect["command"]):
		ContentSetupFlow.COMMAND_INSPECT:
			arguments = ImporterProcess.inspect_arguments(String(effect["source"]), report)
		ContentSetupFlow.COMMAND_PLAN:
			arguments = ImporterProcess.plan_arguments(String(effect["source"]), String(effect["store"]),
				String(effect["profile"]), report)
		_:
			arguments = ImporterProcess.import_arguments(String(effect["source"]), String(effect["store"]),
				String(effect["profile"]), String(effect["run_id"]), report)
	_runner = ImporterProcess.new()
	# A start that fails has its outcome at once; `_process` hands it to the flow like any other.
	_runner.start(String(_importer.get("path", "")), _prefix + arguments + _suffix)


func _start_download() -> void:
	_download_steps = ContentSetupProgress.fresh_steps()
	_downloader = OriginalGameDownload.new()
	_downloader.name = "Download"
	for key: String in download_settings:
		_downloader.set(key, download_settings[key])
	add_child(_downloader)
	# A refusal or a reused earlier unpack is the outcome at once; the next frame hands it on.
	_downloader.start(_download_url(), download_target())


## The node is closed and freed before its end goes to the flow. Always true: the bars move.
func _poll_download() -> bool:
	ContentSetupProgress.note_progress(_download_steps, _downloader.progress())
	var outcome: Dictionary = _downloader.outcome()
	if outcome.is_empty():
		return true
	if String(outcome.get("status", "")) == OriginalGameDownload.STATUS_OK:
		ContentSetupProgress.mark_all_done(_download_steps)
	var finished := _downloader
	_downloader = null
	finished.close()
	remove_child(finished)
	finished.queue_free()
	_apply(_flow.download_ended(outcome))
	return true


func _finish_run() -> void:
	var outcome := _runner.outcome()
	var report := _read_report(_flow.current_report_path())
	var finished := _runner
	_runner = null
	finished.close()
	_apply(_flow.run_ended(outcome, report))
	if _tabletop != null:
		_after_portable_check()


## `{}` when there is none or it cannot be read; not an error: the outcome says what happened.
func _read_report(path: String) -> Dictionary:
	if path.is_empty() or not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	return parsed if parsed is Dictionary else {}


## Fresh across launches too: the importer refuses a name its store has seen. 15 characters.
func _fresh_run_id() -> String:
	_run_counter += 1
	if _tabletop != null and _store.to_utf16_buffer().size() > 170:
		# Keep long profile paths within the portable importer's staging path budget.
		return "%06x" % (_rng.randi() & 0xffffff)
	return "s%x%02x%04x" % [int(Time.get_unix_time_from_system()), _run_counter & 0xff,
		_rng.randi() & 0xffff]


func _report_path_for(run_id: String, source: String, store: String) -> String:
	return ContentSetupPaths.report_path(_user_data_dir, run_id, source, store)


func _configure_from_arguments() -> void:
	var arguments := OS.get_cmdline_user_args()
	var located := ImporterProcess.locate(OS.get_executable_path(), arguments)
	var store := ContentSetupPaths.process_store(arguments)
	var source := ContentSetupPaths.source_argument(arguments)
	var importer := located
	if bool(located["ok"]) and not bool(store["ok"]):
		importer = {"ok": false, "reason": ContentSetupFlow.INVALID_REQUEST, "detail": String(store["path"])}
	elif bool(located["ok"]) and not bool(source["ok"]):
		importer = {"ok": false, "reason": ContentSetupFlow.INVALID_REQUEST, "detail": String(source["path"])}
	configure(importer, String(store.get("value", "")), OS.get_user_data_dir(),
		String(source.get("value", "")))


func _add_diagnostic(text: String) -> void:
	_diagnostics.append(text if text.length() <= MAX_DIAGNOSTIC_CHARS else text.left(MAX_DIAGNOSTIC_CHARS) + "...")
	if _diagnostics.size() > MAX_DIAGNOSTIC_LINES:
		_diagnostics = _diagnostics.slice(_diagnostics.size() - MAX_DIAGNOSTIC_LINES)
	_log_dirty = true


func _open_dialog() -> void:
	if open_dialog_on_choose and _dialog != null:
		if _tabletop == null:
			_dialog.popup_centered_ratio(0.7)
			return
		if not _browse_from.is_empty():
			_dialog.current_dir = _browse_from
		elif DirAccess.dir_exists_absolute(_flow.source_folder()):
			_dialog.current_dir = _flow.source_folder()
		else:
			_dialog.current_dir = OS.get_system_dir(OS.SYSTEM_DIR_DOCUMENTS)
		_dialog.popup_centered_ratio(0.84)


func _on_pressed(action: String) -> void:
	if _flow == null:
		return
	match action:
		"choose":
			_open_dialog()
		"start":
			if _tabletop == null or _check_capacity(false):
				_apply(_flow.start())
		"cancel":
			_apply(_flow.cancel())
		"retry":
			var command := _retry_command()
			if _tabletop == null or command not in [ContentSetupFlow.COMMAND_DOWNLOAD, ContentSetupFlow.COMMAND_IMPORT] \
					or _check_capacity(command == ContentSetupFlow.COMMAND_DOWNLOAD):
				_apply(_flow.retry())
		"another":
			if _tabletop == null:
				_apply(_flow.choose_another())
				_refresh()
			_open_dialog()
		"leave":
			_apply(_flow.leave())
		"restart":
			_apply(_flow.restart())
	_refresh()


func _build() -> void:
	var panel := PanelContainer.new()
	panel.name = "Panel"
	if _tabletop == null:
		var backdrop := ColorRect.new()
		backdrop.name = "Backdrop"
		backdrop.color = MenuLook.backdrop()
		backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
		add_child(backdrop)
		var center := CenterContainer.new()
		center.name = "Center"
		center.set_anchors_preset(Control.PRESET_FULL_RECT)
		add_child(center)
		panel.custom_minimum_size = Vector2(UiScale.space(PANEL_WIDTH_BASE), UiScale.space(PANEL_HEIGHT_BASE))
		center.add_child(panel)
	else:
		_tabletop.build_backdrop(self)
		_tabletop_panel = panel
		var surface := SetupTabletop.box(SetupTabletop.PANEL)
		surface.shadow_color = Color("06030199")
		surface.shadow_size = 12
		surface.shadow_offset = Vector2(0, 5)
		panel.add_theme_stylebox_override("panel", surface)
		add_child(panel)
		resized.connect(_fit_tabletop_panel)
		panel.minimum_size_changed.connect(_fit_tabletop_panel, CONNECT_DEFERRED)
	var frame := HBoxContainer.new()
	frame.name = "Frame"
	frame.add_theme_constant_override("separation", 0)
	panel.add_child(frame)
	if _tabletop == null:
		frame.add_child(_build_rail())
	var main := VBoxContainer.new()
	main.name = "Main"
	main.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	main.add_theme_constant_override("separation", 0)
	frame.add_child(main)
	var margin := MarginContainer.new()
	margin.name = "Margin"
	margin.size_flags_vertical = Control.SIZE_EXPAND_FILL
	for side: String in ["left", "right", "top"]:
		margin.add_theme_constant_override("margin_" + side, int(UiScale.space(PAD_BASE)))
	margin.add_theme_constant_override("margin_bottom", int(UiScale.space(PAD_BASE * 0.5)))
	main.add_child(margin)
	var column := VBoxContainer.new()
	column.name = "Column"
	column.add_theme_constant_override("separation", _skin.row_separation())
	margin.add_child(column)
	if _tabletop != null:
		_build_tabletop_header(column)

	_title = Label.new()
	_title.name = "Title"
	_title.add_theme_font_size_override("font_size", _skin.title_font_size())
	if _tabletop != null:
		_tabletop.headline(_title)
	column.add_child(_title)
	_message = _wrapped_label("Message", column)
	MenuLook.set_tone(_message, MenuLook.MUTED_LABEL)
	var gap := Control.new()
	gap.name = "HeadGap"
	gap.custom_minimum_size.y = UiScale.space(10.0)
	gap.visible = _tabletop == null
	column.add_child(gap)

	var body := ScrollContainer.new()
	body.name = "Body"
	body.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	if _tabletop != null:
		body.follow_focus = true
		_tabletop_body = body
	column.add_child(body)
	var content := VBoxContainer.new()
	content.name = "Content"
	content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content.add_theme_constant_override("separation", int(UiScale.space(16.0)))
	body.add_child(content)

	_source_row = HBoxContainer.new()
	_source_row.name = "SourceRow"
	_source_row.add_theme_constant_override("separation", _skin.control_separation())
	content.add_child(_source_row)
	_source_row.add_child(_caption("Folder"))
	_source_edit = _selectable_text("SourceEdit")
	_source_row.add_child(_source_edit)

	_source_options = VBoxContainer.new()
	_source_options.name = "SourceOptions"
	_source_options.add_theme_constant_override("separation", int(UiScale.space(OPTION_GAP_BASE)))
	content.add_child(_source_options)

	_plan_card = PanelContainer.new()
	_plan_card.name = "PlanCard"
	var card := MenuLook.flat(MenuLook.card(), MenuLook.CORNER)
	MenuLook.pad(card, 22.0, 16.0)
	if _tabletop != null:
		card = SetupTabletop.box(SetupTabletop.INSET, 14, 10)
	_plan_card.add_theme_stylebox_override("panel", card)
	content.add_child(_plan_card)
	_plan_label = _wrapped_label("PlanLabel", _plan_card)
	_plan_label.add_theme_constant_override("line_spacing", int(UiScale.space(8.0)))

	_progress_box = VBoxContainer.new()
	_progress_box.name = "ProgressBox"
	_progress_box.add_theme_constant_override("separation", int(UiScale.space(9.0)))
	content.add_child(_progress_box)
	_phase_label = _wrapped_label("PhaseLabel", _progress_box)
	_item_label = _wrapped_label("ItemLabel", _progress_box)
	MenuLook.set_tone(_item_label, MenuLook.MUTED_LABEL)
	_bar = ProgressBar.new()
	_bar.name = "Bar"
	_bar.show_percentage = false
	_bar.custom_minimum_size.y = UiScale.space(BAR_HEIGHT_BASE)
	_progress_box.add_child(_bar)
	# Only an importer that reports its units fills the rest.
	_status_row = HBoxContainer.new()
	_status_row.name = "StatusRow"
	_progress_box.add_child(_status_row)
	_percent_label = Label.new()
	_percent_label.name = "PercentLabel"
	_percent_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_row.add_child(_percent_label)
	_eta_label = Label.new()
	_eta_label.name = "EtaLabel"
	_eta_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_status_row.add_child(_eta_label)
	_count_label = _wrapped_label("CountLabel", _progress_box)
	_build_group_bars(_progress_box)
	_running_label = _wrapped_label("RunningLabel", _progress_box)
	_resume_label = _wrapped_label("ResumeLabel", _progress_box)
	for label: Label in [_eta_label, _count_label, _running_label, _resume_label]:
		MenuLook.set_tone(label, MenuLook.MUTED_LABEL)
	_failed_label = _wrapped_label("FailedLabel", _progress_box)
	for label: Label in [_running_label, _resume_label, _failed_label]:
		label.add_theme_font_size_override("font_size", _skin.help_font_size() + 1)

	_log = RichTextLabel.new()
	_log.name = "Log"
	_log.bbcode_enabled = false
	_log.scroll_active = true
	_log.scroll_following = true
	_log.selection_enabled = true
	_log.focus_mode = Control.FOCUS_NONE
	_log.add_theme_font_size_override("normal_font_size", _skin.help_font_size())
	_log.add_theme_color_override("default_color", MenuLook.muted())
	_log.add_theme_color_override("selection_color", MenuLook.selection())
	# The frame pads: a RichTextLabel's own padding shows a sliver of the line above the first.
	_log.add_theme_stylebox_override("normal", StyleBoxEmpty.new())
	_log.resized.connect(_fit_log)
	_log_frame = PanelContainer.new()
	_log_frame.name = "LogFrame"
	_log_frame.add_theme_stylebox_override("panel", MenuLook.field_box())
	_log_frame.add_child(_log)
	content.add_child(_log_frame)

	_failure_box = VBoxContainer.new()
	_failure_box.name = "FailureBox"
	_failure_box.add_theme_constant_override("separation", _skin.row_separation())
	content.add_child(_failure_box)
	_detail_caption = Label.new()
	_detail_caption.text = "Details"
	MenuLook.set_tone(_detail_caption, MenuLook.MUTED_LABEL)
	_detail_caption.add_theme_font_size_override("font_size", _skin.help_font_size() + 1)
	_failure_box.add_child(_detail_caption)
	_detail_edit = _selectable_text("DetailEdit")
	_detail_edit.scroll_fit_content_height = false
	_detail_edit.resized.connect(_fit_detail)
	_failure_box.add_child(_detail_edit)
	_tech_toggle = CheckBox.new()
	_tech_toggle.name = "TechnicalToggle"
	_tech_toggle.theme_type_variation = MenuLook.DISCLOSURE_TOGGLE
	_tech_toggle.text = "Technical details"
	_tech_toggle.toggled.connect(_on_technical_toggled)
	_failure_box.add_child(_tech_toggle)
	_tech_box = GridContainer.new()
	_tech_box.name = "TechBox"
	_tech_box.columns = 2
	_tech_box.add_theme_constant_override("h_separation", _skin.control_separation())
	_tech_box.add_theme_constant_override("v_separation", _skin.row_separation())
	_failure_box.add_child(_tech_box)
	_reason_edit = _captioned_text("Reason code", "ReasonEdit", _tech_box)
	_exit_edit = _captioned_text("Exit code", "ExitEdit", _tech_box)
	_report_edit = _captioned_text("Report", "ReportEdit", _tech_box)

	_done_box = HBoxContainer.new()
	_done_box.name = "DoneBox"
	_done_box.add_theme_constant_override("separation", _skin.control_separation())
	content.add_child(_done_box)
	_done_box.add_child(_caption("Content id"))
	_generation_edit = _selectable_text("GenerationEdit")
	_done_box.add_child(_generation_edit)
	if _tabletop != null:
		_build_tabletop_content(content)

	# The row fills the band, so where it starts never depends on which buttons a state shows.
	var footer := PanelContainer.new()
	footer.name = "Footer"
	var band := MenuLook.flat(MenuLook.footer(), 0)
	band.corner_radius_bottom_right = MenuLook.CORNER
	MenuLook.pad(band, PAD_BASE, FOOTER_PAD_BASE)
	if _tabletop != null:
		band = SetupTabletop.box(SetupTabletop.FOOTER, 22, 12)
	footer.add_theme_stylebox_override("panel", band)
	main.add_child(footer)
	_row = HBoxContainer.new()
	_row.name = "Buttons"
	_row.alignment = BoxContainer.ALIGNMENT_END
	_row.add_theme_constant_override("separation", int(UiScale.space(14.0)))
	footer.add_child(_row)
	if _tabletop != null:
		_build_tabletop_footer()
	for action: String in ACTIONS:
		var button := Button.new()
		button.name = action.capitalize().replace(" ", "") + "Button"
		button.text = ContentSetupText.button_label(action)
		button.pressed.connect(_on_pressed.bind(action))
		_row.add_child(button)
		_buttons[action] = button

	_dialog = FileDialog.new()
	_dialog.name = "FolderDialog"
	_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
	_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_dialog.title = "Choose the Smokin' Guns 1.1 folder"
	_dialog.dir_selected.connect(choose_directory)
	if _tabletop != null:
		_dialog.title = "Choose your Smokin’ Guns 1.1 folder"
		_dialog.ok_button_text = "Import assets"
		_dialog.display_mode = FileDialog.DISPLAY_LIST
		_tabletop.dress_dialog(_dialog, theme, true)
	add_child(_dialog)

	_fit_detail()


func _fit_detail() -> void:
	var lines := clampi(_detail_edit.get_total_visible_line_count(), 1, DETAIL_LINES)
	_detail_edit.custom_minimum_size.y = float(_detail_edit.get_line_height() * lines) \
		+ _detail_edit.get_theme_stylebox("normal").get_minimum_size().y


func _wrapped_label(label_name: String, parent: Control) -> Label:
	var label := Label.new()
	label.name = label_name
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	parent.add_child(label)
	return label


## Uneditable values read as wrapped text to select and copy, not as a disabled input.
func _selectable_text(edit_name: String) -> TextEdit:
	var edit := TextEdit.new()
	edit.name = edit_name
	edit.editable = false
	edit.selecting_enabled = true
	edit.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	edit.scroll_fit_content_height = true
	edit.deselect_on_focus_loss_enabled = false
	# Click to select; the pad and the keyboard move between the buttons only.
	edit.focus_mode = Control.FOCUS_CLICK
	if _tabletop != null:
		edit.focus_mode = Control.FOCUS_ALL
	edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return edit


## One width, so a state's fields line up; its first line is level with the field's first line.
func _caption(text: String) -> Control:
	var margin := MarginContainer.new()
	margin.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	margin.custom_minimum_size.x = UiScale.space(CAPTION_BASE)
	margin.add_theme_constant_override("margin_top", int(UiScale.space(7.0)) + 1)
	var label := Label.new()
	label.text = text
	MenuLook.set_tone(label, MenuLook.MUTED_LABEL)
	margin.add_child(label)
	return margin


func _build_rail() -> Control:
	var rail := PanelContainer.new()
	rail.name = "Rail"
	rail.custom_minimum_size.x = UiScale.space(RAIL_WIDTH_BASE)
	var strip := MenuLook.flat(MenuLook.rail(), 0)
	strip.corner_radius_top_left = MenuLook.CORNER
	strip.corner_radius_bottom_left = MenuLook.CORNER
	strip.content_margin_left = UiScale.space(PAD_BASE * 0.8)
	strip.content_margin_right = UiScale.space(PAD_BASE * 0.5)
	strip.content_margin_top = UiScale.space(PAD_BASE * 1.1)
	strip.content_margin_bottom = UiScale.space(PAD_BASE)
	rail.add_theme_stylebox_override("panel", strip)
	var list := VBoxContainer.new()
	list.name = "Steps"
	list.add_theme_constant_override("separation", int(UiScale.space(22.0)))
	rail.add_child(list)
	var disc_size := UiScale.space(34.0)
	for index: int in ContentSetupText.STEPS.size():
		var word := ContentSetupText.STEPS[index]
		var row := HBoxContainer.new()
		row.name = "Step_" + word.to_lower()
		row.add_theme_constant_override("separation", int(UiScale.space(16.0)))
		list.add_child(row)
		var disc := PanelContainer.new()
		disc.name = "Disc"
		disc.custom_minimum_size = Vector2(disc_size, disc_size)
		disc.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(disc)
		var number := Label.new()
		number.name = "Number"
		number.text = str(index + 1)
		number.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		number.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		number.add_theme_font_size_override("font_size", _skin.help_font_size())
		disc.add_child(number)
		var label := Label.new()
		label.name = "Label"
		label.text = word
		label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		row.add_child(label)
		_steps.append({"disc": disc, "number": number, "label": label})
	return rail


func _show_steps(state: String) -> void:
	var command := String(_flow.failure_info().get("command", ""))
	if state == ContentSetupFlow.CANCELLING:
		command = _flow.current_command()
	var current := ContentSetupText.step_index(state, command)
	var round_disc := int(UiScale.space(17.0))
	for index: int in _steps.size():
		var step: Dictionary = _steps[index]
		var fill := MenuLook.PANEL.lightened(0.04)
		var number_color := MenuLook.muted()
		var word_color := MenuLook.muted()
		if index == current:
			fill = MenuLook.ACCENT
			number_color = MenuLook.on_accent()
			word_color = MenuLook.TEXT
		elif index < current:
			fill = MenuLook.RAISED
			number_color = MenuLook.ACCENT
			word_color = MenuLook.TEXT.lerp(MenuLook.muted(), 0.4)

		(step["disc"] as PanelContainer).add_theme_stylebox_override("panel", MenuLook.flat(fill, round_disc))
		(step["number"] as Label).add_theme_color_override("font_color", number_color)
		(step["label"] as Label).add_theme_color_override("font_color", word_color)
		(step["disc"] as Control).set_meta("current", index == current)


## Made once and hidden; `_show_groups` shows and places those the importer planned.
func _build_group_bars(parent: Control) -> void:
	_group_bars = HBoxContainer.new()
	_group_bars.name = "GroupBars"
	_group_bars.add_theme_constant_override("separation", _skin.column_gap())
	parent.add_child(_group_bars)
	for index: int in 2:
		var column := VBoxContainer.new()
		column.name = "Column%d" % index
		column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		column.add_theme_constant_override("separation", int(UiScale.space(10.0)))
		_group_bars.add_child(column)
		_group_columns.append(column)
	for group: String in ContentSetupFlow.GROUP_ORDER:
		var row := _bar_row("Group_" + group, ContentSetupText.group_label(group), GROUP_COUNT_BASE)
		_group_columns[1].add_child(row)
		_group_rows[group] = row
	_download_bars = VBoxContainer.new()
	_download_bars.name = "DownloadBars"
	_download_bars.add_theme_constant_override("separation", int(UiScale.space(10.0)))
	_download_bars.visible = false
	parent.add_child(_download_bars)
	for step: String in ContentSetupText.DOWNLOAD_STEPS:
		var row := _bar_row("Download_" + step, String(ContentSetupText.DOWNLOAD_STEP_LABELS[step]),
			DOWNLOAD_COUNT_BASE)
		row.visible = true
		_download_bars.add_child(row)
		_download_rows[step] = row


func _bar_row(row_name: String, text: String, count_width: float) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.name = row_name
	row.add_theme_constant_override("separation", int(UiScale.space(14.0)))
	row.visible = false
	var label := Label.new()
	label.name = "Label"
	label.text = text
	label.custom_minimum_size.x = UiScale.space(GROUP_LABEL_BASE)
	label.clip_text = true
	label.add_theme_font_size_override("font_size", _skin.help_font_size() + 1)
	row.add_child(label)
	var bar := ProgressBar.new()
	bar.name = "Bar"
	bar.show_percentage = false
	bar.max_value = 1.0
	bar.custom_minimum_size.y = UiScale.space(GROUP_BAR_HEIGHT_BASE)
	bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(bar)
	var count := Label.new()
	count.name = "Count"
	count.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	count.custom_minimum_size.x = UiScale.space(count_width)
	count.add_theme_font_size_override("font_size", _skin.help_font_size() + 1)
	row.add_child(count)
	return row


func _captioned_text(caption: String, edit_name: String, grid: GridContainer) -> TextEdit:
	grid.add_child(_caption(caption))
	var edit := _selectable_text(edit_name)
	grid.add_child(edit)
	return edit


## Only on a change, so the player's selection survives progress events; then scrolls to the start.
func _put(edit: TextEdit, text: String) -> void:
	if edit.text != text:
		edit.text = text
		edit.set_caret_line(0)
		edit.set_caret_column(0)
		edit.scroll_vertical = 0.0
		edit.scroll_horizontal = 0


func _on_technical_toggled(_pressed: bool) -> void:
	_refresh()


func _find_folders() -> void:
	if _tabletop != null and _searched:
		_show_offers(true)
		return
	_searched = true
	if _has_given:
		_found = _given.duplicate()
		_located = _found.size()
	elif locate_on_open:
		var extra := locate_extra()
		if _tabletop != null and not extra.has(download_target()):
			extra.insert(0, download_target())
		if _tabletop != null and not previous_source.is_empty():
			extra.insert(0, previous_source)
		_found = GameFolderLocator.locate(extra)
		_located = _found.size()
	else:
		_found = PackedStringArray()
		_located = -1
	if _tabletop != null and not _found.is_empty() and SetupCapacity.fits_path(_store):
		_check_sources(_found, false)
		return
	_show_offers(true)


func _clear_offers() -> void:
	_found = PackedStringArray()
	_located = -1
	_show_offers(false)


func _show_offers(with_download: bool) -> void:
	for child: Node in _source_options.get_children():
		# Out of the tree at once but freed later: a pressed offer leaves `need_source` from
		# inside its own signal.
		_source_options.remove_child(child)
		child.queue_free()
	_offer_buttons.clear()
	_download_button = null
	if _tabletop != null:
		if with_download and _flow.download_offered():
			_download_button = _portable_download
		return
	for index: int in mini(_found.size(), MAX_OFFERS):
		var folder := _found[index]
		var row := _option_row("Found_%d" % index, folder, ContentSetupText.button_label("use_found"))
		var button := row.get_node("UseButton") as Button
		button.pressed.connect(choose_directory.bind(folder))
		_offer_buttons.append(button)
	if with_download and _flow != null and _flow.download_offered():
		var offer := ContentSetupText.download_offer(String(download_source.get("title", OriginalGameSource.TITLE)),
			String(download_source.get("host", "")), int(download_source.get("size", -1)))
		var row := _option_row("Download", offer, ContentSetupText.button_label("download"), "DownloadButton", false)
		_download_button = row.get_node("DownloadButton") as Button
		_download_button.pressed.connect(_on_download_pressed)
	_link_focus()


## A folder is a selectable field (`Path`); an offer that is not a folder is wrapped words (`Text`).
func _option_row(row_name: String, value: String, label: String, button_name: String = "UseButton",
		as_field: bool = true) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.name = row_name
	row.add_theme_constant_override("separation", _skin.control_separation())
	_source_options.add_child(row)
	if as_field:
		var field := _selectable_text("Path")
		row.add_child(field)
		_put(field, value)
	else:
		var words := _wrapped_label("Text", row)
		words.text = value
		words.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		MenuLook.set_tone(words, MenuLook.MUTED_LABEL)
	var button := Button.new()
	button.name = button_name
	button.text = label
	button.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	row.add_child(button)
	return row


func _option_buttons() -> Array[Button]:
	var buttons: Array[Button] = _offer_buttons.duplicate()
	if _download_button != null:
		buttons.append(_download_button)
	return buttons


## Down the offers, then to the footer; up from the footer to the last offer, or to nothing.
func _link_focus() -> void:
	var offers := _option_buttons()
	var last: Button = offers.back() if not offers.is_empty() else null
	for action: String in ACTIONS:
		var footer: Button = _buttons[action]
		footer.focus_neighbor_top = footer.get_path_to(last) if last != null else NodePath()
	for index: int in offers.size():
		var button := offers[index]
		if index > 0:
			button.focus_neighbor_top = button.get_path_to(offers[index - 1])
		var below: Button = offers[index + 1] if index + 1 < offers.size() else _buttons["choose"]
		button.focus_neighbor_bottom = button.get_path_to(below)


func _on_download_pressed() -> void:
	if _flow == null:
		return
	if _tabletop == null or _check_capacity(true):
		_import_requested = true
		_apply(_flow.download())
	_refresh()


func _refresh() -> void:
	if _flow == null:
		return
	if _flow.state() == ContentSetupFlow.NEED_SOURCE and _last_state != ContentSetupFlow.NEED_SOURCE:
		_find_folders()
	var state := _flow.state()
	var running := state == ContentSetupFlow.INSPECTING or state == ContentSetupFlow.PLANNING \
		or state == ContentSetupFlow.IMPORTING or state == ContentSetupFlow.CANCELLING \
		or state == ContentSetupFlow.DOWNLOADING
	if state != _last_state:
		_tech_toggle.set_pressed_no_signal(false)
		if _tabletop != null:
			_log_toggle.set_pressed_no_signal(false)
			_log_toggle.text = "Show details"
			_copy_error.text = "Copy error details"
			_tabletop_body.set_deferred("scroll_vertical", 0)
		if state != ContentSetupFlow.NEED_SOURCE and (not _option_buttons().is_empty() or _located >= 0):
			_clear_offers()
	_title.text = ContentSetupText.title(state)
	var facts := _flow.facts()
	facts[ContentSetupText.FACT_LOCATED] = _located
	facts[ContentSetupText.FACT_DOWNLOAD] = _download_button != null
	_message.text = ContentSetupText.state_message(state, facts)
	if not _start_reason.is_empty() and _is_first_state(state):
		_message.text = "%s %s" % [ContentSetupText.start_reason_sentence(_start_reason), _message.text]
	_show_steps(state)
	var source := _flow.source_folder()
	_source_row.visible = not source.is_empty()
	_put(_source_edit, source)
	_source_options.visible = state == ContentSetupFlow.NEED_SOURCE and _source_options.get_child_count() > 0

	_plan_label.visible = state == ContentSetupFlow.PLANNED
	_plan_card.visible = _plan_label.visible
	if _plan_label.visible:
		var plan := _flow.plan_summary()
		var lines := PackedStringArray(["To build: %d" % int(plan.get("build", 0)),
			"To reuse: %d" % int(plan.get("reuse", 0))])
		if int(plan.get("other", 0)) > 0:
			lines.append("Handled another way: %d" % int(plan.get("other", 0)))
		lines.append("Content store: %s" % _flow.store_path())
		_plan_label.text = "\n".join(lines)

	_progress_box.visible = running
	if running:
		_show_progress(state)
	_show_failure(state)
	_done_box.visible = state == ContentSetupFlow.DONE
	if _done_box.visible:
		var generation := String(_flow.result_info().get("generation_id", ""))
		_done_box.visible = not generation.is_empty()
		_put(_generation_edit, generation.left(16))

	_log_frame.visible = not _diagnostics.is_empty() and (running or state == ContentSetupFlow.FAILED
		or state == ContentSetupFlow.CANCELLED)
	if _log_dirty:
		_log_dirty = false
		_log_shown = "\n".join(_diagnostics)
		_log.text = _log_shown
	if _log_frame.visible:
		_fit_log()

	_order_row(state)
	_set_button("choose", _flow.can_choose_source(), true)
	_set_button("start", _flow.can_start(), true)
	_set_button("cancel", running, state != ContentSetupFlow.CANCELLING)
	_set_button("retry", _flow.can_retry(), true)
	_set_button("another", _flow.can_choose_another(), true)
	_set_button("leave", _flow.can_leave(), true)
	_set_button("restart", _flow.can_restart(), true)
	if _tabletop != null:
		_refresh_tabletop(state, running, facts)
	else:
		_style_buttons()
	if state != _last_state:
		_last_state = state
		_focus_first()
		if wants_shortcut() and not _shortcut_sent:
			_shortcut_sent = true
			shortcut_requested.emit()


## Choosing a folder, or the failure a start with no usable installer begins in: no run has
## happened, so the reason the game opened the screen is still the news.
func _is_first_state(state: String) -> bool:
	if state == ContentSetupFlow.NEED_SOURCE:
		return true
	var reason := String(_flow.failure_info().get("reason", ""))
	return state == ContentSetupFlow.FAILED and (reason == ContentSetupFlow.IMPORTER_MISSING
		or reason == ContentSetupFlow.INVALID_REQUEST)


## Whole lines only, so a line is never cut in half at the top when it follows the end.
func _fit_log() -> void:
	var font := _log.get_theme_font("normal_font")
	var line := float(font.get_height(_log.get_theme_font_size("normal_font_size")) \
		+ _log.get_theme_constant("line_separation"))
	var lines := clampi(int(ceil(float(_log.get_content_height()) / line)), 1, LOG_MAX_LINES)
	_log.custom_minimum_size.y = line * float(lines) + _log.get_theme_stylebox("normal").get_minimum_size().y


func _show_progress(state: String) -> void:
	var downloading := state == ContentSetupFlow.DOWNLOADING or (state == ContentSetupFlow.CANCELLING
		and _flow.current_command() == ContentSetupFlow.COMMAND_DOWNLOAD)
	_download_bars.visible = downloading
	if downloading:
		_show_download(state)
		return
	var seen := _flow.last_progress()
	var phase := String(seen.get("phase", ""))
	if state == ContentSetupFlow.CANCELLING:
		_phase_label.text = "Cancelling"
	elif phase.is_empty():
		_phase_label.text = "Working"
	else:
		_phase_label.text = ContentSetupText.progress_label(seen)
	var parts := PackedStringArray()
	for key: String in ["module_id", "asset_id"]:
		if seen.has(key):
			parts.append(String(seen[key]))
	_item_label.visible = not parts.is_empty()
	_item_label.text = " / ".join(parts)
	var units := _flow.unit_progress()
	_show_units(units)
	if not units.is_empty():
		# The last step's own count would name one of several units running side by side.
		_item_label.visible = false
		_count_label.visible = false
		var ready_to_verify := _tabletop != null and int(units["percent"]) >= 100
		if ready_to_verify:
			# Unit completion is separate from final verification and activation.
			_percent_label.text = "Final checks"
		_set_indeterminate(ready_to_verify)
		_bar.max_value = 100.0
		_bar.value = float(units["fraction"]) * 100.0
		return
	var fraction := _flow.fraction()
	# "1 / 1" beside a full, still bar reads as stuck: a one-step count is not shown.
	var has_counts := seen.has("completed") and seen.has("total") and int(seen["total"]) > 1
	_count_label.visible = has_counts
	if has_counts:
		_count_label.text = "%d / %d" % [int(seen["completed"]), int(seen["total"])]
	if fraction >= 0.0 and has_counts:
		_set_indeterminate(false)
		_bar.max_value = float(seen["total"])
		_bar.value = float(seen["completed"])
	else:
		_set_indeterminate(true)


func _show_download(state: String) -> void:
	var summary := ContentSetupProgress.download_summary(_download_steps)
	var current := String(summary["current"])
	var whole := float(summary["whole"])
	var known := bool(summary["known"])
	for step: String in ContentSetupText.DOWNLOAD_STEPS:
		var seen: Dictionary = summary["rows"][step]
		var row: HBoxContainer = _download_rows[step]
		var tone := String(seen["tone"])
		row.set_meta("tone", tone)
		var bar := row.get_node("Bar") as ProgressBar
		var indeterminate := bool(seen["indeterminate"])
		if "indeterminate" in bar:
			bar.set("indeterminate", indeterminate)
		bar.max_value = 1.0
		bar.value = 0.0 if indeterminate else float(seen["fraction"])
		bar.add_theme_stylebox_override("fill", _group_fills[tone])
		var count := row.get_node("Count") as Label
		count.text = ContentSetupText.download_count(String(seen["state"]), int(seen["done"]), int(seen["total"]))
		_tone_step_row(row.get_node("Label") as Label, count, tone)
	if state == ContentSetupFlow.CANCELLING:
		_phase_label.text = "Cancelling"
	else:
		_phase_label.text = ContentSetupText.download_phase_label(current if not current.is_empty()
			else ContentSetupText.DOWNLOAD_STEPS[0])
	_item_label.visible = false
	_count_label.visible = false
	_show_units({})
	_status_row.visible = known
	_percent_label.text = ContentSetupText.percent_line(int(floor(whole * 100.0)))
	if known:
		_set_indeterminate(false)
		_bar.max_value = 100.0
		_bar.value = whole * 100.0
	else:
		_set_indeterminate(true)


## `units` is `ContentSetupFlow.unit_progress()`; {} hides it all.
func _show_units(units: Dictionary) -> void:
	var has_units := not units.is_empty()
	_status_row.visible = has_units
	_show_groups(units.get("groups", []) if has_units else [], units.get("running", []) if has_units else [])
	var lines := {_running_label: "", _resume_label: "", _failed_label: ""}
	var eta := ""
	if has_units:
		_percent_label.text = ContentSetupText.percent_line(int(units["percent"]))
		eta = ContentSetupText.eta_line(float(units["eta_seconds"]))
		if _tabletop != null and eta.is_empty() and int(units["percent"]) < 100:
			eta = "Estimating time remaining"
		lines[_running_label] = ContentSetupText.running_line(units["running"])
		lines[_failed_label] = ContentSetupText.failed_line(units["failed"])
		if bool(units["resuming"]):
			lines[_resume_label] = ContentSetupText.resume_line(int(units["reused"]))
	_eta_label.visible = not eta.is_empty()
	_eta_label.text = eta
	for label: Label in lines:
		label.text = String(lines[label])
		label.visible = not label.text.is_empty()


## The planned groups in `GROUP_ORDER`, the first half down the left column; every other row,
## and `GroupBars` when there are none, is hidden.
func _show_groups(groups: Array, running: Array) -> void:
	var busy := {}
	for item: Variant in running:
		busy[ContentSetupFlow.group_of(String((item as Dictionary).get("kind", "")))] = true
	var shown: Array[String] = []
	var rows_of := {}
	for item: Variant in groups:
		var row: Dictionary = item
		var group := String(row["group"])
		if _group_rows.has(group):
			shown.append(group)
			rows_of[group] = row
	_group_bars.visible = not shown.is_empty()
	var split := ceili(float(shown.size()) / 2.0)
	for group: String in _group_rows:
		var node: HBoxContainer = _group_rows[group]
		var index := shown.find(group)
		node.visible = index >= 0
		var column: VBoxContainer = _group_columns[0] if index >= 0 and index < split else _group_columns[1]
		if node.get_parent() != column:
			node.reparent(column, false)
		if index < 0:
			continue
		column.move_child(node, index if index < split else index - split)
		var row: Dictionary = rows_of[group]
		var done := int(row["done"])
		var total := int(row["total"])
		var tone := ContentSetupProgress.group_tone(busy.has(group), done, total)
		node.set_meta("tone", tone)
		var bar := node.get_node("Bar") as ProgressBar
		bar.max_value = maxf(1.0, float(total))
		bar.value = float(done)
		bar.add_theme_stylebox_override("fill", _group_fills[tone])
		var count := node.get_node("Count") as Label
		count.text = ContentSetupText.group_count(row)
		_tone_step_row(node.get_node("Label") as Label, count, tone)


func _tone_step_row(label: Label, count: Label, tone: String) -> void:
	var words := MenuLook.PLAIN_LABEL
	if tone == ContentSetupProgress.TONE_RUNNING:
		words = MenuLook.ACCENT_LABEL
	elif tone == ContentSetupProgress.TONE_FINISHED:
		words = MenuLook.MUTED_LABEL
	MenuLook.set_tone(label, words)
	MenuLook.set_tone(count, MenuLook.ACCENT_LABEL if tone == ContentSetupProgress.TONE_RUNNING else MenuLook.MUTED_LABEL)


func _set_indeterminate(value: bool) -> void:
	if "indeterminate" in _bar:
		_bar.set("indeterminate", value)
	if value:
		_bar.value = 0.0


func _show_failure(state: String) -> void:
	_failure_box.visible = state == ContentSetupFlow.FAILED
	if not _failure_box.visible:
		return
	var failure := _flow.failure_info()
	var detail := String(failure.get("detail", ""))
	var detail_visible := not detail.is_empty() and (_tabletop == null or _tech_toggle.button_pressed)
	_detail_caption.visible = detail_visible
	_detail_edit.visible = detail_visible
	_put(_detail_edit, detail)
	_fit_detail()
	_tech_box.visible = _tech_toggle.button_pressed
	_put(_reason_edit, String(failure.get("reason", "")))
	var code := int(failure.get("exit_code", -1))
	_put(_exit_edit, str(code) if code >= 0 else "none")
	var report := String(failure.get("report_path", ""))
	_put(_report_edit, report if not report.is_empty() else "none was written")


## A folder the installer refused offers choosing another before trying the same one again.
func _order_row(state: String) -> void:
	if _tabletop != null:
		return
	var order: Array[String] = ACTIONS.duplicate()
	if state == ContentSetupFlow.FAILED \
			and String(_flow.failure_info().get("command", "")) == ContentSetupFlow.COMMAND_INSPECT:
		order.erase("another")
		order.insert(order.find("retry"), "another")
	for index: int in order.size():
		_row.move_child(_buttons[order[index]] as Button, index)


func _set_button(action: String, shown: bool, enabled: bool) -> void:
	var button: Button = _buttons[action]
	button.visible = shown
	button.disabled = not enabled
	# A disabled button holds no focus.
	if not enabled and button.has_focus():
		button.release_focus()


## The first shown button of the row, except a way out (cancel, leave), and never while the
## first state shows an offer: then the first offer is primary.
func _is_primary(action: String) -> bool:
	if action == "cancel" or action == "leave" or not _option_buttons().is_empty():
		return false
	for child: Node in _row.get_children():
		var button := child as Button
		if button != null and button.visible:
			return button == _buttons.get(action)
	return false


func _style_buttons() -> void:
	for action: String in ACTIONS:
		MenuLook.set_primary(_buttons[action] as Button, _is_primary(action))
	var offers := _option_buttons()
	for index: int in offers.size():
		MenuLook.set_primary(offers[index], index == 0)


## The first offer (a found folder, else the download) takes focus; else the first pressable button.
func _focus_first() -> void:
	for offer: Button in _option_buttons():
		if offer.is_visible_in_tree() and not offer.disabled:
			offer.grab_focus()
			return
	if _tabletop != null:
		var primary := action_button(_tabletop_primary(_flow.state()))
		if primary != null and primary.visible and not primary.disabled:
			primary.grab_focus()
			return
	for child: Node in _row.get_children():
		var button := child as Button
		if button != null and button.visible and not button.disabled and button.is_inside_tree():
			button.grab_focus()
			return


func _build_tabletop_header(column: VBoxContainer) -> void:
	var header := HBoxContainer.new()
	header.name = "SetupHeader"
	column.add_child(header)
	var brand := Label.new()
	brand.text = "Smokin' Guns Setup"
	brand.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tabletop.kicker(brand)
	header.add_child(brand)


func _build_tabletop_content(content: VBoxContainer) -> void:
	_log_toggle = Button.new()
	_log_toggle.name = "LogToggle"
	_log_toggle.text = "Show details"
	_log_toggle.toggle_mode = true
	_log_toggle.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_log_toggle.theme_type_variation = SetupTabletop.QUIET
	_log_toggle.toggled.connect(func(on: bool) -> void:
		_log_toggle.text = "Hide details" if on else "Show details"
		_refresh())
	content.move_child(_failure_box, _log_frame.get_index())
	_copy_error = Button.new()
	_copy_error.name = "CopyErrorButton"
	_copy_error.text = "Copy error details"
	_copy_error.tooltip_text = "Copies the setup stage, reason code and exit code without paths or logs."
	_copy_error.theme_type_variation = SetupTabletop.QUIET
	_copy_error.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_copy_error.pressed.connect(_copy_tabletop_error)
	var shortcut_available := not _windows_install and OS.get_environment("SG_SETUP_APP_ROOT").is_absolute_path()
	if shortcut_available:
		_shortcut_note = _wrapped_label("ShortcutResult", content)
		_shortcut_note.hide()
	_install_options = SetupInstallOptions.new()
	var existing_shortcut := OS.get_environment("SG_SETUP_SHORTCUT_PATH").is_absolute_path()
	_install_options.build(shortcut_available, existing_shortcut, _windows_install)
	_install_options.capacity_recheck_requested.connect(_tabletop_capacity_recheck)
	_install_options.expanded_changed.connect(_refresh)
	_install_options.destination_requested.connect(_choose_destination)
	content.add_child(_install_options)


func _choose_destination() -> void:
	if not allow_destination or not _can_change_destination():
		return
	if _destination == null:
		_destination = FileDialog.new()
		_destination.name = "DestinationDialog"
		_destination.file_mode = FileDialog.FILE_MODE_OPEN_DIR
		_destination.access = FileDialog.ACCESS_FILESYSTEM
		_destination.display_mode = FileDialog.DISPLAY_LIST
		_destination.title = "Choose where to save imported assets"
		_destination.ok_button_text = "Use this location"
		_destination.dir_selected.connect(_select_destination)
		add_child(_destination)
	_destination.popup_centered_ratio(0.84)


func _can_change_destination() -> bool:
	return not _windows_install and (_flow.can_choose_source() or _flow.can_start() or _flow.can_choose_another())


func _select_destination(folder: String) -> void:
	if not allow_destination or not _can_change_destination():
		return
	var base := folder.replace("\\", "/")
	if not base.is_absolute_path() or base.begins_with("//") or not DirAccess.dir_exists_absolute(base):
		return
	var proposed := base.path_join("SmokinGunsGodot/compact47")
	if not SetupCapacity.fits_path(proposed):
		_install_options.location_warning("Choose a shorter folder. Your current location hasn’t changed.")
		return
	_install_options.location_warning("")
	var source := _flow.source_folder()
	_store = proposed
	_flow = ContentSetupFlow.new(_store, _fresh_run_id, _report_path_for)
	_flow.set_download_offered(not _download_url().is_empty())
	_capacity_key = ""
	if not source.is_empty():
		# A plan belongs to one destination. Never reuse consent after a location change.
		_import_requested = false
		_apply(_flow.choose_source(source))
	elif not _found.is_empty():
		_searched = false
		_find_folders()
	_refresh()


func _build_tabletop_footer() -> void:
	var help_button := Button.new()
	help_button.name = "HelpButton"
	help_button.text = "Help"
	help_button.theme_type_variation = SetupTabletop.QUIET
	help_button.pressed.connect(_open_tabletop_help)
	_row.add_child(help_button)
	_row.add_child(_log_toggle)
	_row.add_child(_copy_error)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_row.add_child(spacer)
	_portable_download = Button.new()
	_portable_download.name = "DownloadButton"
	_portable_download.text = "Download & Import"
	_portable_download.pressed.connect(_on_download_pressed)
	_row.add_child(_portable_download)
	_download_instead = Button.new()
	_download_instead.name = "DownloadInsteadButton"
	_download_instead.text = "Download instead…"
	_download_instead.theme_type_variation = SetupTabletop.QUIET
	_download_instead.pressed.connect(_confirm_download)
	_row.add_child(_download_instead)


func _confirm_download() -> void:
	if not _flow.can_choose_another():
		return
	if _download_confirm == null:
		_download_confirm = ConfirmationDialog.new()
		_download_confirm.name = "DownloadConfirmation"
		_download_confirm.title = "Download Smokin’ Guns 1.1?"
		_download_confirm.ok_button_text = "Download & Import"
		_download_confirm.cancel_button_text = "Back"
		_tabletop.dress_dialog(_download_confirm, theme, true)
		_download_confirm.confirmed.connect(func() -> void:
			if _flow.can_choose_another():
				_apply(_flow.choose_another())
				_searched = true
				_rejected_candidates = false
				_on_download_pressed())
		add_child(_download_confirm)
	var capacity: Dictionary = capacity_probe.call(_store, true) if capacity_probe.is_valid() else {}
	var blocked := not bool(capacity.get("ok", true))
	_download_confirm.dialog_text = _tabletop_download_offer()
	if blocked:
		_download_confirm.dialog_text += "\n" + String(capacity.get("message", "Check the available disk space."))
	_download_confirm.get_ok_button().disabled = blocked
	_download_confirm.popup_centered()


func _tabletop_download_offer() -> String:
	return SetupTabletopCopy.download_offer(String(download_source.get("host", "")), int(download_source.get("size", -1)))


func _refresh_tabletop(state: String, running: bool, facts: Dictionary) -> void:
	var welcome := state == ContentSetupFlow.NEED_SOURCE
	var planned := state == ContentSetupFlow.PLANNED
	var failed := state == ContentSetupFlow.FAILED
	var downloadable := _flow.download_offered()
	var key := "%s:%s" % [state, str(downloadable)]
	if (welcome or planned) and _capacity_key != key:
		_capacity_key = key
		_check_capacity(welcome and downloadable)
	var no_space := not bool(_capacity.get("ok", true))
	var location_fault := failed and _retry_command() in [ContentSetupFlow.COMMAND_PLAN, ContentSetupFlow.COMMAND_IMPORT]
	var show_options := welcome or planned or ((no_space or location_fault) and _flow.can_choose_another())
	_install_options.visible = show_options
	_install_options.allow_change(allow_destination and _can_change_destination())
	if show_options:
		_install_options.present(_flow.store_path(), download_target() if welcome and downloadable else "",
			_flow.source_folder() if planned else "", _capacity)
	_portable_download.visible = welcome and downloadable
	_portable_download.disabled = no_space
	var alternatives := planned and _install_options.expanded
	_download_instead.visible = (failed or alternatives or state == ContentSetupFlow.CANCELLED) \
		and downloadable and _flow.can_choose_another() and _retry_command() != ContentSetupFlow.COMMAND_DOWNLOAD
	_set_button("choose", welcome or alternatives, SetupCapacity.fits_path(_store))
	_set_button("another", not planned and _flow.can_choose_another(), true)
	_set_button("start", planned, not no_space)
	_plan_card.hide()
	_done_box.hide()
	_source_row.visible = not _flow.source_folder().is_empty() and ((running and _log_toggle.button_pressed) \
		or (failed and _tech_toggle.button_pressed))
	_copy_error.visible = failed and _tech_toggle.button_pressed
	_log_toggle.visible = running and state != ContentSetupFlow.CANCELLING and \
		(state in [ContentSetupFlow.IMPORTING, ContentSetupFlow.DOWNLOADING] or not _diagnostics.is_empty())
	_log_frame.visible = not _diagnostics.is_empty() and ((_log_toggle.visible and _log_toggle.button_pressed) \
		or (failed and _tech_toggle.button_pressed))
	_tabletop_copy(state, facts)
	if running and not (_log_toggle.visible and _log_toggle.button_pressed):
		for item: Control in [_group_bars, _running_label, _resume_label, _failed_label, _download_bars,
				_item_label, _phase_label, _count_label]:
			item.hide()
	elif running:
		_phase_label.show()
	var labels := SetupTabletopCopy.action_labels(state, _needs_repair(), _retry_command())
	var primary := _tabletop_primary(state)
	for action: String in ACTIONS:
		var button := action_button(action)
		button.text = labels[action]
		_tabletop.style_action(button, action == primary)
	_tabletop.style_action(_portable_download, welcome and primary.is_empty())
	if state != _last_state:
		for action: String in ["leave", "cancel", "choose", "another", "retry", "start", "restart"]:
			_row.move_child(action_button(action), -1)
		if not primary.is_empty():
			_row.move_child(action_button(primary), -1)
		if welcome and downloadable:
			_row.move_child(_portable_download, -1)
	_fit_tabletop_panel()


func _needs_repair() -> bool:
	return not _start_reason.is_empty() and _start_reason != ContentSetupText.START_REASON_ABSENT


func _tabletop_copy(state: String, facts: Dictionary) -> void:
	_title.text = SetupTabletopCopy.title(state, _needs_repair(), _retry_command())
	var message := SetupTabletopCopy.message(state, {"needs_repair": _needs_repair(), "rejected": _rejected_candidates,
		"refused": not (facts.get("refusal", {}) as Dictionary).is_empty(),
		"download_offer": _tabletop_download_offer() if _flow.download_offered() else "",
		"from_download": state == ContentSetupFlow.PLANNED and _flow.source_folder() == download_target(),
		"units": _flow.unit_progress() if state == ContentSetupFlow.IMPORTING else {},
		"retry_command": _retry_command(), "reason": _flow.failure_info().get("reason"),
		"windows_install": _windows_install})
	if not message.is_empty():
		_message.text = message


func _tabletop_primary(state: String) -> String:
	return SetupTabletopCopy.primary(state, _download_button != null and not _download_button.disabled,
		_flow.can_start(), _flow.can_restart(), _flow.can_choose_another(), _flow.can_retry(), _retry_command())


func _fit_tabletop_panel() -> void:
	if _tabletop_panel == null:
		return
	var state := _flow.state() if _flow != null else ""
	var target := Vector2(760, 304)
	if state == ContentSetupFlow.DONE:
		target = Vector2(680, 236)
	elif state == ContentSetupFlow.FAILED:
		target = Vector2(1064, 558) if _tech_toggle.button_pressed else Vector2(840, 342)
	elif _log_toggle != null and _log_toggle.visible and _log_toggle.button_pressed:
		target = Vector2(1018, 642)
	if _install_options != null and _install_options.visible:
		if _install_options.expanded:
			target = Vector2(844, 640)
		elif not bool(_capacity.get("ok", true)):
			target = Vector2(800, 412)
		elif state == ContentSetupFlow.NEED_SOURCE or state == ContentSetupFlow.PLANNED:
			target.y = 320
	SetupTabletop.place_panel(_tabletop_panel, size, target)


func _retry_command() -> String:
	return String(_flow.failure_info().get("command", _flow.current_command()))


func _check_capacity(download: bool) -> bool:
	_capacity_for_download = download
	_capacity = capacity_probe.call(_store, download) if capacity_probe.is_valid() else {}
	return bool(_capacity.get("ok", true))


func _tabletop_capacity_recheck() -> void:
	_check_capacity(_capacity_for_download)
	_refresh()
	_focus_first()


func shareable_error_details() -> String:
	if _flow == null or _flow.state() != ContentSetupFlow.FAILED:
		return ""
	var failure := _flow.failure_info()
	return SetupTabletopCopy.error_details(String(failure.get("reason", "")), _retry_command(),
		int(failure.get("exit_code", -1)))


func _copy_tabletop_error() -> void:
	var details := shareable_error_details()
	if not details.is_empty():
		DisplayServer.clipboard_set(details)
		_copy_error.text = "Error details copied"


func _open_tabletop_help() -> void:
	if _help == null:
		_help = AcceptDialog.new()
		_help.name = "SetupHelp"
		_help.title = "Smokin’ Guns setup help"
		_help.ok_button_text = "Close"
		_tabletop.dress_dialog(_help, theme)
		var scroll := ScrollContainer.new()
		scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		scroll.follow_focus = true
		_help.add_child(scroll)
		var help_body := VBoxContainer.new()
		help_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		help_body.add_theme_constant_override("separation", 10)
		scroll.add_child(help_body)
		_wrapped_label("HowTo", help_body).text = "Choose your Smokin’ Guns 1.1 folder or download a copy. Setup imports maps, models, textures and sounds. It skips saves, settings and mods."
		var play_later := _wrapped_label("PlayLater", help_body)
		if _windows_install:
			play_later.text = "Open Manage Smokin’ Guns from the Start menu to repair assets, create a desktop shortcut or uninstall. You can also hold Shift when opening Smokin’ Guns."
		else:
			play_later.text = "Keep Smokin’ Guns.exe beside GameData. Hold Shift when opening it to manage the game."
		var application_folder := OS.get_environment("SG_SETUP_APP_ROOT")
		if application_folder.is_absolute_path():
			var open_folder := Button.new()
			open_folder.text = "Open application folder"
			open_folder.pressed.connect(func() -> void: OS.shell_open(application_folder))
			help_body.add_child(open_folder)
			var notices := application_folder.path_join("GameData").path_join("Licenses")
			if DirAccess.dir_exists_absolute(notices):
				var open_notices := Button.new()
				open_notices.text = "Licenses and notices"
				open_notices.pressed.connect(func() -> void: OS.shell_open(notices))
				help_body.add_child(open_notices)
			if not _windows_install:
				var manage := Button.new()
				manage.name = "ManageGame"
				manage.text = "Manage game"
				manage.pressed.connect(func() -> void:
					if _flow.can_leave():
						manage_requested.emit())
				help_body.add_child(manage)
		add_child(_help)
	var manage := _help.find_child("ManageGame", true, false) as Button
	if manage != null:
		manage.disabled = not _flow.can_leave()
	_help.popup_centered_clamped(Vector2i(580, 414), 0.88)
