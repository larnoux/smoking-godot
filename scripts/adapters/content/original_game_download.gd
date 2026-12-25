# SPDX-License-Identifier: GPL-2.0-or-later
extends Node
## Stream size-checked game archives into staging and rename only when complete.
## Never follow links or recursively delete. Clean up only paths this run created.

## So that the run's inner class can reach the static rules below.
const Self := preload("res://scripts/adapters/content/original_game_download.gd")
const Rules := preload("res://scripts/adapters/content/archive_member_rules.gd")
const Url := preload("res://scripts/adapters/content/download_url.gd")
const TarFields := preload("res://scripts/adapters/content/tar_fields.gd")

const PHASE_DOWNLOAD := "download"
## Reading the archive's listing before anything is written (for a tar.gz, a full pass over it).
const PHASE_SCAN := "scan"
const PHASE_UNPACK := "unpack"

const STATUS_OK := "ok"
const STATUS_FAILED := "failed"
const STATUS_CANCELLED := "cancelled"

## When each reason is given: the design document's table.
const REASON_SOURCE_UNSET := "download_source_unset"
const REASON_FOLDER_UNSAFE := "download_folder_unsafe"
const REASON_CONNECT_FAILED := "download_connect_failed"
const REASON_HTTP_STATUS := "download_http_status"
const REASON_INCOMPLETE := "download_incomplete"
const REASON_TOO_LARGE := "download_too_large"
const REASON_DISK_FAILED := "download_disk_failed"
const REASON_NOT_ARCHIVE := "download_not_archive"
const REASON_LACKS_GAME := "download_archive_lacks_game"
const REASON_MEMBER_REJECTED := "download_member_rejected"
const REASON_CANCELLED := "cancelled"

const GAME_DIRECTORIES := Rules.GAME_DIRECTORIES
const MARKER_NAME := "unpack-complete.json"
const MARKER_SCHEMA := "sg.original_download/1"
const DOWNLOAD_SUFFIX := ".download"
const STAGING_SUFFIX := ".unpacking"

const MEMBER_CAP_BYTES := 1073741824
const TOTAL_CAP_BYTES := 2147483648
const DOWNLOAD_CAP_BYTES := 3221225472
const RATIO_CAP := 200
const RATIO_FREE_BYTES := 1048576
const DIRECTORY_CAP_BYTES := 16777216
## A tar.gz's decompressed stream. The real source expands about 1.05 times and has 156 entries.
const STREAM_CAP_BYTES := 3221225472
const STREAM_RATIO_CAP := 20
const STREAM_RATIO_FREE_BYTES := 268435456
const ENTRY_COUNT_CAP := 65536
## Held in memory whole.
const LONG_NAME_CAP_BYTES := 65536
const PAX_CAP_BYTES := 1048576
const TAR_BLOCK := 512
const GZIP_MAGIC: Array[int] = [0x1f, 0x8b]
const ZIP_MAGIC: Array[int] = [0x50, 0x4b]
const MAX_REDIRECTS := 8
const STALL_MSEC := 30000
const CHUNK_BYTES := 262144
const IDLE_MSEC := 2
const USER_AGENT := "SmokinGunsGodot-ContentSetup/1"
## `StreamPeerGZIP` in deflate mode reads a zlib stream, and a zip member holds only the raw
## deflate data that follows this header (32 KiB window, no dictionary).
const ZLIB_HEADER: Array[int] = [0x78, 0x9C]
## Fed after a member's data so zlib hands out what it holds; fewer than the four checksum bytes,
## so they can never complete (and fail) it.
const FLUSH_BYTES := 3

const SIG_LOCAL := 0x04034b50
const SIG_CENTRAL := 0x02014b50
const SIG_END := 0x06054b50
const SIG_END64 := 0x06064b50
const SIG_LOCATOR64 := 0x07064b50
const METHOD_STORED := 0
const METHOD_DEFLATE := 8

## These settings are read when a run starts; tests lower them, the game keeps the defaults.
## A stall is no byte and no change of connection state.
var stall_timeout_msec: int = STALL_MSEC
## After each unpacked or scanned chunk, so a test can cancel midway.
var unpack_pause_msec: int = 0
var member_cap_bytes: int = MEMBER_CAP_BYTES
var total_cap_bytes: int = TOTAL_CAP_BYTES
var stream_cap_bytes: int = STREAM_CAP_BYTES
var stream_ratio_cap: int = STREAM_RATIO_CAP
var stream_ratio_free_bytes: int = STREAM_RATIO_FREE_BYTES
var entry_count_cap: int = ENTRY_COUNT_CAP

var _run: Run = null
var _outcome: Dictionary = {}
var _last_progress: Dictionary = {"phase": PHASE_DOWNLOAD, "done": 0, "total": -1}


