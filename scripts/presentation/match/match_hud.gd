class_name MatchHud
extends Control
## The match's 2D HUD for whoever's eyes a match source looks through. It reads only a match source
## (`match_source.gd`) and its own configuration, so the local host and the network client share it.

const KillFeed = preload("res://scripts/presentation/match/kill_feed.gd")
const AimModeCycle = preload("res://scripts/domain/aim/aim_mode_cycle.gd")
const ContentImage = preload("res://scripts/adapters/content/content_image.gd")
const MatchSource = preload("res://scripts/gameplay/contracts/match_source.gd")
const ParticipantReplica = preload("res://scripts/domain/participants/participant_replica.gd")
const MatchReplica = preload("res://scripts/domain/participants/match_replica.gd")
const Gametype = preload("res://scripts/domain/modes/gametype.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")
const HudModePolicy = preload("res://scripts/presentation/match/hud_mode_policy.gd")
const HudModePolicies = preload("res://scripts/presentation/match/hud_mode_policies.gd")
const HudReadModel = preload("res://scripts/presentation/match/hud_read_model.gd")
const HudMatchValues = preload("res://scripts/presentation/match/hud_match_values.gd")
const HudResultsValues = preload("res://scripts/presentation/match/hud_results_values.gd")
const SpectatorState = preload("res://scripts/domain/spectating/spectator_state.gd")
const MatchHudText = preload("res://scripts/presentation/match/match_hud_text.gd")
const TeamTableView = preload("res://scripts/presentation/match/team_table_view.gd")
const ResultsPanel = preload("res://scripts/presentation/match/results_panel.gd")
const OriginalHUD = preload("res://scripts/presentation/hud/original_hud.gd")
const RoundAnnouncements = preload("res://scripts/presentation/hud/round_announcements.gd")
const CenterPrintAudio = preload("res://scripts/presentation/hud/center_print_audio.gd")
const InventoryHUD = preload("res://scripts/presentation/loadouts/weapon_inventory_hud.gd")
const PickupNotice = preload("res://scripts/presentation/items/pickup_notice.gd")
const BuyMenu = preload("res://scripts/presentation/economy/buy_menu.gd")
const HitReport = preload("res://scripts/presentation/match/hit_report.gd")
const UiScale = preload("res://scripts/presentation/ui/ui_scale.gd")
## Applied to each panel root only. The original HUD, inventory and buy menu draw with the HUD's own theme.
const MatchPanelLook = preload("res://scripts/presentation/ui/match_panel_look.gd")
const MenuLook = preload("res://scripts/presentation/ui/menu_look.gd")
const MenuTable = preload("res://scripts/presentation/ui/menu_table.gd")
const SCORE_TABLE_FONT: int = 17
const EscapeIndicator = preload("res://scripts/presentation/hud/escape_indicator.gd")
const CrosshairScan = preload("res://scripts/presentation/hud/crosshair_scan.gd")
const MapEntityBody = preload("res://scripts/adapters/maps/map_entity_body.gd")
const AdminPanel = preload("res://scripts/presentation/admin/admin_panel.gd")
const AdminCommand = preload("res://scripts/domain/admin/admin_command.gd")
const ControlBindings = preload("res://scripts/adapters/input/control_bindings.gd")
const WEAPON_CATEGORY_ACTIONS: Array[StringName] = [&"weapon_1", &"weapon_2", &"weapon_3", &"weapon_4"]

const MODE_LOCAL: String = "local"
const MODE_NETWORK: String = "network"
const MODES: Array[String] = [MODE_LOCAL, MODE_NETWORK]

const STATE_IDLE: String = "idle"
const STATE_PLAYING: String = "playing"
const STATE_RESULTS: String = "results"

## The item's own icon (`cg_newdraw.c:697-706`, `bg_misc.c:1647`), drawn 32 square.
const MONEYBAG_ICON_PATH: String = "res://assets/_restricted_upstream/sg_pak0/hud/weapons/moneybag.tga"
const ROLE_ICON_SIZE: float = 32.0
const ASSET_WARNING_Y: float = 64.0
## SG viewBloodBlend: the blood screen fades over 500 ms from 200/255 alpha.
const DAMAGE_FLASH_SECONDS: float = 0.5
const DAMAGE_FLASH_ALPHA: float = 200.0 / 255.0
const BLOOD_SCREEN_PATH: String = "res://assets/_restricted_upstream/sg_pak0/gfx/damage/blood_screen.tga"
## cg_local.h FADE_TIME, from the moment the table stops being held up (cg.scoreFadeTime).
const SCOREBOARD_FADE_MS: float = 200.0

signal rematch_requested()
signal main_menu_requested()
signal results_shown()
## `release` closes the panel silently, because the host is disposing of the match.
signal admin_panel_toggled(open: bool)

var mode: String = MODE_LOCAL
var manage_mouse: bool = true

var _source: Object = null
var _drive: bool = true
var _owner: String = ""
var _roster: Array[String] = []
var _state: String = STATE_IDLE
var _input_blocked: Callable = Callable()
var _aim_mode: String = "vanilla"
## An F1 announcement made before `configure` is not shown.
var _aim_notice_seen: int = 0
var _has_economy: bool = false

var _replica: ParticipantReplica = null
var _owner_alive: bool = false
var _last_inventory: Dictionary = {}
var _inventory_seeded: bool = false
## The replica says *that* the owner follows someone but not whom, so the host supplies the id.
var _followed_id: String = ""
## `_owner` may be a bot the player drives. The team rows, the respawn and the suicide stay the player's.
var _home_owner: String = ""
var _take_over_prompt: Label

var _match: MatchReplica = null
var _match_dirty: bool = true
var _match_age_ms: float = 0.0
var _scoreboard_dirty: bool = true
var _read: HudReadModel = HudReadModel.new()

var _scoreboard_held: bool = false
var _scoreboard_fade_ms: float = 0.0
## cg.killerName (CG_GetKillerText): empty for the world and for a suicide, forgotten once the table is gone.
var _killer_text: String = ""
var _source_selection: bool = false
var _buy_open: bool = false
var _damage_remaining: float = 0.0
var _unrefreshed_s: float = 0.0
var _last_purchase: Dictionary = {}
var _purchase_pending: bool = false
var _sent_selection_mark: String = ""
var _sent_from_picker: bool = true

var _hud: OriginalHud
var _inventory: WeaponInventoryHud
var _buy_menu: DeathmatchBuyMenu
var _match_bar: PanelContainer
var _clock: Label
var _asset_warning: Label
var _death_panel: PanelContainer
var _death_text: Label
var _respawn_button: Button
var _scoreboard: PanelContainer
var _score_table: Control
var _score_rows: MenuTable.ScoreRows = MenuTable.ScoreRows.new()
var _scoreboard_title: Label
var _killed_by: Label
var _results: ResultsPanel
var _damage_flash: TextureRect
var _kill_feed: KillFeed
var _pickup_notice: HBoxContainer
var _hit_report: HitReport
var _net_stats: Label
## The role line and `CG_ROUNDTIME`: the original draws both only on the Tab table (`teamscore.menu`).
var _role_row: HBoxContainer
var _role_icon: TextureRect
var _role_label: Label
## The Bank Robbery wave variant's tickets, a port invention with no row in the original's table.
var _tickets_row: HBoxContainer
var _tickets_label: Label
var _round_clock_label: Label
var _team_table: TeamTableView
var team_table_reuse_enabled: bool:
	get:
		return _team_table.reuse_enabled
	set(value):
		_team_table.reuse_enabled = value
var team_rows_built: int:
	get:
		return _team_table.rows_built
	set(value):
		_team_table.rows_built = value
var _bang: Node
## Empties while no print is up, so the same words a round later are new.
var _last_print_key: String = ""
var _show_escape: bool = true
var _escape_points: Array = []
var _escape_view: Callable = Callable()
var _admin_panel: AdminPanel = null
var _admin_source: Object = null
var _admin_quiet: bool = false


func _init() -> void:
	ControlBindings.ensure_installed()
	name = "MatchHud"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = UiScale.menu_theme()
	_build()
	_read.name_of = _name_of
	_read.actor_name = _actor_name
	_read.bound_name = _bound_name
	_read.crosshair_friend = _crosshair_friend
	_read.escape_angle = _escape_angle


func _ready() -> void:
	# Godot turns both callbacks on at READY; keep what `configure` asked for.
	set_physics_process(_drive)
	set_process(_drive)
	if not get_viewport().size_changed.is_connected(_layout_inventory):
		get_viewport().size_changed.connect(_layout_inventory)
	_layout_inventory()


