# SPDX-License-Identifier: GPL-2.0-or-later
extends Node
## The content pack supplies original sound paths. Choose clicks by screen family and
## play focus sounds only when the pack requests them.

const ContentAliases = preload("res://scripts/domain/content/content_aliases.gd")
const ContentServices = preload("res://scripts/adapters/content/content_services.gd")
const VerifiedWav = preload("res://scripts/presentation/audio/verified_wav.gd")

const SOURCE_KIND := VerifiedWav.SOURCE_KIND

## Two quick clicks overlap instead of cutting each other; the sounds are 86-324 ms.
const VOICES := 3
## Menu clicks sit under the music, which plays at -9 dB.
const VOLUME_DB := -8.0

var _players: Array[AudioStreamPlayer] = []
var _next_voice := 0
var _streams: Dictionary = {}
## `{"root": prefix, "default": path, "focus": path, "screens": {screen_id: path}}`. `root`
## is optional and every path may instead be absolute.
var _pack: Dictionary = {}
## Reported rather than pushed, so a demo can say "no menu sounds" once, not per click.
var missing: Array[String] = []


func _ready() -> void:
	name = "MenuAudio"
	for index: int in VOICES:
		var player := AudioStreamPlayer.new()
		player.name = "MenuVoice%d" % index
		player.volume_db = VOLUME_DB
		add_child(player)
		_players.append(player)


## So closing the menus does not leave a click ringing over whatever comes next.
func stop() -> void:
	for player: AudioStreamPlayer in _players:
		if player.playing:
			player.stop()


func _exit_tree() -> void:
	stop()


## `pack` may be empty, which is the shippable default: no menu sound at all.
func configure(pack: Dictionary) -> void:
	_pack = pack.duplicate(true)
	_streams.clear()
	missing.clear()


## Whether at least one sound in the pack actually loaded.
func available() -> bool:
	for key: String in ["default", "focus"]:
		if _stream_for(str(_pack.get(key, ""))) != null:
			return true
	for id: Variant in (_pack.get("screens", {}) as Dictionary):
		if _stream_for(str((_pack["screens"] as Dictionary)[id])) != null:
			return true
	return false


func play_click(screen_id: String) -> void:
	var screens: Dictionary = _pack.get("screens", {})
	var path := str(screens.get(screen_id, _pack.get("default", "")))
	_play(path)


func play_focus() -> void:
	_play(str(_pack.get("focus", "")))


func click_path(screen_id: String) -> String:
	var screens: Dictionary = _pack.get("screens", {})
	return str(screens.get(screen_id, _pack.get("default", "")))


func _play(path: String) -> void:
	var stream := _stream_for(path)
	if stream == null or _players.is_empty():
		return
	# Round-robin rather than "first idle": a click is always heard, even if it cuts the oldest.
	var player := _players[_next_voice]
	_next_voice = (_next_voice + 1) % _players.size()
	player.stream = stream
	player.play()


## Cached per path, the null included, so a missing file is looked for once. A missing sound
## is not an error and prints nothing.
func _stream_for(path: String) -> AudioStream:
	if path.is_empty():
		return null
	if _streams.has(path):
		return _streams[path] as AudioStream
	var resolved := _resolve(path, str(_pack.get("root", "")))
	var stream: AudioStream = null
	if resolved.is_empty() or not _sound_exists(resolved):
		if not missing.has(path):
			missing.append(path)
	else:
		stream = _read_sound(resolved)
		if stream == null and not missing.has(path):
			missing.append(path)
	_streams[path] = stream
	return stream


## A path of the original's data, served by the content resolver; other paths are read as is.
static func _is_lane_path(resolved: String) -> bool:
	var alias: Dictionary = ContentAliases.asset_id_for_legacy_path(resolved)
	return bool(alias["ok"]) or alias["reason"] != ContentAliases.NO_LANE


static func _sound_exists(resolved: String) -> bool:
	if _is_lane_path(resolved):
		return ContentServices.resolver().has_legacy_path(resolved, SOURCE_KIND)
	return FileAccess.file_exists(resolved)


static func _read_sound(resolved: String) -> AudioStreamWAV:
	if not _is_lane_path(resolved):
		return AudioStreamWAV.load_from_file(resolved)
	var bytes := VerifiedWav.read_legacy(resolved, SOURCE_KIND)
	if bytes.is_empty():
		return null
	return VerifiedWav.decode(bytes, VerifiedWav.DECODER_ENGINE)


## A relative path resolves under the pack's root; `res://` is taken as given. Rejects the
## traversal shapes `private_music_audio.gd` rejects, so a pack cannot leave its lane.
static func _resolve(path: String, root: String = "") -> String:
	var trimmed := path.strip_edges()
	if trimmed.is_empty() or trimmed.contains("..") or not trimmed.ends_with(".wav"):
		return ""
	if trimmed.begins_with("res://"):
		return trimmed
	if trimmed.begins_with("/") or trimmed.contains(":"):
		return ""
	# The root comes from the pack: this module ships, and the original's sounds may not.
	return trimmed if root.is_empty() else root.path_join(trimmed)