## A separate object so that `_notification` can still stop the thread while the node is being
## freed. What the thread shares with the main thread is accessed under the mutex.
class Run extends RefCounted:
	var url := ""
	var folder := ""
	var parent := ""
	var leaf := ""
	var download_path := ""
	var staging := ""
	var stall_msec := STALL_MSEC
	var pause_msec := 0
	var limits := {"member": MEMBER_CAP_BYTES, "total": TOTAL_CAP_BYTES, "stream": STREAM_CAP_BYTES,
		"ratio": STREAM_RATIO_CAP, "free": STREAM_RATIO_FREE_BYTES, "count": ENTRY_COUNT_CAP}
	var _thread: Thread = null
	var _mutex := Mutex.new()
	var _cancel := false
	var _finished := false
	var _outcome: Dictionary = {}
	var _phase := PHASE_DOWNLOAD
	var _done := 0
	var _total := -1


	func begin() -> bool:
		_thread = Thread.new()
		return _thread.start(work) == OK


	func request_cancel() -> void:
		_mutex.lock()
		_cancel = true
		_mutex.unlock()


	func cancelled() -> bool:
		_mutex.lock()
		var value := _cancel
		_mutex.unlock()
		return value


	func finished() -> bool:
		_mutex.lock()
		var value := _finished
		_mutex.unlock()
		return value


	func progress() -> Dictionary:
		_mutex.lock()
		var value := {"phase": _phase, "done": _done, "total": _total}
		_mutex.unlock()
		return value


	func outcome() -> Dictionary:
		_mutex.lock()
		var value := _outcome.duplicate()
		_mutex.unlock()
		return value


	## The thread's own clean-up runs before it ends.
	func shutdown() -> void:
		request_cancel()
		join()


	func join() -> void:
		if _thread != null and _thread.is_started():
			_thread.wait_to_finish()
		_thread = null


	func _set_progress(phase: String, done: int, total: int) -> void:
		_mutex.lock()
		_phase = phase
		_done = done
		_total = total
		_mutex.unlock()


	## The download and the staging folder are removed whatever happened, before the outcome is
	## made visible.
	func work() -> void:
		var result := _download()
		var files: Array = []
		if result["reason"].is_empty():
			result = _unpack(files)
		if result["reason"].is_empty():
			result = _publish(files)
		var problems := PackedStringArray()
		var removed_zip := _remove_file(download_path)
		if not removed_zip.is_empty():
			problems.append(removed_zip)
		var removed_staging := Self.remove_staging(staging, parent)
		if not removed_staging.is_empty():
			problems.append(removed_staging)
		var reason := String(result["reason"])
		var detail := String(result["detail"])
		if not problems.is_empty():
			var left := "not removed: " + "; ".join(problems)
			detail = left if detail.is_empty() else detail + " (" + left + ")"
		var status := STATUS_OK
		if reason == REASON_CANCELLED:
			status = STATUS_CANCELLED
		elif not reason.is_empty():
			status = STATUS_FAILED
		var ending := {"status": status, "reason": reason, "detail": detail, "folder": folder if status == STATUS_OK else ""}
		_mutex.lock()
		_outcome = ending
		_finished = true
		_mutex.unlock()


	func _download() -> Dictionary:
		_set_progress(PHASE_DOWNLOAD, 0, -1)
		var file := FileAccess.open(download_path, FileAccess.WRITE)
		if file == null:
			return _fail(REASON_DISK_FAILED, "cannot write '%s' (error %d)" % [download_path, FileAccess.get_open_error()])
		var result := _fetch(file)
		file.close()
		return result


	func _fetch(file: FileAccess) -> Dictionary:
		var target := url
		for hop in MAX_REDIRECTS + 1:
			var parsed := Url.parse_url(target)
			if not parsed["ok"]:
				return _fail(REASON_HTTP_STATUS if hop > 0 else REASON_SOURCE_UNSET, String(parsed["detail"]))
			var client := HTTPClient.new()
			client.read_chunk_size = CHUNK_BYTES
			var tls: TLSOptions = TLSOptions.client() if parsed["scheme"] == "https" else null
			var connected := _connect(client, parsed, tls)
			if not connected["reason"].is_empty():
				client.close()
				return connected
			var answered := _ask(client, parsed)
			if not answered["reason"].is_empty():
				client.close()
				return answered
			var code := client.get_response_code()
			if code in [301, 302, 303, 307, 308]:
				var location := _header(client.get_response_headers(), "location")
				client.close()
				if location.is_empty():
					return _fail(REASON_HTTP_STATUS, "%d redirect without a Location" % code)
				target = Url.resolve_location(target, location)
				continue
			if code != 200:
				client.close()
				return _fail(REASON_HTTP_STATUS, "%d from %s" % [code, parsed["host"]])
			var result := _receive(client, file)
			client.close()
			return result
		return _fail(REASON_HTTP_STATUS, "more than %d redirects" % MAX_REDIRECTS)


	func _connect(client: HTTPClient, parsed: Dictionary, tls: TLSOptions) -> Dictionary:
		var host := String(parsed["host"])
		var error := client.connect_to_host(host, int(parsed["port"]), tls)
		if error != OK:
			return _fail(REASON_CONNECT_FAILED, "cannot connect to %s (error %d)" % [host, error])
		var status := client.get_status()
		var since := Time.get_ticks_msec()
		while status in [HTTPClient.STATUS_RESOLVING, HTTPClient.STATUS_CONNECTING]:
			if cancelled():
				return _fail(REASON_CANCELLED, "")
			client.poll()
			var now_status := client.get_status()
			if now_status != status:
				status = now_status
				since = Time.get_ticks_msec()
			elif Time.get_ticks_msec() - since > stall_msec:
				return _fail(REASON_CONNECT_FAILED, "%s did not answer within %d s" % [host, stall_msec / 1000])
			else:
				OS.delay_msec(IDLE_MSEC)
		if status != HTTPClient.STATUS_CONNECTED:
			return _fail(REASON_CONNECT_FAILED, "cannot connect to %s (%s)" % [host, _status_name(status)])
		return _fail("", "")


	func _ask(client: HTTPClient, parsed: Dictionary) -> Dictionary:
		var headers := PackedStringArray(["User-Agent: " + USER_AGENT, "Accept: */*"])
		var error := client.request(HTTPClient.METHOD_GET, String(parsed["path"]), headers)
		if error != OK:
			return _fail(REASON_CONNECT_FAILED, "the request to %s could not be sent (error %d)" % [parsed["host"], error])
		var since := Time.get_ticks_msec()
		var status := client.get_status()
		while status == HTTPClient.STATUS_REQUESTING:
			if cancelled():
				return _fail(REASON_CANCELLED, "")
			client.poll()
			status = client.get_status()
			if status == HTTPClient.STATUS_REQUESTING:
				if Time.get_ticks_msec() - since > stall_msec:
					return _fail(REASON_CONNECT_FAILED, "%s did not answer within %d s" % [parsed["host"], stall_msec / 1000])
				OS.delay_msec(IDLE_MSEC)
		if status != HTTPClient.STATUS_BODY and status != HTTPClient.STATUS_CONNECTED:
			return _fail(REASON_CONNECT_FAILED, "%s gave no answer (%s)" % [parsed["host"], _status_name(status)])
		if not client.has_response():
			return _fail(REASON_CONNECT_FAILED, "%s gave no answer" % parsed["host"])
		return _fail("", "")


	func _receive(client: HTTPClient, file: FileAccess) -> Dictionary:
		var announced := client.get_response_body_length()
		if announced > DOWNLOAD_CAP_BYTES:
			return _fail(REASON_TOO_LARGE, "the server announced %d bytes; the limit is %d" % [announced, DOWNLOAD_CAP_BYTES])
		var received := 0
		_set_progress(PHASE_DOWNLOAD, 0, announced)
		var since := Time.get_ticks_msec()
		while client.get_status() == HTTPClient.STATUS_BODY:
			if cancelled():
				return _fail(REASON_CANCELLED, "")
			client.poll()
			if client.get_status() != HTTPClient.STATUS_BODY:
				break
			var chunk := client.read_response_body_chunk()
			if chunk.is_empty():
				if Time.get_ticks_msec() - since > stall_msec:
					return _fail(REASON_INCOMPLETE, "no data for %d s after %d bytes" % [stall_msec / 1000, received])
				OS.delay_msec(IDLE_MSEC)
				continue
			since = Time.get_ticks_msec()
			received += chunk.size()
			if received > DOWNLOAD_CAP_BYTES or (announced >= 0 and received > announced):
				return _fail(REASON_TOO_LARGE, "more than %d bytes arrived" % (announced if announced >= 0 else DOWNLOAD_CAP_BYTES))
			if not file.store_buffer(chunk):
				return _fail(REASON_DISK_FAILED, "writing '%s' failed after %d bytes (error %d)" % [download_path, received, file.get_error()])
			_set_progress(PHASE_DOWNLOAD, received, announced)
		var status := client.get_status()
		if announced >= 0 and received < announced:
			return _fail(REASON_INCOMPLETE, "%d of %d bytes arrived (%s)" % [received, announced, _status_name(status)])
		if status != HTTPClient.STATUS_CONNECTED and status != HTTPClient.STATUS_DISCONNECTED:
			return _fail(REASON_INCOMPLETE, "the connection broke after %d bytes (%s)" % [received, _status_name(status)])
		file.flush()
		if file.get_error() != OK:
			return _fail(REASON_DISK_FAILED, "writing '%s' failed (error %d)" % [download_path, file.get_error()])
		return _fail("", "")


	func _unpack(files: Array) -> Dictionary:
		if cancelled():
			return _fail(REASON_CANCELLED, "")
		var probe := FileAccess.open(download_path, FileAccess.READ)
		if probe == null:
			return _fail(REASON_DISK_FAILED, "cannot read back '%s' (error %d)" % [download_path, FileAccess.get_open_error()])
		var head := probe.get_buffer(2)
		probe.close()
		if head == PackedByteArray(GZIP_MAGIC):
			return _unpack_tar(files)
		if head == PackedByteArray(ZIP_MAGIC):
			return _unpack_zip(files)
		return _fail(REASON_NOT_ARCHIVE, "the download is neither a zip nor a gzip-compressed tar (it begins %s)" % head.hex_encode())


	func _make_staging() -> Dictionary:
		if DirAccess.make_dir_absolute(staging) != OK:
			return _fail(REASON_DISK_FAILED, "cannot create '%s'" % staging)
		for game_directory in GAME_DIRECTORIES:
			if DirAccess.make_dir_absolute(staging.path_join(game_directory)) != OK:
				return _fail(REASON_DISK_FAILED, "cannot create '%s'" % staging.path_join(game_directory))
		return _fail("", "")


	func _unpack_zip(files: Array) -> Dictionary:
		var zip := FileAccess.open(download_path, FileAccess.READ)
		if zip == null:
			return _fail(REASON_DISK_FAILED, "cannot read back '%s' (error %d)" % [download_path, FileAccess.get_open_error()])
		var result := _unpack_zip_from(zip, files)
		zip.close()
		return result


	func _unpack_zip_from(zip: FileAccess, files: Array) -> Dictionary:
		_set_progress(PHASE_SCAN, 0, zip.get_length())
		var directory := Self.read_directory(zip)
		if not directory["reason"].is_empty():
			return directory
		var entries: Array = directory["entries"]
		if entries.size() > int(limits["count"]):
			return _fail(REASON_MEMBER_REJECTED, "the zip holds %d entries; the limit is %d" % [entries.size(), int(limits["count"])])
		_set_progress(PHASE_SCAN, zip.get_length(), zip.get_length())
		var selection := Rules.select(entries, limits)
		if not selection["reason"].is_empty():
			return selection
		for entry: Dictionary in selection["selected"]:
			var name := String(entry["name"])
			if int(entry["flags"]) & 1:
				return _fail(REASON_MEMBER_REJECTED, "'%s' is encrypted" % name)
			var method := int(entry["method"])
			if method != METHOD_STORED and method != METHOD_DEFLATE:
				return _fail(REASON_MEMBER_REJECTED, "'%s' uses compression method %d" % [name, method])
			var size := int(entry["size"])
			var packed := int(entry["packed"])
			if size > RATIO_FREE_BYTES and size > packed * RATIO_CAP:
				return _fail(REASON_MEMBER_REJECTED, "'%s' expands %d bytes from %d; the limit is %d times" % [name, size, packed, RATIO_CAP])
		var made := _make_staging()
		if not made["reason"].is_empty():
			return made
		var total := int(selection["total"])
		_set_progress(PHASE_UNPACK, 0, total)
		var written := [0]
		for entry: Dictionary in selection["selected"]:
			var result := _extract(zip, entry, int(directory["data_end"]), written, total)
			if not result["reason"].is_empty():
				return result
			files.append({"path": entry["target"], "size": int(entry["size"])})
		return _fail("", "")


	## Two passes, as a stream cannot seek and the game root is known only after the whole listing.
	func _unpack_tar(files: Array) -> Dictionary:
		var scan := Self.Tar.new()
		scan.count_cap = int(limits["count"])
		var listed := _gunzip(scan, true)
		if not listed["reason"].is_empty():
			return listed
		var selection := Rules.select(scan.entries, limits)
		if not selection["reason"].is_empty():
			return selection
		var made := _make_staging()
		if not made["reason"].is_empty():
			return made
		var total := int(selection["total"])
		var wanted := {}
		for entry: Dictionary in selection["selected"]:
			wanted[int(entry["ordinal"])] = {"path": staging.path_join(String(entry["target"])), "size": int(entry["size"]),
				"name": String(entry["name"])}
		var second := Self.Tar.new()
		second.count_cap = int(limits["count"])
		second.wanted = wanted
		second.on_written = func(done: int) -> void: _set_progress(PHASE_UNPACK, done, total)
		_set_progress(PHASE_UNPACK, 0, total)
		var unpacked := _gunzip(second, false)
		second.close_out()
		if not unpacked["reason"].is_empty():
			return unpacked
		if second.entries.size() != scan.entries.size() or second.found != wanted.size():
			return _fail(REASON_NOT_ARCHIVE, "the archive read differently the second time")
		for entry: Dictionary in selection["selected"]:
			files.append({"path": entry["target"], "size": int(entry["size"])})
		return _fail("", "")


	## A gzip member that ends is followed by another, by zero bytes, or by nothing; anything else
	## is not an archive. The tar decides whether the stream ended where it should.
	func _gunzip(tar: Tar, scanning: bool) -> Dictionary:
		var file := FileAccess.open(download_path, FileAccess.READ)
		if file == null:
			return _fail(REASON_DISK_FAILED, "cannot read back '%s' (error %d)" % [download_path, FileAccess.get_open_error()])
		var result := _gunzip_from(file, tar, scanning)
		file.close()
		if result["reason"].is_empty() and not tar.finish():
			result = _fail(tar.reason, tar.detail)
		return result


	func _gunzip_from(file: FileAccess, tar: Tar, scanning: bool) -> Dictionary:
		var length := file.get_length()
		var stream := StreamPeerGZIP.new()
		if stream.start_decompression(false, CHUNK_BYTES) != OK:
			return _fail(REASON_DISK_FAILED, "the decompressor could not start")
		var pending := PackedByteArray()
		var consumed := 0
		var expanded := 0
		if scanning:
			_set_progress(PHASE_SCAN, 0, length)
		while true:
			if cancelled():
				return _fail(REASON_CANCELLED, "")
			if pending.is_empty():
				pending = file.get_buffer(CHUNK_BYTES)
				if pending.is_empty():
					break
			var put: Array = stream.put_partial_data(pending)
			if int(put[0]) != OK:
				return _fail(REASON_NOT_ARCHIVE, "the gzip data is damaged after %d of %d bytes" % [consumed, length])
			var sent := int(put[1])
			if sent > 0:
				consumed += sent
				pending = pending.slice(sent)
			var drained := false
			while stream.get_available_bytes() > 0:
				var got: Array = stream.get_partial_data(stream.get_available_bytes())
				var bytes: PackedByteArray = got[1]
				if int(got[0]) != OK or bytes.is_empty():
					break
				drained = true
				expanded += bytes.size()
				if expanded > int(limits["stream"]):
					return _fail(REASON_MEMBER_REJECTED, "the archive expands to more than %d bytes" % int(limits["stream"]))
				if expanded > int(limits["free"]) and expanded > length * int(limits["ratio"]):
					return _fail(REASON_MEMBER_REJECTED, "the archive expands more than %d times its %d bytes" % [int(limits["ratio"]), length])
				if not tar.feed(bytes):
					return _fail(tar.reason, tar.detail)
			if sent == 0 and not drained:
				# The gzip member has ended: another member, zero padding, or garbage follows.
				if pending.size() < GZIP_MAGIC.size():
					pending.append_array(file.get_buffer(CHUNK_BYTES))
				if pending.size() >= GZIP_MAGIC.size() and pending[0] == GZIP_MAGIC[0] and pending[1] == GZIP_MAGIC[1]:
					stream = StreamPeerGZIP.new()
					if stream.start_decompression(false, CHUNK_BYTES) != OK:
						return _fail(REASON_DISK_FAILED, "the decompressor could not start")
					continue
				while not pending.is_empty():
					if pending.count(0) != pending.size():
						return _fail(REASON_NOT_ARCHIVE, "data that is not padding follows the end of the gzip stream (at byte %d)" % consumed)
					consumed += pending.size()
					pending = file.get_buffer(CHUNK_BYTES)
				break
			if scanning:
				_set_progress(PHASE_SCAN, consumed, length)
			if pause_msec > 0:
				OS.delay_msec(pause_msec)
		return _fail("", "")


	## `written[0]` counts the bytes of the whole unpack, for the progress.
	func _extract(zip: FileAccess, entry: Dictionary, data_end: int, written: Array, total: int) -> Dictionary:
		var name := String(entry["name"])
		var offset := int(entry["offset"])
		var packed := int(entry["packed"])
		var size := int(entry["size"])
		zip.seek(offset)
		var header := zip.get_buffer(30)
		if header.size() < 30 or header.decode_u32(0) != SIG_LOCAL:
			return _fail(REASON_NOT_ARCHIVE, "'%s' has no local header" % name)
		var start := offset + 30 + header.decode_u16(26) + header.decode_u16(28)
		if start + packed > data_end:
			return _fail(REASON_NOT_ARCHIVE, "the data of '%s' runs past the archive's data" % name)
		var path := staging.path_join(String(entry["target"]))
		var out := FileAccess.open(path, FileAccess.WRITE)
		if out == null:
			return _fail(REASON_DISK_FAILED, "cannot write '%s' (error %d)" % [path, FileAccess.get_open_error()])
		zip.seek(start)
		var result := _copy(zip, out, entry, written, total) if int(entry["method"]) == METHOD_STORED \
			else _inflate(zip, out, entry, written, total)
		if result["reason"].is_empty():
			out.flush()
			if out.get_error() != OK:
				result = _fail(REASON_DISK_FAILED, "writing '%s' failed (error %d)" % [path, out.get_error()])
		out.close()
		if result["reason"].is_empty():
			var check := FileAccess.open(path, FileAccess.READ)
			if check == null or check.get_length() != size:
				result = _fail(REASON_DISK_FAILED, "'%s' does not hold the %d bytes written" % [path, size])
			if check != null:
				check.close()
		return result


	func _copy(zip: FileAccess, out: FileAccess, entry: Dictionary, written: Array, total: int) -> Dictionary:
		var name := String(entry["name"])
		var remaining := int(entry["packed"])
		if remaining != int(entry["size"]):
			return _fail(REASON_NOT_ARCHIVE, "stored member '%s' gives two sizes" % name)
		while remaining > 0:
			if cancelled():
				return _fail(REASON_CANCELLED, "")
			var chunk := zip.get_buffer(mini(CHUNK_BYTES, remaining))
			if chunk.is_empty():
				return _fail(REASON_NOT_ARCHIVE, "'%s' is cut short" % name)
			remaining -= chunk.size()
			if not out.store_buffer(chunk):
				return _fail(REASON_DISK_FAILED, "writing '%s' failed (error %d)" % [name, out.get_error()])
			written[0] += chunk.size()
			_set_progress(PHASE_UNPACK, written[0], total)
			if pause_msec > 0:
				OS.delay_msec(pause_msec)
		return _fail("", "")


	func _inflate(zip: FileAccess, out: FileAccess, entry: Dictionary, written: Array, total: int) -> Dictionary:
		var name := String(entry["name"])
		var size := int(entry["size"])
		var remaining := int(entry["packed"])
		var stream := StreamPeerGZIP.new()
		if stream.start_decompression(true, CHUNK_BYTES) != OK:
			return _fail(REASON_DISK_FAILED, "the decompressor could not start")
		var produced := 0
		var pending := PackedByteArray(ZLIB_HEADER)
		var flushes := 0
		while true:
			if cancelled():
				return _fail(REASON_CANCELLED, "")
			if pending.is_empty():
				if remaining > 0:
					pending = zip.get_buffer(mini(CHUNK_BYTES, remaining))
					if pending.is_empty():
						return _fail(REASON_NOT_ARCHIVE, "'%s' is cut short" % name)
					remaining -= pending.size()
				elif produced < size and flushes < FLUSH_BYTES:
					pending = PackedByteArray([0])
					flushes += 1
				else:
					break
			var put: Array = stream.put_partial_data(pending)
			if int(put[0]) != OK:
				break
			var sent := int(put[1])
			if sent > 0:
				pending = pending.slice(sent)
			var drained := false
			while stream.get_available_bytes() > 0:
				var got: Array = stream.get_partial_data(stream.get_available_bytes())
				var bytes: PackedByteArray = got[1]
				if int(got[0]) != OK or bytes.is_empty():
					break
				drained = true
				produced += bytes.size()
				if produced > size:
					return _fail(REASON_NOT_ARCHIVE, "'%s' expands past the %d bytes the zip states" % [name, size])
				if not out.store_buffer(bytes):
					return _fail(REASON_DISK_FAILED, "writing '%s' failed (error %d)" % [name, out.get_error()])
				written[0] += bytes.size()
				_set_progress(PHASE_UNPACK, written[0], total)
				if pause_msec > 0:
					OS.delay_msec(pause_msec)
			if sent == 0 and not drained:
				# Nothing went in and nothing came out: the stream has ended (or is damaged).
				if remaining > 0 or produced >= size or flushes >= FLUSH_BYTES:
					break
				pending = PackedByteArray()
		if produced != size:
			return _fail(REASON_NOT_ARCHIVE, "'%s' expands to %d bytes; the zip states %d" % [name, produced, size])
		return _fail("", "")


	## The marker is written last, then the staging folder is renamed, so `folder` appears only
	## complete.
	func _publish(files: Array) -> Dictionary:
		if cancelled():
			return _fail(REASON_CANCELLED, "")
		var marker := FileAccess.open(staging.path_join(MARKER_NAME), FileAccess.WRITE)
		if marker == null:
			return _fail(REASON_DISK_FAILED, "cannot write the marker in '%s'" % staging)
		marker.store_string(JSON.stringify({"schema": MARKER_SCHEMA, "files": files}, "  ") + "\n")
		marker.close()
		if DirAccess.dir_exists_absolute(folder) or FileAccess.file_exists(folder):
			return _fail(REASON_FOLDER_UNSAFE, "'%s' appeared while the download ran" % folder)
		if cancelled():
			return _fail(REASON_CANCELLED, "")
		var error := DirAccess.rename_absolute(staging, folder)
		if error != OK:
			return _fail(REASON_DISK_FAILED, "cannot rename '%s' to '%s' (error %d)" % [staging, folder, error])
		return _fail("", "")


	func _fail(reason: String, detail: String) -> Dictionary:
		return {"reason": reason, "detail": detail}


	static func _header(headers: PackedStringArray, wanted: String) -> String:
		for line in headers:
			var colon := line.find(":")
			if colon > 0 and line.left(colon).strip_edges().to_lower() == wanted:
				return line.substr(colon + 1).strip_edges()
		return ""


	static func _status_name(status: int) -> String:
		match status:
			HTTPClient.STATUS_DISCONNECTED: return "disconnected"
			HTTPClient.STATUS_CANT_RESOLVE: return "the host name could not be resolved"
			HTTPClient.STATUS_CANT_CONNECT: return "the connection was refused"
			HTTPClient.STATUS_CONNECTION_ERROR: return "connection error"
			HTTPClient.STATUS_TLS_HANDSHAKE_ERROR: return "TLS handshake failed"
		return "status %d" % status


	## Only a regular file, never a link. "" when it is gone, else what is left and why.
	static func _remove_file(path: String) -> String:
		if not FileAccess.file_exists(path):
			return ""
		var holder := DirAccess.open(path.get_base_dir())
		if holder != null and holder.is_link(path.get_file()):
			return "'%s' is a link, left alone" % path
		var error := DirAccess.remove_absolute(path)
		if error != OK:
			return "'%s' (error %d)" % [path, error]
		return ""