## Returns what the source lacks of the contract. A non-empty answer leaves the HUD detached.
## With `drive` false, the caller calls refresh/advance.
func configure(source: Object, options: Dictionary = {}) -> Array[String]:
	release()
	_aim_notice_seen = int(AimModeCycle.last_announcement().sequence)
	var lacking: Array[String] = MatchSource.missing(source)
	if not lacking.is_empty():
		return lacking
	var requested_mode: String = str(options.get("mode", MODE_LOCAL))
	if not MODES.has(requested_mode):
		return ["unknown mode " + requested_mode]
	mode = requested_mode
	manage_mouse = bool(options.get("manage_mouse", true))
	var blocked: Variant = options.get("input_blocked", Callable())
	_input_blocked = blocked as Callable if blocked is Callable else Callable()
	_drive = bool(options.get("drive", true))
	set_physics_process(_drive)
	set_process(_drive)
	_source = source
	_owner = str(source.call("owner_id"))
	_home_owner = _owner
	source.connect("combat_event", _on_combat_event)
	source.connect("participant_respawned", _on_participant_respawned)
	source.connect("match_finished", _on_match_finished)
	if source.has_signal("purchase_resolved"):
		source.connect("purchase_resolved", _on_purchase_resolved)
	if source.has_signal("selection_refused"):
		source.connect("selection_refused", _on_selection_refused)
	_attach_admin(source, options)
	_read_roster()
	_read_economy_presence()
	_match_dirty = true
	_net_stats.visible = false
	_layout_status()
	return []


func release() -> void:
	_detach_admin()
	if _source != null and is_instance_valid(_source):
		if _source.is_connected("combat_event", _on_combat_event):
			_source.disconnect("combat_event", _on_combat_event)
		if _source.is_connected("participant_respawned", _on_participant_respawned):
			_source.disconnect("participant_respawned", _on_participant_respawned)
		if _source.is_connected("match_finished", _on_match_finished):
			_source.disconnect("match_finished", _on_match_finished)
		if _source.has_signal("purchase_resolved") and _source.is_connected("purchase_resolved", _on_purchase_resolved):
			_source.disconnect("purchase_resolved", _on_purchase_resolved)
		if _source.has_signal("selection_refused") and _source.is_connected("selection_refused", _on_selection_refused):
			_source.disconnect("selection_refused", _on_selection_refused)
	_source = null
	_last_purchase = {}
	_purchase_pending = false
	_owner = ""
	_home_owner = ""
	_roster = []
	_replica = null
	_owner_alive = false
	_match = null
	_match_dirty = true
	_last_inventory = {}
	_inventory_seeded = false
	_killer_text = ""
	_last_print_key = ""
	_escape_points = []
	if is_instance_valid(_bang):
		_bang.call("reset_audio")
	if is_instance_valid(_role_row):
		_role_label.text = ""
		_role_row.hide()
		_tickets_label.text = ""
		_tickets_row.hide()
		_round_clock_label.text = ""
		_round_clock_label.hide()
	if _team_table != null and _team_table.is_built():
		_team_table.set_shown(false)
		_score_table.show()
	_state = STATE_IDLE
	_hide_match_widgets()
	_results.hide()
	reset_feedback()


func is_configured() -> bool:
	return _source != null


func match_source() -> Object:
	return _source


func owner_id() -> String:
	return _owner


func is_observer() -> bool:
	return _owner.is_empty()


func state() -> String:
	return _state


func is_playing() -> bool:
	return _state == STATE_PLAYING


func set_playing(value: bool) -> void:
	if _source == null or _state == STATE_RESULTS:
		return
	if value:
		_state = STATE_PLAYING
		_results.hide()
		_hud.visible = not is_observer()
		_match_dirty = true
		refresh()
		if manage_mouse:
			MouseCapture.set_mode(Input.MOUSE_MODE_CAPTURED if _owner_alive else Input.MOUSE_MODE_VISIBLE)
		return
	_set_buy_menu_open(false)
	_set_inventory_open(false)
	_state = STATE_IDLE
	_hide_match_widgets()
	if manage_mouse:
		MouseCapture.set_mode(Input.MOUSE_MODE_VISIBLE)


func set_aim_mode(value: String) -> void:
	_aim_mode = value


func _show_aim_mode_notice() -> void:
	var announced: Dictionary = AimModeCycle.last_announcement()
	if int(announced.sequence) == _aim_notice_seen:
		return
	_aim_notice_seen = int(announced.sequence)
	if is_instance_valid(_kill_feed):
		_kill_feed.add_notice("Aim:", AimModeCycle.label(str(announced.mode)))


## Source units, `cg.escapePoint`'s space (`cg_ents.c:1494`). Call after `configure`, which clears it.
func set_escape_arena(arena: Object) -> void:
	_escape_points = []
	var zones: Variant = arena.get("escape_zones") if arena != null else null
	if zones is RefCounted and (zones as RefCounted).has_method(&"midpoints"):
		_escape_points = (zones as RefCounted).call(&"midpoints")


func set_escape_points(points: Array) -> void:
	_escape_points = points.duplicate()


## `cg_showescape` (`cg_main.c:261,520`): default "1". No settings row writes it.
func set_show_escape(value: bool) -> void:
	_show_escape = value


## `provider` returns `{"eye": source units, "yaw": source degrees}` or `{}`.
func set_escape_view(provider: Callable) -> void:
	_escape_view = provider


func _escape_view_now() -> Dictionary:
	if _escape_view.is_valid():
		return _escape_view.call() as Dictionary
	var camera: Camera3D = get_viewport().get_camera_3d() if is_inside_tree() else null
	if camera == null:
		return {}
	return {
		"eye": MapEntityBody.to_source(camera.global_position),
		"yaw": EscapeIndicator.source_yaw_of_godot_forward(-camera.global_transform.basis.z),
	}


func set_asset_warning(text: String) -> void:
	_asset_warning.text = text
	_asset_warning.visible = _state == STATE_PLAYING and not text.is_empty()
	_layout_status()


## A network client learns of the economy only from its first owner state, after the welcome.
func refresh_economy_presence() -> void:
	if _source != null:
		_read_economy_presence()


func set_net_stats(text: String) -> void:
	_net_stats.text = text
	_net_stats.visible = mode == MODE_NETWORK and _state == STATE_PLAYING and not text.is_empty() and not _buy_open
	_layout_status()


## In network mode the asset warning goes under the stats, whose third line covers its local y 64.
## The same scaled numbers as `_build`, or the warning jumps back under the performance overlay.
func _layout_status() -> void:
	var gap: float = UiScale.space(6.0)
	var below: float = UiScale.space(ASSET_WARNING_Y)
	if mode == MODE_NETWORK and not _net_stats.text.is_empty():
		below = maxf(below, _net_stats.position.y + _net_stats.get_combined_minimum_size().y + gap)
	_asset_warning.position.y = below
	if is_instance_valid(_hit_report):
		var report_top: float = UiScale.space(14.0)
		if mode == MODE_NETWORK and not _net_stats.text.is_empty():
			report_top = _net_stats.position.y + _net_stats.get_combined_minimum_size().y + gap
		if not _asset_warning.text.is_empty():
			report_top = maxf(report_top, below + _asset_warning.get_combined_minimum_size().y + gap)
		_hit_report.position = Vector2(UiScale.space(20.0), report_top)


func net_stats_text() -> String:
	return _net_stats.text


func reset_feedback() -> void:
	_damage_remaining = 0.0
	if is_instance_valid(_damage_flash):
		_damage_flash.modulate.a = 0.0
	if is_instance_valid(_kill_feed):
		_kill_feed.reset_feed()
	if is_instance_valid(_hit_report):
		_hit_report.reset_report()
	if is_instance_valid(_pickup_notice):
		_pickup_notice.clear_notice()


func owner_alive() -> bool:
	return _owner_alive


func owns_input() -> bool:
	return _buy_open or is_admin_panel_open()


func is_inventory_expanded() -> bool:
	return _inventory.is_expanded()


func is_buy_menu_open() -> bool:
	return _buy_open


func is_scoreboard_held() -> bool:
	return _scoreboard_held


## `default.cfg:35` binds G to `dropweapon`. A refusal is silent, as in the original.
func request_drop() -> bool:
	if _state != STATE_PLAYING or _source == null or is_observer():
		return false
	if not MatchSource.offers(_source, "request_drop"):
		return false
	var result: Dictionary = _source.call("request_drop", _owner)
	return bool(result.get("accepted", false))


