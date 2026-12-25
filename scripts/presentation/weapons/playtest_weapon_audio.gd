extends Node
## Public local-player sound consumer. Call only with accepted domain events.
## Source events: pinned SG v1.1 cg_event.c:1183-1208,1226-1239,1266-1303,
## 1352-1355; cg_weapons.c:745-765; cg_sg_utils.c:1129-1160.
const Router = preload("res://scripts/presentation/weapons/private_weapon_audio.gd")
const SourceAttenuation = preload("res://scripts/presentation/audio/source_attenuation.gd")
const ContentServices = preload("res://scripts/adapters/content/content_services.gd")
const StreamLoop = preload("res://scripts/presentation/audio/stream_loop.gd")
const LoopVoices = preload("res://scripts/presentation/audio/loop_voices.gd")
const SoundFamilies = preload("res://scripts/presentation/weapons/weapon_sound_families.gd")
const MANIFEST := "res://assets/_restricted_derivatives/weapon_audio/manifest.json"
const TRUSTED_SOURCES := "res://scripts/domain/weapons/data/private_sound_sources.json"
const FAMILIES := {
	"remington": {"primary": ["rem58_1", "rem58_2", "rem58_3"], "reload_started": ["rem58_reload"], "dry_fire": ["noammo"], "equip": ["changeto_pistol"]},
	"winchester": {"primary": ["winch66_1", "winch66_2", "winch66_3"], "reload_started": ["rifle_reload1"], "reload_inserted": ["rifle_reload2"], "dry_fire": ["noammo"], "equip": ["changeto_winch66"]}
}
## Read by `_ready`; set it before the node enters the tree.
var trusted_sources_path: String = TRUSTED_SOURCES
var _router := Router.new()
var _random := RandomNumberGenerator.new()
var _selected := ""
var _dispatched := 0
var _last: Dictionary = {}
var _issues: Array[String] = []
var _ready_sounds: Dictionary = {}
var _families: Dictionary = FAMILIES.duplicate(true)
var _loop_set := LoopVoices.new()
var _loops: Dictionary:
	get:
		return _loop_set.voices

func _ready() -> void:
	add_child(_router)
	_random.randomize() # Cosmetic only; never consumes gameplay RNG.
	_load_arsenal_families()
	if ContentServices.mode() == ContentServices.MODE_INSTALLED:
		_configure_installed_sounds()
		return
	var manifest: Variant = JSON.parse_string(FileAccess.get_file_as_string(MANIFEST)) if FileAccess.file_exists(MANIFEST) else null
	if not manifest is Dictionary or not manifest.get("entries") is Array or int(manifest.get("schema_version", 0)) != 1 or manifest.get("provenance", {}).get("disposition") != "restricted_private_derivative_not_for_distribution":
		_issues.append("Weapon audio missing: run tools/weapons/convert_private_audio.py --all --convert --acknowledge-restricted-use")
		push_warning(_issues[0])
		return
	var trusted: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(trusted_sources_path))
	var hashes := {}
	for row: Dictionary in trusted.entries:
		hashes[row.source_path] = row.source_sha256
	for row: Dictionary in manifest.entries:
		var name: String = str(row.get("source_path", "")).get_file().get_basename()
		if hashes.get(row.get("source_path", ""), "") != row.get("source_sha256", "invalid"):
			_issues.append("Unrecognized source hash: " + name)
			continue
		var mapping := {"source_path": row.get("source_path", ""), "expected_sha256": row.get("source_sha256", ""), "derivative_path": row.get("derivative_path", ""), "derivative_sha256": row.get("derivative_sha256", ""), "provenance_status": "verified_private", "source_confirmed": true}
		if not Router._is_sha256(str(mapping.derivative_sha256)):
			_issues.append("Missing derivative hash: " + name)
			continue
		_router.configure_weapon(name, {"primary": mapping})
		var inspected: Dictionary = _router.inspect_event(name, "primary")
		if bool(inspected.get("playback_available", false)):
			_ready_sounds[name] = true
		else:
			_issues.append(name + ": " + str(inspected.reason))

## An installed store carries the original WAVs and no derivative manifest, so the Router
## is configured from the trusted source list alone and verifies each WAV itself.
func _configure_installed_sounds() -> void:
	var trusted: Variant = JSON.parse_string(FileAccess.get_file_as_string(trusted_sources_path))
	if not trusted is Dictionary or not trusted.get("entries") is Array:
		_issues.append("Weapon audio missing: the trusted source list is unreadable")
		push_warning(_issues[0])
		return
	for row: Dictionary in trusted.entries:
		var name: String = str(row.get("source_path", "")).get_file().get_basename()
		var mapping := {"source_path": row.get("source_path", ""), "expected_sha256": row.get("source_sha256", ""), "provenance_status": "verified_private", "source_confirmed": true}
		_router.configure_weapon(name, {"primary": mapping})
		var inspected: Dictionary = _router.inspect_event(name, "primary")
		if bool(inspected.get("playback_available", false)):
			_ready_sounds[name] = true
		else:
			_issues.append(name + ": " + str(inspected.reason))


## Plays the new gun's equip and stops nothing but the equip before it: the original's
## switch plays EV_CHANGETO_SOUND on CHAN_AUTO (cg_event.c:1183-1208) and stops no sound,
## so the last shot or reload rings out. Loops are not touched: the presenter stops the
## held fuse.
func select_weapon(weapon_id: String) -> Dictionary:
	if not _families.has(weapon_id):
		return {"accepted": false, "reason": "unsupported_weapon"}
	if _selected == weapon_id:
		return {"accepted": true, "reason": "already_selected"}
	_selected = weapon_id
	return _play("equip")