## A tar stream read as it is gunzipped, `feed` after `feed`, then `finish`; a failure returns
## false with `reason` and `detail` set. A GNU long name or a pax block applies to the next header
## (`g` to every later one) and is not an entry itself.
class Tar extends RefCounted:
	enum {HEADER, DATA, META, PAD, END}

	## Entry ordinal -> `{"path", "size", "name"}`; empty in a listing pass, which writes nothing.
	var wanted := {}
	var on_written := Callable()
	var count_cap := ENTRY_COUNT_CAP
	var entries: Array[Dictionary] = []
	## Wanted entries met and written.
	var found := 0
	var written := 0
	var reason := ""
	var detail := ""
	var _state := HEADER
	var _block := PackedByteArray()
	var _meta := PackedByteArray()
	var _meta_kind := 0
	var _left := 0
	var _pad := 0
	var _headers := 0
	var _long_name := ""
	var _pax := {}
	var _global := {}
	var _out: FileAccess = null
	var _out_path := ""
	var _out_size := 0


	func feed(data: PackedByteArray) -> bool:
		var position := 0
		var size := data.size()
		while position < size:
			var take := 0
			match _state:
				HEADER:
					take = mini(TAR_BLOCK - _block.size(), size - position)
					_block.append_array(data.slice(position, position + take))
					position += take
					if _block.size() == TAR_BLOCK:
						var block := _block
						_block = PackedByteArray()
						if not _header(block):
							return false
				DATA:
					take = mini(_left, size - position)
					if _out != null:
						if not _out.store_buffer(data.slice(position, position + take)):
							return _fail(REASON_DISK_FAILED, "writing '%s' failed (error %d)" % [_out_path, _out.get_error()])
						written += take
						if on_written.is_valid():
							on_written.call(written)
					_left -= take
					position += take
					if _left == 0:
						if not close_out():
							return false
						_state = PAD if _pad > 0 else HEADER
				META:
					take = mini(_left, size - position)
					_meta.append_array(data.slice(position, position + take))
					_left -= take
					position += take
					if _left == 0:
						if not _apply_meta():
							return false
						_state = PAD if _pad > 0 else HEADER
				PAD:
					take = mini(_pad, size - position)
					_pad -= take
					position += take
					if _pad == 0:
						_state = HEADER
				END:
					var rest := data.slice(position)
					if rest.count(0) != rest.size():
						return _fail(REASON_NOT_ARCHIVE, "data follows the tar archive's end-of-archive block")
					position = size
		return true


	## False unless the stream ended after its end-of-archive block.
	func finish() -> bool:
		if not close_out():
			return false
		if _state != END:
			return _fail(REASON_NOT_ARCHIVE, "the tar archive is cut short (after %d entries, inside %s)" % [
				entries.size(), "a header" if _state == HEADER else "an entry's data"])
		return true


	## False when the file does not hold the bytes its header announced.
	func close_out() -> bool:
		if _out == null:
			return true
		_out.flush()
		var error := _out.get_error()
		_out.close()
		_out = null
		var length := -1
		var check := FileAccess.open(_out_path, FileAccess.READ)
		if check != null:
			length = check.get_length()
			check.close()
		if _left > 0:
			return _fail(REASON_NOT_ARCHIVE, "the data of '%s' is cut short" % _out_path.get_file())
		if error != OK or length != _out_size:
			return _fail(REASON_DISK_FAILED, "'%s' does not hold the %d bytes written" % [_out_path, _out_size])
		return true


	func _header(block: PackedByteArray) -> bool:
		if block.count(0) == TAR_BLOCK:
			if not _long_name.is_empty() or not _pax.is_empty():
				return _fail(REASON_NOT_ARCHIVE, "the tar archive ends between a long name and its entry")
			_state = END
			return true
		var stored := TarFields.tar_octal(block, 148, 8)
		var unsigned_sum := 0
		var signed_sum := 0
		for index in TAR_BLOCK:
			var byte := 32 if index >= 148 and index < 156 else block[index]
			unsigned_sum += byte
			signed_sum += byte - 256 if byte >= 128 else byte
		if stored < 0 or (stored != unsigned_sum and stored != signed_sum):
			return _fail(REASON_NOT_ARCHIVE, "the checksum of tar header %d does not match" % (_headers + 1))
		_headers += 1
		if _headers > count_cap:
			return _fail(REASON_MEMBER_REJECTED, "the archive holds more than %d entries; that is the limit" % count_cap)
		var type := block[156]
		var size := TarFields.tar_size(block, 124, 12)
		if size < 0:
			return _fail(REASON_NOT_ARCHIVE, "tar header %d has an unreadable size" % _headers)
		_pad = (TAR_BLOCK - size % TAR_BLOCK) % TAR_BLOCK
		# A GNU long name or long link name, or a pax record block: data that applies to the next header.
		if type == 76 or type == 75 or type == 120 or type == 103:
			var cap := LONG_NAME_CAP_BYTES if type == 76 or type == 75 else PAX_CAP_BYTES
			if size > cap:
				return _fail(REASON_NOT_ARCHIVE, "a tar name or pax record block of %d bytes is over the %d allowed" % [size, cap])
			_meta = PackedByteArray()
			_meta_kind = type
			_left = size
			_state = META if size > 0 else (PAD if _pad > 0 else HEADER)
			if size == 0 and not _apply_meta():
				return false
			return true
		var name := TarFields.tar_text(block, 0, 100)
		if block.slice(257, 263) == PackedByteArray([0x75, 0x73, 0x74, 0x61, 0x72, 0x00]):
			var prefix := TarFields.tar_text(block, 345, 155)
			if not prefix.is_empty():
				name = prefix + "/" + name
		if not _long_name.is_empty():
			name = _long_name
		if _global.has("path"):
			name = String(_global["path"])
		if _pax.has("path"):
			name = String(_pax["path"])
		if _global.has("size"):
			size = int(_global["size"])
		if _pax.has("size"):
			size = int(_pax["size"])
		_long_name = ""
		_pax = {}
		# Links, devices, directories and FIFOs carry no data (POSIX); everything else carries `size`.
		var data := 0 if type >= 49 and type <= 54 else size
		_pad = (TAR_BLOCK - data % TAR_BLOCK) % TAR_BLOCK
		var ordinal := entries.size()
		entries.append({"ordinal": ordinal, "name": name, "regular": type == 48 or type == 0, "size": size, "type": type})
		_left = data
		if wanted.has(ordinal):
			var target: Dictionary = wanted[ordinal]
			if String(target["name"]) != name or int(target["size"]) != size or not (type == 48 or type == 0):
				return _fail(REASON_NOT_ARCHIVE, "the archive read differently the second time (entry %d)" % ordinal)
			found += 1
			_out_path = String(target["path"])
			_out_size = size
			_out = FileAccess.open(_out_path, FileAccess.WRITE)
			if _out == null:
				return _fail(REASON_DISK_FAILED, "cannot write '%s' (error %d)" % [_out_path, FileAccess.get_open_error()])
		if data == 0:
			if not close_out():
				return false
			_state = PAD if _pad > 0 else HEADER
		else:
			_state = DATA
		return true


	func _apply_meta() -> bool:
		match _meta_kind:
			76:
				var end := _meta.find(0)
				var bytes := _meta if end < 0 else _meta.slice(0, end)
				_long_name = TarFields.printable(bytes)
			75:
				pass
			_:
				var records := TarFields.pax_records(_meta)
				if records.is_empty() and not _meta.is_empty():
					return _fail(REASON_NOT_ARCHIVE, "a pax record block cannot be read")
				var into := _pax if _meta_kind == 120 else _global
				for key: String in records:
					if key == "size":
						var value := String(records[key])
						if not value.is_valid_int() or int(value) < 0:
							return _fail(REASON_NOT_ARCHIVE, "a pax size '%s' cannot be read" % value)
						into["size"] = int(value)
					elif key == "path":
						into["path"] = records[key]
		_meta = PackedByteArray()
		return true


	func _fail(why: String, what: String) -> bool:
		reason = why
		detail = what
		return false


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _run != null:
		_run.shutdown()