func request_respawn() -> bool:
	if _state != STATE_PLAYING or _source == null or is_observer() or owner_spectating() or owner_driving():
		return false
	return bool(_source.call("request_respawn", _owner))


## A watching player's keys belong to their camera (`g_active.c:672-675`, `:724-731`). This HUD neither acts
## on nor consumes them, since it sees every event before the host that owns the camera.
func owner_spectating() -> bool:
	if _replica == null or _match == null:
		return false
	return int(_match.spectating.get(_replica.slot, 0)) != 0


## `SF_DU_WON` (`g_main.c:3170-3173`) marks a Duel winner who is past their medal window and still
## alive. Their `request_respawn` is the press that leaves the session.
func owner_medalled() -> bool:
	if _replica == null or _match == null or int(_match.gametype) != Gametype.GT_DUEL or owner_spectating():
		return false
	return bool(_match.duel_medalled.get(_replica.slot, false))


func owner_following() -> bool:
	if _replica == null or _match == null:
		return false
	return int(_match.spectating.get(_replica.slot, 0)) == SpectatorState.FOLLOW


## Read only while `owner_following()`, so a host may leave the last id in place when the follow ends.
func set_followed_id(id: String) -> void:
	_followed_id = id


func _bound_name(id: String) -> String:
	var bindings: ControlBindings = ControlBindings.shared() as ControlBindings
	for binding: String in bindings.bindings_of(id):
		if not binding.is_empty():
			return bindings.display_name(binding)
	return bindings.display_name("")


## The old seat's menus close first, while the source can still hear it.
func set_view_owner(id: String) -> void:
	if _source == null or id.is_empty() or id == _owner:
		return
	_set_buy_menu_open(false)
	_set_inventory_open(false)
	_owner = id
	_replica = null
	_owner_alive = false
	_last_inventory = {}
	_inventory_seeded = false
	_killer_text = ""
	_followed_id = ""
	_last_purchase = {}
	_purchase_pending = false
	_sent_selection_mark = ""
	_sent_from_picker = true
	_source_selection = false
	_scoreboard_held = false
	_damage_remaining = 0.0
	if is_instance_valid(_hit_report):
		_hit_report.reset_report()
	if is_instance_valid(_pickup_notice):
		_pickup_notice.clear_notice()
	_read_economy_presence()
	_match_dirty = true
	_scoreboard_dirty = true
	if _state == STATE_PLAYING:
		refresh()
		var paused: bool = _match != null and _match.paused
		if manage_mouse and not paused and not _blocked():
			MouseCapture.set_mode(Input.MOUSE_MODE_CAPTURED if _owner_alive else Input.MOUSE_MODE_VISIBLE)


func owner_driving() -> bool:
	return not _home_owner.is_empty() and _owner != _home_owner


func take_over_candidate() -> String:
	if _source == null or _state != STATE_PLAYING or is_observer() or owner_driving() or not owner_following() or _followed_id.is_empty():
		return ""
	if not MatchSource.offers(_source, "can_take_over") or not MatchSource.offers(_source, "request_take_over"):
		return ""
	return _followed_id if bool(_source.call("can_take_over", _home_owner, _followed_id)) else ""


func take_over_prompt() -> String:
	return _take_over_prompt.text if is_instance_valid(_take_over_prompt) and _take_over_prompt.visible else ""


## The host moves the camera and the owner only when the `take_over` event arrives.
func request_take_over(target_id: String) -> Dictionary:
	if _source == null or is_observer() or not MatchSource.offers(_source, "request_take_over"):
		return {"accepted": false, "reason": "not_offered"}
	var result: Dictionary = _source.call("request_take_over", _home_owner, target_id)
	if not bool(result.get("accepted", false)) and not bool(result.get("pending", false)):
		say_take_over_refusal(str(result.get("reason", "")))
	return result


func say_take_over_refusal(reason: String) -> void:
	if is_instance_valid(_kill_feed):
		_kill_feed.add_notice("Take over:", MatchHudText.take_over_refusal_text(reason))


func _update_take_over_prompt() -> void:
	if not is_instance_valid(_take_over_prompt):
		return
	var candidate: String = take_over_candidate()
	_take_over_prompt.visible = not candidate.is_empty() and not _inventory.is_expanded() and not _buy_open
	_take_over_prompt.text = "%s: play as %s" % [_bound_name("use"), _name_of(candidate)] if not candidate.is_empty() else ""


func request_suicide() -> bool:
	# Never the bot a dead player drives, because it is the round's body and not theirs to end.
	if _source == null or is_observer() or owner_driving():
		return false
	return bool(_source.call("request_suicide", _owner))


## Read from the source now, because the HUD's cached copy is stale while it is idle.
func team_switch_rows() -> Array[Dictionary]:
	var none: Array[Dictionary] = []
	if _source == null or is_observer() or not MatchSource.offers(_source, "request_team_switch"):
		return none
	# Ask for the player's own seat even while they drive a bot, because a press ends the takeover.
	var replica: ParticipantReplica = _source.call("replica_of", _home_owner, true) as ParticipantReplica
	if replica == null or replica.slot < 0:
		return none
	var wait_ms: int = 0
	if MatchSource.offers(_source, "team_switch_wait_ms"):
		wait_ms = int(_source.call("team_switch_wait_ms", _home_owner))
	return MatchHudText.team_switch_rows_for(_source.call("match_replica") as MatchReplica, replica.slot, wait_ms)


## Refused while the local match is paused, so the pause menu resumes before it asks.
func request_team_switch(team: String) -> Dictionary:
	if _source == null or is_observer() or not MatchSource.offers(_source, "request_team_switch"):
		return {"accepted": false, "reason": "not_offered"}
	var result: Dictionary = _source.call("request_team_switch", _home_owner, team)
	if not bool(result.get("accepted", false)) and not bool(result.get("pending", false)):
		say_team_switch_refusal(str(result.get("reason", "")), team)
	return result


func say_team_switch_refusal(reason: String, asked: String) -> void:
	if is_instance_valid(_kill_feed):
		_kill_feed.add_notice("Team:", MatchHudText.team_switch_refusal_text(reason, asked))


func set_inventory_open(value: bool) -> void:
	_set_inventory_open(value)


func set_buy_menu_open(value: bool) -> void:
	_set_buy_menu_open(value)


func set_scoreboard_held(value: bool) -> void:
	if _state != STATE_PLAYING:
		return
	if value and _inventory.is_expanded():
		_set_inventory_open(false)
	if value and not _scoreboard_held:
		_match_dirty = true
	if not value and _scoreboard_held:
		# CG_ScoresUp_f: the fade starts when the key lets go.
		_scoreboard_fade_ms = SCOREBOARD_FADE_MS
	_scoreboard_held = value
	refresh()


## A slow frame running three ticks refreshes once, for the time they covered.
func _physics_process(delta: float) -> void:
	_unrefreshed_s += delta


func _process(delta: float) -> void:
	if _unrefreshed_s > 0.0:
		var owed: float = _unrefreshed_s
		_unrefreshed_s = 0.0
		refresh(owed)
	advance(delta)