## The gun goes to another consumer that plays the switch's equip: this one's equip and
## loops stop, so the switch is heard as one raise; one-shots ring out and diagnostics stay.
## `_selected` is cleared, so coming back to the same weapon plays its equip, as the
## original raises EV_CHANGETO_SOUND at the end of every change (bg_pmove.c:2169).
func leave_weapon() -> void:
	_selected = ""
	stop_equip()
	_loop_set.stop_all()

func stop_equip() -> void:
	_router.stop_channel("equip")

func present_event(event: Dictionary) -> Dictionary:
	var kind := str(event.get("kind", ""))
	if kind == "shot":
		return _play("primary") # Remington alternate shares the source shot family.
	if kind == "reload_inserted" and str(event.get("phase", "")) != "insert":
		return {"accepted": false, "reason": "silent_final_transfer"}
	if kind in ["reload_started", "reload_inserted", "dry_fire"]:
		return _play(kind)
	return {"accepted": false, "reason": "non_applicable"}

## Every sound and loop stops and the diagnostics clear.
func reset_audio() -> void:
	_router.stop_all()
	_loop_set.stop_all()
	_last = {}
	_dispatched = 0

func present_source_sound(source_path: String, channel: String = "weapon") -> Dictionary:
	# Exceptional source events still resolve only verified inventory members.
	var name := source_path.get_file().get_basename()
	if not _ready_sounds.has(name):
		return {"accepted": false, "reason": "missing_sound"}
	_last = _router.dispatch_event(name, "primary", true, channel)
	_last["sound"] = name
	if bool(_last.get("player_attached", false)):
		_dispatched += 1
	return _last.duplicate(true)

func inspect_source_sound(source_path: String) -> Dictionary:
	# Read-only verified stream access for spatial impact presentation.
	if not source_path.begins_with("sound/weapons/") or source_path.get_base_dir() != "sound/weapons":
		return {"playback_available": false, "reason": "unsupported_source_path"}
	var name := source_path.get_file().get_basename()
	if not _ready_sounds.has(name) or source_path.get_extension() != "wav":
		return {"playback_available": false, "reason": "missing_sound"}
	return _router.inspect_event(name, "primary")

## With `follow`, a positional voice carried by that node on the original's distance
## curve (cg_ents.c:528-538: a missile's loop sounds at the missile); without, unpositioned.
func start_source_loop(source_path: String, channel: String, follow: Node3D = null) -> bool:
	var name := source_path.get_file().get_basename()
	if not _ready_sounds.has(name):
		return false
	var result: Dictionary = _router.inspect_event(name, "primary")
	if not bool(result.get("playback_available", false)):
		return false
	stop_source_loop(channel)
	var stream: AudioStream = StreamLoop.looping_copy(result.stream as AudioStream)
	var player: Node
	if follow != null and is_instance_valid(follow):
		var spatial := AudioStreamPlayer3D.new()
		spatial.name = "SourceLoop"
		spatial.stream = stream
		spatial.volume_db = -6.0
		SourceAttenuation.prepare(spatial)
		follow.add_child(spatial)
		var listener: Variant = SourceAttenuation.listener_of(spatial)
		if listener != null:
			SourceAttenuation.update(spatial, listener as Vector3)
		player = spatial
	else:
		var flat := AudioStreamPlayer.new()
		flat.stream = stream
		flat.volume_db = -6.0
		add_child(flat)
		player = flat
	_loop_set.play(channel, player)
	return true

func is_source_looping(channel: String) -> bool:
	return _loop_set.is_live(channel)


func stop_source_loop(channel: String) -> void:
	_loop_set.stop(channel)


## The request is also kept as meta "paused": a 3D player with no live playback (no
## listener, as headless) reports stream_paused false whatever it was told.
func set_loops_paused(paused: bool) -> void:
	for player: Variant in _loops.values():
		if is_instance_valid(player):
			(player as Node).set("stream_paused", paused)
			(player as Node).set_meta("paused", paused)


func _process(_delta: float) -> void:
	if _loops.is_empty():
		return
	var spatial: Array = []
	for player: Variant in _loops.values():
		if is_instance_valid(player) and player is AudioStreamPlayer3D:
			spatial.append(player)
	if not spatial.is_empty():
		SourceAttenuation.update_all(self, spatial)

func get_diagnostics() -> Dictionary:
	return {"weapon": _selected, "dispatched": _dispatched, "active_players": _router.active_players(), "active_loops": _loops.size(), "last": _last.duplicate(true), "issues": _issues.duplicate(), "ready_sounds": _ready_sounds.size()}

func _play(event: String) -> Dictionary:
	if not _families.has(_selected) or not _families[_selected].has(event):
		return {"accepted": false, "reason": "non_applicable"}
	var variants: Array = _families[_selected][event]
	var name: String = variants[_random.randi_range(0, variants.size() - 1)]
	if not _ready_sounds.has(name):
		_last = {"accepted": false, "reason": "missing_sound", "sound": name}
		push_warning("Weapon audio unavailable: " + name)
		return _last.duplicate()
	_last = _router.dispatch_event(name, "primary", true, "equip" if event == "equip" else "weapon")
	_last["event"] = event
	_last["sound"] = name
	if bool(_last.get("player_attached", false)):
		_dispatched += 1
	return _last.duplicate(true)

## Built afresh, so this node's copy is its own.
func _load_arsenal_families() -> void:
	_families.merge(SoundFamilies.build(), true)