func _exit_tree() -> void:
	close()


## Does nothing while a run is going. Reuses a complete earlier unpack and removes an earlier
## run's leftovers before contacting anything; a refusal here is the outcome at once.
func start(url: String, folder: String) -> void:
	if is_running():
		push_warning("original_game_download: a run is already going")
		return
	if _run != null:
		_run.join()
		_run = null
	_outcome = {}
	_last_progress = {"phase": PHASE_DOWNLOAD, "done": 0, "total": -1}
	if url.strip_edges().is_empty():
		_refuse(REASON_SOURCE_UNSET, "no download address is set")
		return
	var parsed := Url.parse_url(url)
	if not parsed["ok"]:
		_refuse(REASON_SOURCE_UNSET, String(parsed["detail"]))
		return
	var place := Url.place(folder)
	if not place["ok"]:
		_refuse(REASON_FOLDER_UNSAFE, String(place["detail"]))
		return
	var target := String(place["folder"])
	var parent := String(place["parent"])
	var leaf := String(place["leaf"])
	if DirAccess.make_dir_recursive_absolute(parent) != OK:
		_refuse(REASON_DISK_FAILED, "cannot create '%s'" % parent)
		return
	var holder := DirAccess.open(parent)
	if holder == null:
		_refuse(REASON_DISK_FAILED, "cannot open '%s'" % parent)
		return
	holder.include_hidden = true
	if holder.is_link(leaf):
		_refuse(REASON_FOLDER_UNSAFE, "'%s' is a link" % target)
		return
	if FileAccess.file_exists(target):
		_refuse(REASON_FOLDER_UNSAFE, "'%s' is a file" % target)
		return
	if DirAccess.dir_exists_absolute(target):
		if is_complete_unpack(target):
			_outcome = {"status": STATUS_OK, "reason": "", "detail": "reused the complete unpack already in '%s'" % target, "folder": target}
			return
		if not _is_empty_folder(target) or DirAccess.remove_absolute(target) != OK:
			_refuse(REASON_FOLDER_UNSAFE, "'%s' already holds other files" % target)
			return
	var download_path := parent.path_join(leaf + DOWNLOAD_SUFFIX)
	var staging := parent.path_join(leaf + STAGING_SUFFIX)
	if DirAccess.dir_exists_absolute(download_path) or holder.is_link(download_path.get_file()):
		_refuse(REASON_FOLDER_UNSAFE, "'%s' is in the way (a folder or a link)" % download_path)
		return
	var problems := PackedStringArray([Run._remove_file(download_path)])
	if FileAccess.file_exists(staging):
		problems.append("'%s' is a file" % staging)
	else:
		problems.append(remove_staging(staging, parent))
	var left := "; ".join(PackedStringArray(Array(problems).filter(func(text: String) -> bool: return not text.is_empty())))
	if not left.is_empty():
		_refuse(REASON_FOLDER_UNSAFE, "an earlier run's leftovers could not be removed: " + left)
		return
	var run := Run.new()
	run.url = url
	run.folder = target
	run.parent = parent
	run.leaf = leaf
	run.download_path = download_path
	run.staging = staging
	run.stall_msec = maxi(stall_timeout_msec, 1)
	run.pause_msec = maxi(unpack_pause_msec, 0)
	run.limits = {"member": member_cap_bytes, "total": total_cap_bytes, "stream": stream_cap_bytes,
		"ratio": stream_ratio_cap, "free": stream_ratio_free_bytes, "count": entry_count_cap}
	if not run.begin():
		_refuse(REASON_DISK_FAILED, "the download thread could not be started")
		return
	_run = run