## `delta` ages the cached match between polls.
func refresh(delta: float = 0.0) -> void:
	if _source == null:
		return
	_match_age_ms += maxf(0.0, delta) * 1000.0
	if _state != STATE_PLAYING:
		return
	FrameProfiler.begin(&"hud/refresh")
	_read_owner()
	_poll_match()
	_show_aim_mode_notice()
	var alive: bool = _owner_alive
	var inventory: Dictionary = _replica.inventory if _replica != null else {}
	var paused: bool = _match.paused if _match != null else false
	var finished: bool = _match != null and _match.phase != "playing"
	if _buy_open and (not alive or not _has_economy or paused or finished or not bool(_source.call("is_inventory_open", _owner))):
		_buy_open = false
		_buy_menu.set_open(false)
	if _buy_open:
		_buy_menu.update_snapshot(_source.call("economy_snapshot", _owner) as Dictionary, not paused, "paused")
	if inventory.is_empty() or not alive:
		_set_inventory_open(false)
	_inventory.set_physical_selection_enabled(true)
	if not _inventory_seeded or inventory != _last_inventory:
		_inventory_seeded = true
		_last_inventory = inventory
		_inventory.update_inventory(inventory)
	_inventory.visible = not inventory.is_empty() and alive and not _buy_open
	if not is_observer() and not _buy_open and not bool(_source.call("is_inventory_open", _owner)):
		_inventory.set_expanded(false)
	if not _inventory.is_expanded():
		_source_selection = false
	_layout_inventory()
	_asset_warning.visible = not _asset_warning.text.is_empty()
	_net_stats.visible = mode == MODE_NETWORK and not _net_stats.text.is_empty() and not _buy_open
	_clock.text = MatchHudText.clock_text(_match, HudMatchValues.running_ms(_match, _match_age_ms))
	_fresh_read()
	if _replica != null:
		_hud.visible = true
		var status: Dictionary = _hud_status(_replica, inventory)
		_hud.update_status(status)
		_track_center_print(status)
	else:
		_hud.visible = false
	_update_take_over_prompt()
	_update_round_scoreboard()
	if _scoreboard_dirty:
		_scoreboard_dirty = false
		_score_rows = HudResultsValues.roster_score_rows(_match, _roster, _owner, -1, _actor_name)
		MenuTable.fill_table(_score_table, _score_rows, SCORE_TABLE_FONT)
		_fill_team_table()
		# `CG_GAME_TYPE`: a Duel match's table says Duel.
		_scoreboard_title.text = MatchHudText.gametype_title(_match.gametype if _match != null else Gametype.GT_FFA)
	_apply_scoreboard()
	_match_bar.visible = HudMatchValues.clock_shown(_match) and not _scoreboard.visible and not _inventory.is_expanded() and not _buy_open
	# A watching player waits for no body, so they get the spectator lines instead.
	var waiting: bool = _replica != null and not alive and not owner_spectating()
	_death_panel.visible = waiting
	if waiting:
		var panel: Dictionary = {}
		for policy: HudModePolicy in _policies():
			panel = policy.death_panel(_read)
			if not panel.is_empty():
				break
		_respawn_button.disabled = bool(panel.get("button_disabled", false))
		_respawn_button.text = str(panel.get("button_text", ""))
		_death_text.text = str(panel.get("text", ""))
	FrameProfiler.end(&"hud/refresh")


func advance(delta: float) -> void:
	FrameProfiler.begin(&"hud/advance")
	var on_screen: bool = _state == STATE_PLAYING
	_damage_flash.modulate.a = DAMAGE_FLASH_ALPHA * clampf(_damage_remaining / DAMAGE_FLASH_SECONDS, 0.0, 1.0) if on_screen else 0.0
	if on_screen:
		_damage_remaining = maxf(0.0, _damage_remaining - delta)
		_kill_feed.advance_visual(roundi(delta * 1000.0))
		_pickup_notice.advance_visual(roundi(delta * 1000.0))
		_hit_report.advance_visual(delta * 1000.0)
		if _scoreboard_fade_ms > 0.0:
			_scoreboard_fade_ms = maxf(0.0, _scoreboard_fade_ms - delta * 1000.0)
			_apply_scoreboard()
	_kill_feed.visible = (_state == STATE_PLAYING or _state == STATE_RESULTS) and not _inventory.is_expanded() and not _buy_open
	_hit_report.visible = on_screen and not _inventory.is_expanded() and not _buy_open
	# CG_DrawPickupItem returns early for a dead player.
	_pickup_notice.visible = on_screen and _owner_alive and not _inventory.is_expanded() and not _buy_open
	FrameProfiler.end(&"hud/advance")


## CG_DrawScoreboard: full strength while held or dead, else fading from Tab's release.
func _apply_scoreboard() -> void:
	# Forced up for `PM_DEAD && !(pm_flags & PMF_FOLLOW)` (`cg_draw.c:3186-3189`), never over a
	# watching player's view.
	var dead: bool = _replica != null and not _owner_alive and not is_observer() and not owner_spectating()
	var forced: bool = _scoreboard_held or (dead and not HudMatchValues.in_warmup(_match))
	var shown: bool = _state == STATE_PLAYING and (forced or _scoreboard_fade_ms > 0.0)
	if not shown and _scoreboard.visible:
		# Clear the killer as the table goes away, and not while the table is still waiting to come up.
		_killer_text = ""
	_scoreboard.visible = shown
	_scoreboard.modulate.a = 1.0 if forced else clampf(_scoreboard_fade_ms / SCOREBOARD_FADE_MS, 0.0, 1.0)
	_killed_by.text = _killer_text
	_killed_by.visible = not _killer_text.is_empty()


func _read_owner() -> void:
	if is_observer():
		_replica = null
		_owner_alive = false
		return
	_replica = _source.call("replica_of", _owner, true) as ParticipantReplica
	_owner_alive = _replica != null and _replica.alive
	if _replica != null and _replica.slot < 0:
		_replica = null
		_owner_alive = false


func _poll_match() -> void:
	if HudMatchValues.match_read_due(_match, _match_dirty, _match_age_ms, _replica != null and not _owner_alive):
		_read_match()


func _read_match() -> void:
	_match = _source.call("match_replica") as MatchReplica
	_match_dirty = false
	_match_age_ms = 0.0
	_scoreboard_dirty = true


func _read_roster() -> void:
	var ids: Variant = _source.call("participant_ids")
	_roster = []
	if ids is Array:
		for id: Variant in ids:
			_roster.append(str(id))
	_scoreboard_dirty = true


func _read_economy_presence() -> void:
	if is_observer():
		_has_economy = false
		return
	var snapshot: Variant = _source.call("economy_snapshot", _owner)
	_has_economy = snapshot is Dictionary and not (snapshot as Dictionary).is_empty()


func _policies() -> Array:
	return HudModePolicies.for_gametype(int(_match.gametype) if _match != null else Gametype.GT_FFA)


func _fresh_read() -> void:
	_read.match_now = _match
	_read.owner_replica = _replica
	_read.roster = _roster
	_read.owner_id = _owner
	_read.followed_id = _followed_id
	_read.running_ms = HudMatchValues.running_ms(_match, _match_age_ms)
	_read.spectating = owner_spectating()
	_read.following = owner_following()
	_read.medalled = owner_medalled()
	_read.scoreboard_up = _scoreboard_held or _scoreboard_fade_ms > 0.0


func _hud_status(replica: ParticipantReplica, inventory: Dictionary) -> Dictionary:
	# At the Sharps scope's glass CG_DrawCrosshair returns before the ordinary one (cg_draw.c:2691-2721).
	var crosshair_visible: bool = replica.alive and MouseCapture.get_mode() == Input.MOUSE_MODE_CAPTURED and _aim_mode == "vanilla" and not bool(inventory.get("scoped", false))
	var status: Dictionary = HudMatchValues.status_values(replica, inventory, _match, _roster, _owner, _has_economy, crosshair_visible)
	for policy: HudModePolicy in _policies():
		policy.add_status(status, _read)
	return status


## `CG_ScanForCrosshairEntity` (`cg_draw.c:2943-2952`): one ray per refresh.
func _crosshair_friend() -> bool:
	if _match == null or _replica == null or not _replica.alive or owner_spectating() or not is_inside_tree():
		return false
	var gametype: int = int(_match.gametype)
	var viewer_team: int = _read.viewer_team()
	if not CrosshairScan.applies(gametype, viewer_team):
		return false
	var viewport: Viewport = get_viewport()
	var world: World3D = viewport.find_world_3d()
	if world == null:
		return false
	var slot: int = CrosshairScan.slot_under_reticle(world.direct_space_state, viewport.get_camera_3d(), _roster)
	if slot < 0 or slot == _replica.slot:
		return false
	if not CrosshairScan.is_friend(gametype, viewer_team, int(_match.teams.get(slot, TeamState.TEAM_FREE))):
		return false
	var other: ParticipantReplica = _source.call("replica_of", _roster[slot], false) as ParticipantReplica
	return other != null and other.alive


## The angle toward the last authored door for the bag's carrier in Bank Robbery (`cg_draw.c:2192-2195`), else null.
func _escape_angle() -> Variant:
	if _match == null or _replica == null:
		return null
	var carries: bool = int(_match.bag_slot) == _replica.slot
	if not EscapeIndicator.shown(_show_escape, int(_match.gametype), carries):
		return null
	var point: Variant = EscapeIndicator.pick_point(_escape_points)
	var view: Dictionary = _escape_view_now()
	if point == null or view.is_empty():
		return null
	return EscapeIndicator.relative_angle(view.eye as Vector3, point as Vector3, float(view.yaw))


