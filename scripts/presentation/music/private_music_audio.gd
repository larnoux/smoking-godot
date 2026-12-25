# SPDX-License-Identifier: GPL-2.0-or-later
# Private presentation adapter for converted restricted Smokin' Guns music tracks.
# Development plays the derivative OGG assets of the documented private lane; installed
# content plays the original WAV members through the content resolver.
extends Node
class_name PrivateMusicAudio

const ContentServices = preload("res://scripts/adapters/content/content_services.gd")
const VerifiedWav = preload("res://scripts/presentation/audio/verified_wav.gd")

const DERIVATIVE_ROOT := "res://assets/_restricted_derivatives/music_audio/"
## Installed content has no derivative lane: `<name>.ogg` is sg_pak0's `music/<name>.wav`,
## which the converter encodes with no gain, rate or channel option. Callers always name
## `.ogg`; only the loader knows the difference.
const INSTALLED_ROOT := "res://assets/_restricted_upstream/sg_pak0/music/"
const INSTALLED_KIND := "sound_wav"

const VOLUME_DB_MENU := -9.0
const VOLUME_DB_MATCH := -10.0
const MATCH_TRACKS: Array[String] = ["track01.ogg", "track02.ogg", "track03.ogg", "track04.ogg", "track05.ogg"]
## Duel stings play once before a match track takes over.
const INTRO_COUNT: int = 5
## Hand-pinned worlds; every other world is assigned from its id, so a map always opens the
## same way.
const PINNED_TRACKS: Dictionary = {
	"western": "track05.ogg",
	"covered": "track01.ogg",
	"open": "track02.ogg",
	"dm_canyon": "track04.ogg",
}
const PINNED_INTROS: Dictionary = {
	"covered": 1,
	"open": 2,
	"dm_canyon": 3,
	"western": 4,
}

var _player: AudioStreamPlayer
var _loop_enabled := false
var _loaded_streams: Dictionary = {}
var _next_track := ""
var _base_volume_db := VOLUME_DB_MATCH
var _volume_offset_db := 0.0


func _ready() -> void:
	_player = AudioStreamPlayer.new()
	_player.name = "MusicPlayer"
	add_child(_player)
	_player.finished.connect(_on_music_finished)


func stop() -> void:
	_next_track = ""
	_loop_enabled = false
	if is_instance_valid(_player):
		_player.stop()


func play_menu() -> void:
	play_track("menu.ogg", VOLUME_DB_MENU, true)


func play_credit() -> void:
	play_track("credit.ogg", VOLUME_DB_MENU, true)


func play_duel_start(index := 1) -> void:
	var safe_index := clampi(int(index), 1, 5)
	play_track("duel_start%d.ogg" % safe_index, VOLUME_DB_MATCH, false)


func play_fixture_match(fixture: String, intro_index: int = 1) -> void:
	_next_track = _fixture_track(fixture)
	play_duel_start(intro_index)
	if ContentServices.mode() == ContentServices.MODE_INSTALLED:
		# Decoding a WAV of up to 5 MB takes tens of milliseconds: done as the sting starts, not
		# on the frame it ends mid-match. A development OGG is cheap and is not preloaded.
		_stream_for(_next_track)


func set_volume_offset(volume_db: float) -> void:
	_volume_offset_db = volume_db
	if is_instance_valid(_player):
		_player.volume_db = _base_volume_db + _volume_offset_db


func play_track(track_name: String, volume_db := -10.0, loop := true) -> Dictionary:
	var result := {"played": false, "path": "", "track": track_name}
	if not _is_ogg_file(track_name):
		result["reason"] = "invalid_track_name"
		return result
	var stream := _stream_for(track_name)
	if stream == null:
		result["reason"] = "stream_missing"
		return result
	result["played"] = true
	result["reason"] = "ok"
	if not is_instance_valid(_player):
		return result
	_player.stop()
	_base_volume_db = volume_db
	_player.volume_db = _base_volume_db + _volume_offset_db
	_player.stream = stream
	_loop_enabled = loop
	_player.play()
	result["loop_enabled"] = _loop_enabled
	return result


func _on_music_finished() -> void:
	if not _next_track.is_empty():
		var next_track := _next_track
		_next_track = ""
		play_track(next_track, VOLUME_DB_MATCH, true)
		return
	if not _loop_enabled or not is_instance_valid(_player):
		return
	_player.play()


## A stable choice from the id for an unpinned world, so no map is silent for want of a row.
static func track_for_fixture(fixture: String) -> String:
	var key: String = str(fixture).to_lower()
	if PINNED_TRACKS.has(key):
		return str(PINNED_TRACKS[key])
	if key.is_empty():
		return MATCH_TRACKS[MATCH_TRACKS.size() - 1]
	return MATCH_TRACKS[absi(key.hash()) % MATCH_TRACKS.size()]


## 1 to `INTRO_COUNT`, by the same rule as the track.
static func intro_index_for(fixture: String) -> int:
	var key: String = str(fixture).to_lower()
	if PINNED_INTROS.has(key):
		return int(PINNED_INTROS[key])
	if key.is_empty():
		return INTRO_COUNT
	return 1 + absi((key + "|intro").hash()) % INTRO_COUNT


func _fixture_track(fixture: String) -> String:
	return track_for_fixture(fixture)


func _stream_for(track_name: String) -> AudioStream:
	var safe_track := track_name.strip_edges()
	if not _is_ogg_file(safe_track):
		return null
	if _loaded_streams.has(safe_track):
		return _loaded_streams[safe_track] as AudioStream
	var stream: AudioStream
	if ContentServices.mode() == ContentServices.MODE_INSTALLED:
		stream = _installed_stream(safe_track)
	else:
		var absolute_path := DERIVATIVE_ROOT + safe_track
		if not FileAccess.file_exists(absolute_path):
			return null
		stream = AudioStreamOggVorbis.load_from_file(absolute_path)
	if stream == null:
		return null
	_loaded_streams[safe_track] = stream
	return stream


## Not made to loop: like the OGG stream, it ends and `_on_music_finished` replays it or moves on.
func _installed_stream(track_name: String) -> AudioStream:
	var bytes := VerifiedWav.read_legacy(INSTALLED_ROOT + track_name.get_basename() + ".wav", INSTALLED_KIND)
	if bytes.is_empty():
		return null
	var wav := VerifiedWav.decode(bytes, VerifiedWav.DECODER_ENGINE)
	if wav == null or wav.data.is_empty():
		return null
	return wav


static func _is_ogg_file(path: String) -> bool:
	return not path.is_empty() and path.ends_with(".ogg") and not path.contains("..") and not path.contains(":") and not path.begins_with("/")