func is_running() -> bool:
	_harvest()
	return _run != null and _outcome.is_empty()


## The run ends with `cancelled` once the download and staging folder are removed.
func cancel() -> void:
	if _run != null:
		_run.request_cancel()


## In bytes; `total` -1 while unknown.
func progress() -> Dictionary:
	if _run != null:
		_last_progress = _run.progress()
	return _last_progress.duplicate()


## `{}` until the run's outcome is known.
func outcome() -> Dictionary:
	_harvest()
	return _outcome.duplicate()


## A cancel that waits for the clean-up.
func close() -> void:
	if _run != null:
		_run.shutdown()
		_harvest()


## The marker names at least one archive per game directory, each passing the unpack's name rule
## and there, not a link, at the listed size.
static func is_complete_unpack(folder: String) -> bool:
	var text := FileAccess.get_file_as_string(folder.path_join(MARKER_NAME))
	if text.is_empty():
		return false
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary) or parsed.get("schema") != MARKER_SCHEMA or not (parsed.get("files") is Array):
		return false
	var seen := {}
	for item: Variant in parsed["files"]:
		if not (item is Dictionary) or not (item.get("path") is String) or not (item.get("size") is float or item.get("size") is int):
			return false
		var path := String(item["path"])
		if Rules.member_target(path) != path:
			return false
		var game_directory := path.get_slice("/", 0)
		var holder := DirAccess.open(folder.path_join(game_directory))
		if holder == null or holder.is_link(path.get_file()):
			return false
		var file := FileAccess.open(folder.path_join(path), FileAccess.READ)
		if file == null:
			return false
		var length := file.get_length()
		file.close()
		if length != int(item["size"]):
			return false
		seen[game_directory] = true
	for game_directory in GAME_DIRECTORIES:
		if not seen.has(game_directory):
			return false
	return true