## `CG_CenterPrint` bangs for every call (`cg_draw.c:2511`). A print older than its lifetime, as a
## late joiner computes it, was never sent to the joiner and is not announced.
func _track_center_print(status: Dictionary) -> void:
	var text: String = str(status.get("center_print", ""))
	var age: int = int(status.get("center_print_age_ms", 0))
	if text.is_empty() or age < 0 or age >= OriginalHUD.CENTER_PRINT_MS:
		_last_print_key = ""
		return
	var key: String = str(status.get("center_print_key", ""))
	for policy: HudModePolicy in _policies():
		if not key.is_empty():
			break
		key = policy.center_print_key(text, age, _read)
	if key == _last_print_key:
		return
	_last_print_key = key
	if is_instance_valid(_bang):
		_bang.call("play_bang")


func _update_round_scoreboard() -> void:
	var lines: Dictionary = {}
	for policy: HudModePolicy in _policies():
		lines = policy.scoreboard_lines(_read)
		if not lines.is_empty():
			break
	var role: String = str(lines.get("role", ""))
	var tickets: String = str(lines.get("tickets", ""))
	var clock: String = str(lines.get("clock", ""))
	_role_label.text = role
	_role_row.visible = not role.is_empty()
	_tickets_label.text = tickets
	_tickets_row.visible = not tickets.is_empty()
	_round_clock_label.text = "Roundtime: %s" % clock if not clock.is_empty() else ""
	_round_clock_label.visible = not clock.is_empty()


func _actor_name(id: String) -> String:
	return _name_of(id) if not id.is_empty() else "NO WINNER"


## CS_PLAYERS "n", as cg_event.c reads it, else one derived from the id.
func _name_of(id: String) -> String:
	if _source != null and MatchSource.offers(_source, "display_name"):
		var named: String = str(_source.call("display_name", id))
		if not named.is_empty():
			return named
	return id.replace("_", " ").capitalize()


func _fill_team_table() -> void:
	var team_mode: bool = _match != null and Gametype.is_team_gametype(int(_match.gametype))
	_team_table.set_shown(team_mode)
	_score_table.visible = not team_mode
	if not team_mode:
		return
	_team_table.fill(_match, _roster, _actor_name)


func _dead_mark() -> Control:
	return _team_table.dead_mark()


func team_table_view() -> Dictionary:
	return _team_table.view()


func _on_combat_event(event: Dictionary) -> void:
	FrameProfiler.begin(&"emit/hud")
	var kind: String = str(event.get("kind", ""))
	match kind:
		"shot", "melee", "hurt":
			# CG_DamageFeedback, the killing blow included. A centred overlay approximates
			# viewBloodBlend, with no direction and no view kick.
			if not is_observer() and str(event.get("victim_id", "")) == _owner and int(event.get("damage", 0)) > 0:
				_damage_remaining = DAMAGE_FLASH_SECONDS
			_report_owner_hit(event)
		"death":
			var victim: String = str(event.get("victim_id", ""))
			_kill_feed.add_kill(event, _name_of(victim), _name_of(str(event.get("killer_id", event.get("actor_id", "")))))
			var notice: String = MatchHudText.obituary_notice(event)
			if not notice.is_empty():
				_kill_feed.add_notice(_name_of(victim), notice)
			_match_dirty = true
			if victim == _owner and not is_observer():
				# A network death event can come a snapshot before the one that says the owner is dead.
				_killer_text = MatchHudText.killer_text(event, victim, _name_of)
			if victim == _owner and not is_observer() and manage_mouse and _state == STATE_PLAYING:
				MouseCapture.set_mode(Input.MOUSE_MODE_VISIBLE)
		"restart":
			if _state == STATE_RESULTS:
				close_admin_panel()
			reset_feedback()
			_killer_text = ""
			_last_print_key = ""
			_read_roster()
			_read_economy_presence()
			_last_inventory = {}
			_inventory_seeded = false
			_match_dirty = true
			if _state == STATE_RESULTS:
				_results.hide()
				_state = STATE_IDLE
		"join", "leave":
			_read_roster()
			_match_dirty = true
			var who: String = str(event.get("actor_id", ""))
			if not who.is_empty():
				_kill_feed.add_notice(_name_of(who), "entered the game" if kind == "join" else "left the game")
		"take_over":
			_match_dirty = true
			_scoreboard_dirty = true
			_kill_feed.add_notice(_name_of(str(event.get("target_id", ""))), "is now played by %s" % _name_of(str(event.get("actor_id", ""))))
		"take_over_end":
			_match_dirty = true
			_scoreboard_dirty = true
			_kill_feed.add_notice(_name_of(str(event.get("target_id", ""))), "is a bot again")
		"item_pickup":
			# CG_DrawPickupItem shows only what the player took themselves.
			if str(event.get("actor_id", "")) == _owner and not is_observer():
				_pickup_notice.show_pickup(str(event.get("item_class", "")), int(event.get("count", 0)))
		"pause":
			_match_dirty = true
	FrameProfiler.end(&"emit/hud")


func _report_owner_hit(event: Dictionary) -> void:
	var victim: String = str(event.get("victim_id", ""))
	var damage: int = int(event.get("damage", 0))
	if is_observer() or damage <= 0 or victim.is_empty() or victim == _owner or str(event.get("actor_id", "")) != _owner:
		return
	_hit_report.add_hit(victim, _name_of(victim), int(event.get("location", -1)), damage, bool(event.get("killed", false)), int(event.get("time_ms", -1)))


func _on_participant_respawned(id: String) -> void:
	_match_dirty = true
	if id != _owner or is_observer() or _state != STATE_PLAYING:
		return
	# A panel over the match (`input_blocked`, the admin panel) keeps the pointer; it decides on closing.
	if manage_mouse and not (_match != null and _match.paused) and not _blocked() and not is_admin_panel_open():
		MouseCapture.set_mode(Input.MOUSE_MODE_CAPTURED)


func _on_match_finished(_payload: Variant) -> void:
	if _source == null or _state == STATE_RESULTS:
		return
	close_admin_panel()
	_set_buy_menu_open(false)
	_set_inventory_open(false)
	_state = STATE_RESULTS
	_hide_match_widgets()
	_read_roster()
	_read_match()
	_show_results()
	if manage_mouse:
		MouseCapture.set_mode(Input.MOUSE_MODE_VISIBLE)
	results_shown.emit()


func _show_results() -> void:
	var heading: Dictionary = HudResultsValues.results_title(_match, _replica, _roster, _owner, _actor_name)
	var title_text: String = str(heading["title"])
	var lead_slot: int = int(heading["lead_slot"])
	var mode_text: String = MatchHudText.results_mode_text(int(_match.gametype))
	var scores: MenuTable.ScoreRows = HudResultsValues.roster_score_rows(_match, _roster, _owner, lead_slot, _actor_name)
	var reason_text: String = MatchHudText.results_reason_text(_match.reason)
	var next_text: String = ""
	var buttons: Array[Dictionary] = []
	var focused_index: int = 0
	if mode == MODE_NETWORK:
		next_text = _next_match_text()
		if admin_available():
			buttons.append({"text": "Server admin (%s)" % _bound_name("admin_panel"), "action": func() -> void: open_admin_panel(), "name": "AdminPanelButton"})
		buttons.append({"text": "Leave match", "action": func() -> void: main_menu_requested.emit(), "name": "MainMenuButton"})
		focused_index = buttons.size() - 1
	else:
		buttons.append({"text": "Rematch", "action": func() -> void: rematch_requested.emit(), "name": "RematchButton",
			"primary": true})
		buttons.append({"text": "Main menu", "action": func() -> void: main_menu_requested.emit(), "name": "MainMenuButton"})
	_results.show_results(title_text, mode_text, scores, reason_text, next_text, buttons, focused_index)


func _next_match_text() -> String:
	if not admin_available() and is_instance_valid(_admin_source) and MatchSource.offers(_admin_source, "admin_rematch_held") \
			and bool(_admin_source.call("admin_rematch_held")):
		return HudResultsValues.HELD_BY_THE_HOST
	var admin_state: Dictionary = _admin_source.call("admin_state") as Dictionary if admin_available() else {}
	return HudResultsValues.next_match_text(admin_state, _bound_name)


func results_text() -> Dictionary:
	return _results.results_text()


func _blocked() -> bool:
	return _input_blocked.is_valid() and bool(_input_blocked.call())