static func member_target(member: String) -> String:
	return Rules.member_target(member)


static func member_parts(member: String) -> Dictionary:
	return Rules.member_parts(member)


static func choose_root(names: Array) -> Dictionary:
	return Rules.choose_root(names)


static func tar_octal(block: PackedByteArray, offset: int, length: int) -> int:
	return TarFields.tar_octal(block, offset, length)


static func tar_size(block: PackedByteArray, offset: int, length: int) -> int:
	return TarFields.tar_size(block, offset, length)


static func pax_records(block: PackedByteArray) -> Dictionary:
	return TarFields.pax_records(block)


## By name, never recursively: only files the unpack's rule names, and a folder only once empty.
## Never follows a link. "" when it is gone, else what was left and why.
static func remove_staging(staging: String, parent: String) -> String:
	if not DirAccess.dir_exists_absolute(staging):
		return ""
	var holder := DirAccess.open(parent)
	if holder == null:
		return "'%s' (its folder cannot be opened)" % staging
	if holder.is_link(staging.get_file()):
		return "'%s' is a link, left alone" % staging
	var problems := PackedStringArray()
	var inside := DirAccess.open(staging)
	for game_directory in GAME_DIRECTORIES:
		var sub := staging.path_join(game_directory)
		if inside == null or not inside.dir_exists(game_directory):
			continue
		if inside.is_link(game_directory):
			problems.append("'%s' is a link, left alone" % sub)
			continue
		var listing := DirAccess.open(sub)
		if listing == null:
			problems.append("'%s' cannot be opened" % sub)
			continue
		listing.include_hidden = true
		listing.include_navigational = false
		for entry in _entries(listing):
			var path := sub.path_join(entry)
			if listing.is_link(entry) or listing.dir_exists(entry) or not Rules.is_archive_name(entry):
				problems.append("'%s' was not made by this download" % path)
			elif DirAccess.remove_absolute(path) != OK:
				problems.append("'%s' cannot be removed" % path)
		if DirAccess.remove_absolute(sub) != OK and DirAccess.dir_exists_absolute(sub):
			problems.append("'%s' cannot be removed" % sub)
	var marker := staging.path_join(MARKER_NAME)
	if FileAccess.file_exists(marker) and (inside == null or not inside.is_link(MARKER_NAME)) \
			and DirAccess.remove_absolute(marker) != OK:
		problems.append("'%s' cannot be removed" % marker)
	if DirAccess.remove_absolute(staging) != OK and DirAccess.dir_exists_absolute(staging):
		problems.append("'%s' cannot be removed (it holds what this download did not make)" % staging)
	return "; ".join(problems)