func _set_inventory_open(value: bool) -> void:
	if value:
		_set_buy_menu_open(false)
	var accepted: bool = false
	if _source != null and not is_observer():
		var requested: bool = value and _state == STATE_PLAYING and _inventory.visible and not _blocked()
		var was_open: bool = bool(_source.call("is_inventory_open", _owner))
		if requested or was_open:
			_source.call("set_inventory_open", _owner, requested)
		accepted = bool(_source.call("is_inventory_open", _owner))
	_inventory.set_expanded(accepted)
	if not accepted:
		_source_selection = false
	_layout_inventory()
	_match_bar.visible = _state == STATE_PLAYING and HudMatchValues.clock_shown(_match) and not _scoreboard.visible and not accepted
	_kill_feed.visible = not _inventory.is_expanded()


func _begin_source_selection() -> void:
	if not _inventory.is_expanded():
		_set_inventory_open(true)
	_source_selection = _inventory.is_expanded()


## Shares the owner's picker flag at the source, because to the rules an open menu is an open picker.
func _set_buy_menu_open(value: bool) -> void:
	var requested: bool = value and _state == STATE_PLAYING and _source != null and not is_observer() and not _blocked()
	if requested:
		_set_inventory_open(false)
		_scoreboard_held = false
	var accepted: bool = false
	if _source != null and not is_observer() and (requested or _buy_open):
		var paused: bool = _match != null and _match.paused
		var running: bool = _match == null or _match.phase == "playing"
		var allowed: bool = requested and _has_economy and _owner_alive and not paused and running
		_source.call("set_inventory_open", _owner, allowed)
		accepted = allowed and bool(_source.call("is_inventory_open", _owner))
		if accepted:
			_buy_menu.update_snapshot(_source.call("economy_snapshot", _owner) as Dictionary)
	_buy_open = accepted
	_buy_menu.set_open(accepted)
	_inventory.visible = not accepted and _state == STATE_PLAYING and _owner_alive and not _last_inventory.is_empty()
	_net_stats.visible = not accepted and mode == MODE_NETWORK and _state == STATE_PLAYING and not _net_stats.text.is_empty()
	if accepted:
		# The menu is mouse-driven, so release the pointer here rather than leave it to each session before GUI input arrives.
		if manage_mouse:
			MouseCapture.set_mode(Input.MOUSE_MODE_VISIBLE)
		_buy_menu.move_to_front()
	elif manage_mouse and _state == STATE_PLAYING and _source != null and not _inventory.is_expanded() and not _scoreboard_held and not _blocked() and _owner_alive:
		# A visible cursor would spend the next left click recapturing instead of firing.
		MouseCapture.set_mode(Input.MOUSE_MODE_CAPTURED)


func _purchase_item(item_id: String) -> void:
	if not _buy_open or _state != STATE_PLAYING or _source == null:
		return
	var transaction: Dictionary = _source.call("purchase", _owner, item_id) as Dictionary
	if bool(transaction.get("pending", false)):
		_purchase_pending = true
		return
	_show_purchase(transaction)


func _on_purchase_resolved(transaction: Dictionary) -> void:
	if _source == null:
		return
	_purchase_pending = false
	if _buy_open and _state == STATE_PLAYING:
		_show_purchase(transaction)
	else:
		_last_purchase = transaction.duplicate(true)


func _show_purchase(transaction: Dictionary) -> void:
	_last_purchase = transaction.duplicate(true)
	_buy_menu.show_result(transaction)
	refresh()


func _select_inventory_weapon(id: String) -> void:
	_select_from_picker({"kind": "weapon", "weapon_id": id})


func _select_inventory_instance(instance_id: String) -> void:
	_select_from_picker({"kind": "instance", "instance_id": instance_id})


func _select_inventory_pistol_pair(left_instance_id: String, right_instance_id: String) -> void:
	_select_from_picker({"kind": "pistol_pair", "left_instance_id": left_instance_id, "right_instance_id": right_instance_id})


func _select_from_picker(intent: Dictionary) -> void:
	if intent.is_empty() or _state != STATE_PLAYING or not _inventory.is_expanded() or _source == null:
		return
	_sent_selection_mark = _inventory.get_marked_weapon()
	_sent_from_picker = true
	if _send_selection(intent):
		_set_inventory_open(false)
		refresh()


## From a remote source, true means sent, not accepted.
func _send_selection(intent: Dictionary) -> bool:
	match str(intent.get("kind", "")):
		"weapon": return bool(_source.call("select_weapon", _owner, str(intent.weapon_id)))
		"instance": return bool(_source.call("select_instance", _owner, str(intent.instance_id)))
		"pistol_pair": return bool(_source.call("select_pistol_pair", _owner, str(intent.left_instance_id), str(intent.right_instance_id)))
	return false


## `lastusedweapon` (`CG_LastUsedWeapon_f`, `cg_weapons.c:3077-3131`), without opening the picker.
## It does nothing once that gun is gone.
func _select_last_used() -> void:
	if _source == null or not _owner_alive or owner_spectating():
		return
	var intent: Dictionary = _inventory.last_used_intent()
	if intent.is_empty():
		return
	_sent_from_picker = false
	if _send_selection(intent):
		if _inventory.is_expanded():
			_set_inventory_open(false)
		refresh()


## A refused `last_weapon` press opened no picker, so none is reopened for it.
func _on_selection_refused(selection: Dictionary) -> void:
	if not _sent_from_picker:
		return
	if _source == null or is_observer() or _state != STATE_PLAYING or not _owner_alive or _buy_open or _scoreboard_held:
		return
	if not _inventory.is_expanded():
		_set_inventory_open(true)
	if not _inventory.is_expanded():
		return
	var weapon: String = str(selection.get("weapon_id", ""))
	if weapon.is_empty():
		weapon = _sent_selection_mark
	if not weapon.is_empty():
		_inventory.set_marked_weapon(weapon)
	_source_selection = true


func _confirm_inventory_intent() -> void:
	_select_from_picker(_inventory.get_confirmation_intent())


func admin_available() -> bool:
	return _admin_source != null and is_instance_valid(_admin_source) \
		and MatchSource.offers(_admin_source, "admin_state") and MatchSource.offers(_admin_source, "request_admin") \
		and (not MatchSource.offers(_admin_source, "admin_allowed") or bool(_admin_source.call("admin_allowed")))


func is_admin_panel_open() -> bool:
	return _admin_panel != null and _admin_panel.is_open()


func admin_panel() -> AdminPanel:
	return _admin_panel


## A source with no state yet leaves it shut, because the panel has no empty-state drawing of its own.
func open_admin_panel() -> bool:
	if is_admin_panel_open():
		return true
	if not admin_available() or (_admin_source.call("admin_state") as Dictionary).is_empty():
		return false
	if _admin_panel == null:
		_admin_panel = AdminPanel.new()
		_admin_panel.closed.connect(_on_admin_panel_closed)
		add_child(_admin_panel)
	_admin_panel.configure(_admin_source)
	_admin_panel.open()
	if not _admin_panel.is_open():
		return false
	admin_panel_toggled.emit(true)
	return true


func close_admin_panel() -> void:
	if is_admin_panel_open():
		_admin_panel.close()


func toggle_admin_panel() -> bool:
	if is_admin_panel_open():
		close_admin_panel()
		return false
	return open_admin_panel()


func _on_admin_panel_closed() -> void:
	# A changed time limit shows only on the next read of the match, which a quiet match never does.
	_match_dirty = true
	if not _admin_quiet:
		admin_panel_toggled.emit(false)


## Esc and F5 are consumed, or Esc would also pause the match or open the menu behind (both read it
## after this HUD).
func _admin_panel_key(event: InputEvent) -> bool:
	var key: InputEventKey = event as InputEventKey
	var escape: bool = false
	if key != null and key.pressed and not key.echo:
		escape = (key.physical_keycode if key.physical_keycode != 0 else key.keycode) == KEY_ESCAPE
	if not escape and not event.is_action_pressed(&"admin_panel"):
		return false
	close_admin_panel()
	return true


func _attach_admin(source: Object, options: Dictionary) -> void:
	_admin_source = options.get("admin_source", source) as Object
	if _admin_source == null:
		return
	if _admin_source.has_signal("admin_state_changed"):
		_admin_source.connect("admin_state_changed", _on_admin_state_changed)
	if _admin_source.has_signal("admin_result"):
		_admin_source.connect("admin_result", _on_admin_result)


func _detach_admin() -> void:
	if _admin_panel != null:
		_admin_quiet = true
		_admin_panel.close()
		_admin_quiet = false
		_admin_panel.configure(null)
	if _admin_source != null and is_instance_valid(_admin_source):
		if _admin_source.has_signal("admin_state_changed") and _admin_source.is_connected("admin_state_changed", _on_admin_state_changed):
			_admin_source.disconnect("admin_state_changed", _on_admin_state_changed)
		if _admin_source.has_signal("admin_result") and _admin_source.is_connected("admin_result", _on_admin_result):
			_admin_source.disconnect("admin_result", _on_admin_result)
	_admin_source = null


## Variadic, because the arity of the remote source's signals is its own (see `match_source.gd`).
func _on_admin_state_changed(..._unused: Array) -> void:
	_match_dirty = true
	if _state == STATE_RESULTS:
		var notice: Label = _results.next_match_notice()
		if notice != null:
			notice.text = _next_match_text()
	if is_admin_panel_open():
		_admin_panel.refresh()


func _on_admin_result(...values: Array) -> void:
	if values.size() < 3 or bool(values[1]):
		return
	if is_admin_panel_open():
		_admin_panel.show_refusal(str(values[2]))
	elif is_instance_valid(_kill_feed):
		_kill_feed.add_notice("Admin:", AdminCommand.refusal_text(str(values[2])))


func _input(event: InputEvent) -> void:
	if handle_input(event):
		get_viewport().set_input_as_handled()


## What the HUD does not own is left for the host, whose `_input` runs after this one because the
## HUD is its child. Esc is the one key that cannot be rebound.
func handle_input(event: InputEvent) -> bool:
	if is_admin_panel_open():
		return _admin_panel_key(event)
	if _source != null and _state == STATE_RESULTS and mode == MODE_NETWORK and admin_available():
		if event.is_action_pressed(&"admin_panel"):
			toggle_admin_panel()
			return true
	if _source == null or _state != STATE_PLAYING or _blocked():
		return false
	var key: InputEventKey = event as InputEventKey
	var pressed_key: bool = key != null and key.pressed and not key.echo
	var code: int = 0
	if key != null:
		code = key.physical_keycode if key.physical_keycode != 0 else key.keycode
	if event.is_action_pressed(&"admin_panel") and admin_available():
		toggle_admin_panel()
		return true
	if is_observer():
		if event.is_action(&"scoreboard"):
			set_scoreboard_held(event.is_pressed())
			return true
		return false
	if event.is_action_pressed(&"buy_menu"):
		# The original client ignores its buy binding while the buy menu owns input.
		if not _buy_open:
			_set_buy_menu_open(true)
		return true
	if _buy_open:
		var to_inventory: bool = event.is_action_pressed(&"inventory")
		var to_scores: bool = event.is_action_pressed(&"scoreboard")
		if (pressed_key and code == KEY_ESCAPE) or to_inventory or to_scores:
			_set_buy_menu_open(false)
			if to_inventory:
				_set_inventory_open(true)
			if to_scores:
				_scoreboard_held = true
				_match_dirty = true
				refresh()
			return true
		# For hosts that reach `_input` before the menu consumes its own keys.
		if pressed_key:
			return _buy_menu.handle_shortcut(code as Key)
		return false
	var mouse: InputEventMouseButton = event as InputEventMouseButton
	if _inventory.visible:
		var step: int = 1 if event.is_action_pressed(&"weapon_next") else (-1 if event.is_action_pressed(&"weapon_prev") else 0)
		if step != 0 and (not _inventory.is_expanded() or _source_selection):
			_begin_source_selection()
			if _inventory.is_expanded():
				_inventory.cycle_marked(step)
			return true
		if _source_selection and _inventory.is_expanded() and event.is_action_pressed(&"attack"):
			_confirm_inventory_intent()
			return true
		for index: int in WEAPON_CATEGORY_ACTIONS.size():
			if event.is_action_pressed(WEAPON_CATEGORY_ACTIONS[index]):
				_begin_source_selection()
				if _inventory.is_expanded():
					_inventory.mark_category(index + 1)
				return true
		if event.is_action_pressed(&"last_weapon"):
			_select_last_used()
			return true
	if event.is_action_pressed(&"attack") and _replica != null and not _owner_alive and not owner_spectating():
		request_respawn()
		return true
	# A medalled Duel winner is alive, and attack is their only way out (`g_active.c:1836-1845`).
	if event.is_action_pressed(&"attack") and owner_medalled():
		request_respawn()
		return true
	if key == null and mouse == null:
		return false
	if event.is_action_pressed(&"inventory") and _inventory.visible:
		_set_inventory_open(not _inventory.is_expanded())
		return true
	if pressed_key and code == KEY_ESCAPE and _inventory.is_expanded():
		_set_inventory_open(false)
		return true
	if event.is_action_pressed(&"drop_weapon") and _owner_alive:
		request_drop()
		return true
	if event.is_action(&"scoreboard"):
		set_scoreboard_held(event.is_pressed())
		return true
	if event.is_action_pressed(&"jump") and _replica != null and not _owner_alive and not owner_spectating():
		request_respawn()
		return true
	return false


func _build() -> void:
	# Build it first, so the results screen sits under everything else.
	_results = ResultsPanel.new(_label, _button)
	_results.build(self)

	_hud = OriginalHUD.new()
	_hud.name = "OriginalHUD"
	add_child(_hud)
	_inventory = InventoryHUD.new()
	_inventory.name = "WeaponInventory"
	add_child(_inventory)
	_buy_menu = BuyMenu.new()
	_buy_menu.name = "DeathmatchBuyMenu"
	add_child(_buy_menu)
	_buy_menu.purchase_requested.connect(_purchase_item)
	_buy_menu.close_requested.connect(func() -> void: _set_buy_menu_open(false))
	_inventory.set_source_layout(true)
	_inventory.weapon_selected.connect(_select_inventory_weapon)
	_inventory.instance_selected.connect(_select_inventory_instance)
	_inventory.pistol_pair_selected.connect(_select_inventory_pistol_pair)

	_match_bar = PanelContainer.new()
	_match_bar.name = "MatchBar"
	_match_bar.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	_match_bar.offset_left = -UiScale.space(130.0)
	_match_bar.offset_right = -UiScale.space(18.0)
	_match_bar.offset_top = UiScale.space(14.0)
	_match_bar.offset_bottom = UiScale.space(42.0)
	_match_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_match_bar.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	add_child(_match_bar)
	_clock = _label("", 14)
	_clock.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_match_bar.add_child(_clock)
	_asset_warning = _label("", 16)
	_asset_warning.name = "AssetWarning"
	_asset_warning.position = Vector2(UiScale.space(20.0), UiScale.space(ASSET_WARNING_Y))
	_asset_warning.modulate = Color("ffb49b")
	add_child(_asset_warning)
	_take_over_prompt = _label("", 22, true)
	_take_over_prompt.name = "TakeOverPrompt"
	_take_over_prompt.anchor_left = 0.0
	_take_over_prompt.anchor_right = 1.0
	_take_over_prompt.anchor_top = 1.0
	_take_over_prompt.anchor_bottom = 1.0
	_take_over_prompt.offset_top = -UiScale.space(170.0)
	_take_over_prompt.offset_bottom = -UiScale.space(130.0)
	_take_over_prompt.modulate = Color("ffe9b0")
	_take_over_prompt.hide()
	add_child(_take_over_prompt)

	# A dead owner has both up at once, the killer named on the table as in the original.
	var centre: CenterContainer = CenterContainer.new()
	centre.name = "CentrePanels"
	centre.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	centre.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(centre)
	var stack: VBoxContainer = VBoxContainer.new()
	stack.add_theme_constant_override("separation", UiScale.gap(12))
	stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
	centre.add_child(stack)
	_scoreboard = PanelContainer.new()
	_scoreboard.name = "Scoreboard"
	_scoreboard.custom_minimum_size = Vector2(UiScale.space(480.0), UiScale.space(220.0))
	MatchPanelLook.dress_panel(_scoreboard)
	stack.add_child(_scoreboard)
	var scores_content: VBoxContainer = VBoxContainer.new()
	scores_content.add_theme_constant_override("separation", UiScale.gap(14))
	_scoreboard.add_child(scores_content)
	_scoreboard_title = _label(MatchHudText.gametype_title(Gametype.GT_FFA), 28, true)
	_scoreboard_title.name = "ScoreboardTitle"
	scores_content.add_child(_scoreboard_title)
	_killed_by = _label("", 20, true)
	_killed_by.name = "KilledBy"
	_killed_by.modulate = Color("ffd89a")
	_killed_by.hide()
	scores_content.add_child(_killed_by)
	# The text to the icon's right (`cg_newdraw.c:697-704`).
	_role_row = HBoxContainer.new()
	_role_row.name = "RoleLine"
	_role_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_role_row.add_theme_constant_override("separation", UiScale.gap(5))
	_role_icon = TextureRect.new()
	_role_icon.name = "RoleIcon"
	_role_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_role_icon.custom_minimum_size = Vector2.ONE * UiScale.space(ROLE_ICON_SIZE)
	_role_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_role_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_role_icon.texture = ContentImage.load_texture(MONEYBAG_ICON_PATH)
	_role_row.add_child(_role_icon)
	_role_label = _label("", 20)
	_role_label.name = "RoleText"
	_role_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_role_row.add_child(_role_label)
	_role_row.hide()
	scores_content.add_child(_role_row)
	_tickets_row = HBoxContainer.new()
	_tickets_row.name = "TicketsLine"
	_tickets_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tickets_row.add_theme_constant_override("separation", UiScale.gap(5))
	_tickets_label = _label("", 20)
	_tickets_label.name = "TicketsText"
	_tickets_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_tickets_row.add_child(_tickets_label)
	_tickets_row.hide()
	scores_content.add_child(_tickets_row)
	_score_table = MenuTable.score_table("ScoreTable")
	scores_content.add_child(_score_table)
	_team_table = TeamTableView.new(_label)
	_team_table.build(scores_content)
	_round_clock_label = _label("", 17)
	_round_clock_label.name = "RoundClock"
	_round_clock_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_round_clock_label.hide()
	scores_content.add_child(_round_clock_label)
	_death_panel = PanelContainer.new()
	_death_panel.name = "DeathPanel"
	_death_panel.custom_minimum_size = Vector2(UiScale.space(480.0), UiScale.space(150.0))
	MatchPanelLook.dress_panel(_death_panel)
	stack.add_child(_death_panel)
	var death_content: VBoxContainer = VBoxContainer.new()
	death_content.add_theme_constant_override("separation", UiScale.gap(12))
	_death_panel.add_child(death_content)
	death_content.add_child(_label("You died", 32, true))
	_death_text = _label("", 18, true)
	death_content.add_child(_death_text)
	_respawn_button = _button("Respawn", func() -> void: request_respawn(), "RespawnButton")
	MenuLook.set_primary(_respawn_button, true)
	death_content.add_child(_respawn_button)

	_damage_flash = TextureRect.new()
	_damage_flash.name = "DamageFlash"
	_damage_flash.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_damage_flash.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_damage_flash.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_damage_flash.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_damage_flash.texture = ContentImage.load_texture(BLOOD_SCREEN_PATH)
	_damage_flash.modulate.a = 0.0
	add_child(_damage_flash)
	_kill_feed = KillFeed.new()
	_kill_feed.name = "KillFeed"
	add_child(_kill_feed)
	_kill_feed.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	_kill_feed.offset_left = -UiScale.space(440.0)
	_kill_feed.offset_right = -UiScale.space(20.0)
	_kill_feed.offset_top = 96

	_pickup_notice = PickupNotice.new()
	add_child(_pickup_notice)
	# CG_DrawPickupItem's placement in the 640x480 layout, not its pixels: there is no weapon bar here.
	_pickup_notice.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	_pickup_notice.offset_left = UiScale.space(PICKUP_NOTICE_LEFT)
	_pickup_notice.offset_top = -UiScale.space(PICKUP_NOTICE_BOTTOM)
	_pickup_notice.offset_bottom = -UiScale.space(PICKUP_NOTICE_BOTTOM - 40.0)

	_net_stats = _label("", 16)
	_net_stats.name = "NetStats"
	_net_stats.position = Vector2(UiScale.space(18.0), UiScale.space(14.0))
	add_child(_net_stats)
	_hit_report = HitReport.new()
	_hit_report.position = Vector2(UiScale.space(20.0), UiScale.space(14.0))
	add_child(_hit_report)
	_bang = CenterPrintAudio.new()
	_bang.name = "CenterPrintAudio"
	add_child(_bang)
	_hide_match_widgets()