static func parse_url(url: String) -> Dictionary:
	return Url.parse_url(url)


static func resolve_location(base: String, location: String) -> String:
	return Url.resolve_location(base, location)


## The central directory, ZIP64 included. A name that is not printable ASCII reads as "", which
## is never selected. `data_end` is where the member data must end.
static func read_directory(zip: FileAccess) -> Dictionary:
	var length := zip.get_length()
	if length < 22:
		return _not_archive("the download is %d bytes, too short for a zip" % length)
	var tail_size := mini(length, 22 + 65535)
	zip.seek(length - tail_size)
	var tail := zip.get_buffer(tail_size)
	var at := -1
	var position := tail.size() - 22
	while position >= 0:
		if tail.decode_u32(position) == SIG_END and position + 22 + tail.decode_u16(position + 20) <= tail.size():
			at = position
			break
		position -= 1
	if at < 0:
		return _not_archive("the download is not a zip (no end of central directory)")
	var end_offset := length - tail_size + at
	var count := tail.decode_u16(at + 10)
	var directory_size := tail.decode_u32(at + 12)
	var directory_offset := tail.decode_u32(at + 16)
	if tail.decode_u16(at + 4) != 0 or tail.decode_u16(at + 6) != 0:
		return _not_archive("the zip spans several disks")
	if count == 0xFFFF or directory_size == 0xFFFFFFFF or directory_offset == 0xFFFFFFFF:
		if end_offset < 20:
			return _not_archive("the zip's ZIP64 locator is missing")
		zip.seek(end_offset - 20)
		var locator := zip.get_buffer(20)
		if locator.size() < 20 or locator.decode_u32(0) != SIG_LOCATOR64:
			return _not_archive("the zip's ZIP64 locator is missing")
		var record_offset := locator.decode_u64(8)
		if record_offset < 0 or record_offset + 56 > end_offset:
			return _not_archive("the zip's ZIP64 record is out of range")
		zip.seek(record_offset)
		var record := zip.get_buffer(56)
		if record.size() < 56 or record.decode_u32(0) != SIG_END64:
			return _not_archive("the zip's ZIP64 record is missing")
		count = record.decode_u64(32)
		directory_size = record.decode_u64(40)
		directory_offset = record.decode_u64(48)
		end_offset = record_offset
	if directory_size < 0 or directory_offset < 0 or directory_size > DIRECTORY_CAP_BYTES or directory_offset + directory_size > end_offset:
		return _not_archive("the zip's central directory is out of range or over %d bytes" % DIRECTORY_CAP_BYTES)
	zip.seek(directory_offset)
	var data := zip.get_buffer(directory_size)
	if data.size() != directory_size:
		return _not_archive("the zip's central directory is cut short")
	var entries: Array[Dictionary] = []
	var p := 0
	while p + 46 <= data.size():
		if data.decode_u32(p) != SIG_CENTRAL:
			return _not_archive("the zip's central directory is damaged at entry %d" % entries.size())
		var name_length := data.decode_u16(p + 28)
		var extra_length := data.decode_u16(p + 30)
		var comment_length := data.decode_u16(p + 32)
		var next := p + 46 + name_length + extra_length + comment_length
		if next > data.size():
			return _not_archive("the zip's central directory is damaged at entry %d" % entries.size())
		var name_bytes := data.slice(p + 46, p + 46 + name_length)
		var name := ""
		var printable := true
		for byte in name_bytes:
			if byte < 32 or byte > 126:
				printable = false
				break
		if printable:
			name = name_bytes.get_string_from_ascii()
		var packed := data.decode_u32(p + 20)
		var size := data.decode_u32(p + 24)
		var offset := data.decode_u32(p + 42)
		if packed == 0xFFFFFFFF or size == 0xFFFFFFFF or offset == 0xFFFFFFFF:
			var extra := data.slice(p + 46 + name_length, p + 46 + name_length + extra_length)
			var q := 0
			var found := false
			while q + 4 <= extra.size():
				var id := extra.decode_u16(q)
				var field_length := extra.decode_u16(q + 2)
				if id == 0x0001:
					var r := q + 4
					var stop := mini(q + 4 + field_length, extra.size())
					if size == 0xFFFFFFFF and r + 8 <= stop:
						size = extra.decode_u64(r)
						r += 8
					if packed == 0xFFFFFFFF and r + 8 <= stop:
						packed = extra.decode_u64(r)
						r += 8
					if offset == 0xFFFFFFFF and r + 8 <= stop:
						offset = extra.decode_u64(r)
					found = true
					break
				q += 4 + field_length
			if not found or size < 0 or packed < 0 or offset < 0:
				return _not_archive("the zip's ZIP64 sizes of entry %d cannot be read" % entries.size())
		if offset + 30 > directory_offset:
			return _not_archive("entry %d of the zip points outside its data" % entries.size())
		# A Unix-made entry (host 3) whose mode is a symbolic link is not a plain file.
		var link := (data.decode_u16(p + 4) >> 8) == 3 and ((data.decode_u32(p + 38) >> 16) & 0xF000) == 0xA000
		entries.append({"name": name, "flags": data.decode_u16(p + 8), "method": data.decode_u16(p + 10),
			"packed": packed, "size": size, "offset": offset, "regular": not link})
		p = next
	if entries.size() != count:
		return _not_archive("the zip announces %d entries and lists %d" % [count, entries.size()])
	return {"reason": "", "detail": "", "entries": entries, "data_end": directory_offset}


static func _not_archive(detail: String) -> Dictionary:
	return {"reason": REASON_NOT_ARCHIVE, "detail": detail}


static func _is_empty_folder(path: String) -> bool:
	var listing := DirAccess.open(path)
	if listing == null:
		return false
	listing.include_hidden = true
	listing.include_navigational = false
	return _entries(listing).is_empty()


static func _entries(listing: DirAccess) -> PackedStringArray:
	var names := PackedStringArray()
	listing.list_dir_begin()
	var entry := listing.get_next()
	while not entry.is_empty():
		if entry != "." and entry != "..":
			names.append(entry)
		entry = listing.get_next()
	listing.list_dir_end()
	return names


func _refuse(reason: String, detail: String) -> void:
	_outcome = {"status": STATUS_FAILED, "reason": reason, "detail": detail, "folder": ""}


func _harvest() -> void:
	if _run == null or not _outcome.is_empty():
		return
	if _run.finished():
		_run.join()
		_last_progress = _run.progress()
		_outcome = _run.outcome()