func _hide_match_widgets() -> void:
	if not is_instance_valid(_hud):
		return
	_hud.hide()
	_inventory.hide()
	_match_bar.hide()
	_death_panel.hide()
	_scoreboard.hide()
	_asset_warning.hide()
	_net_stats.hide()
	_hit_report.hide()
	if is_instance_valid(_take_over_prompt):
		_take_over_prompt.hide()
	_scoreboard_held = false
	_scoreboard_fade_ms = 0.0
	_damage_flash.modulate.a = 0.0
	_kill_feed.visible = _state == STATE_RESULTS


const PICKUP_NOTICE_LEFT: float = 180.0
const PICKUP_NOTICE_BOTTOM: float = 120.0


## Collapsed, the widget draws nothing; this only keeps its hit rect out of the way.
const INVENTORY_STRIP_TOP: float = 100.0


func _layout_inventory() -> void:
	if not is_instance_valid(_inventory) or not is_inside_tree():
		return
	var viewport_size: Vector2 = get_viewport().get_visible_rect().size
	if _inventory.is_expanded():
		_inventory.position = Vector2.ZERO
		_inventory.size = Vector2(640, 480)
		_inventory.scale = viewport_size / Vector2(640, 480)
		return
	var width: float = minf(460, viewport_size.x - 32)
	_inventory.scale = Vector2.ONE
	_inventory.position = Vector2(viewport_size.x - width - 16, INVENTORY_STRIP_TOP)
	_inventory.size = Vector2(width, maxf(220, viewport_size.y - INVENTORY_STRIP_TOP))


## `font_size` is the size this panel means, not the pixels it gets.
func _label(value: String, font_size: int = 20, centered: bool = false) -> Label:
	var label: Label = Label.new()
	label.text = value
	label.add_theme_font_size_override("font_size", UiScale.font(font_size))
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if centered:
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return label


func _button(value: String, action: Callable, button_name: String) -> Button:
	var button: Button = Button.new()
	button.name = button_name
	button.text = value
	button.custom_minimum_size.y = UiScale.space(42.0)
	button.pressed.connect(action)
	return button


func presentation_snapshot() -> Dictionary:
	return {
		"state": _state,
		"mode": mode,
		"owner_id": _owner,
		"hud_visible": _hud.visible,
		"status": _hud.get_presentation_snapshot(),
		"inventory_visible": _inventory.visible,
		"inventory_expanded": _inventory.is_expanded(),
		"buy_menu_open": _buy_open,
		"buy_menu_rows": _buy_menu.menu_rows().size(),
		"purchase_pending": _purchase_pending,
		"last_purchase_accepted": bool(_last_purchase.get("accepted", false)),
		"last_purchase_reason": str(_last_purchase.get("reason", "")),
		"match_bar_visible": _match_bar.visible,
		"clock": _clock.text,
		"death_panel_visible": _death_panel.visible,
		"death_text": _death_text.text,
		"respawn_button_text": _respawn_button.text,
		"respawn_button_disabled": _respawn_button.disabled,
		"scoreboard_visible": _scoreboard.visible,
		"scoreboard_alpha": _scoreboard.modulate.a,
		"scoreboard_text": _score_rows.text,
		"scoreboard_flat_visible": _score_table.visible,
		"team_table": team_table_view(),
		"scoreboard_title": _scoreboard_title.text,
		"role_line": _role_label.text if _role_row.visible else "",
		"role_icon": _role_icon.texture != null,
		"tickets_line": _tickets_label.text if _tickets_row.visible else "",
		"wave_text": RoundAnnouncements.wave_text(_match, HudMatchValues.round_now_ms(_match, _match_age_ms)) if _match != null else "",
		"round_clock": _round_clock_label.text if _round_clock_label.visible else "",
		"center_print_bangs": int(_bang.get("total")),
		"center_print_bang_requests": (_bang.get("requests") as Array).duplicate(),
		"killed_by_visible": _scoreboard.visible and _killed_by.visible,
		"killed_by_text": _killed_by.text,
		"kill_feed": _kill_feed.get_messages(),
		"kill_feed_rows": _kill_feed.get_rows(),
		"pickup_notice": _pickup_notice.shown_text(),
		"kill_feed_visible": _kill_feed.visible,
		"hit_report": _hit_report.get_messages(),
		"hit_report_visible": _hit_report.visible,
		"hit_report_rect": _hit_report.get_global_rect(),
		"kill_feed_rect": _kill_feed.get_global_rect(),
		"inventory_rect": _inventory.get_global_rect(),
		"damage_flash_alpha": _damage_flash.modulate.a,
		"results_visible": _results.is_shown(),
		"net_stats_visible": _net_stats.visible,
		"net_stats": _net_stats.text,
		"asset_warning_visible": _asset_warning.visible,
	}
