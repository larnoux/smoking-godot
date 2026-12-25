extends RefCounted
## Read density as [z][y][x] bytes with the bore along z. Frames tile the xy plane
## with a one-texel guard. Use R8 slices for Texture3D and array layers for BC4.

const VolumeResource = preload("res://scripts/presentation/smoke/smoke_volume_resource.gd")

## A sanity cap on the index: the shader has no frame limit, the frame pair is found on the CPU.
const MAX_FRAMES: int = 48


## The blob sits beside `json_path` with the extension `.bin`.
static func load_volume(json_path: String) -> Dictionary:
	if not FileAccess.file_exists(json_path):
		return {"ok": false, "error": "the volume index %s is missing (bake it with tools/smoke/muzzle_puff_bake.py volume)" % json_path}
	var parser := JSON.new()
	if parser.parse(FileAccess.get_file_as_string(json_path)) != OK or not (parser.data is Dictionary):
		return {"ok": false, "error": "the volume index %s does not parse" % json_path}
	var index: Dictionary = parser.data
	var problem: String = _index_problem(index, json_path)
	if not problem.is_empty():
		return {"ok": false, "error": problem}
	var blob_path: String = json_path.get_basename() + ".bin"
	if not FileAccess.file_exists(blob_path):
		return {"ok": false, "error": "the volume blob %s is missing" % blob_path}
	var file: FileAccess = FileAccess.open(blob_path, FileAccess.READ)
	if file == null:
		return {"ok": false, "error": "the volume blob %s cannot be opened (error %d; a bake may be rewriting it)" % [blob_path, FileAccess.get_open_error()]}
	var payload: PackedByteArray = file.get_buffer(stored_size(index))
	file.close()
	return load_packed(index, payload, json_path)


## `path` is a literal res:// path.
static func load_shipped(path: String) -> Dictionary:
	if not ResourceLoader.exists(path):
		return {"ok": false, "error": "the shipped volume %s is missing (tools/smoke/pack_volume_resources.gd writes it)" % path}
	var resource: VolumeResource = load(path) as VolumeResource
	if resource == null:
		return {"ok": false, "error": "%s is not a smoke volume resource" % path}
	return load_packed(resource.index, resource.payload, path)


## `stored_bytes` for an encoded payload, else `bytes`; 0 when the index does not say.
static func stored_size(index: Dictionary) -> int:
	var encoding: String = str(index.get("encoding", "raw"))
	var key: String = "bytes" if encoding == "raw" else "stored_bytes"
	var value: Variant = index.get(key)
	return maxi(int(value), 0) if (value is float or value is int) else 0


## A payload that is not exactly the size the index gives is refused. `label` names the source in an error.
static func load_packed(index: Dictionary, payload: PackedByteArray, label: String = "the volume") -> Dictionary:
	var problem: String = _index_problem(index, label)
	if not problem.is_empty():
		return {"ok": false, "error": problem}
	var frames: Array = index["frames"]
	var bytes: PackedByteArray
	# An index with neither "format" nor "encoding" is the bake's own R8.
	var image_format: int = Image.FORMAT_R8
	if index.has("format") or index.has("encoding"):
		var packed: Dictionary = _decode(label, index, payload)
		if not bool(packed["ok"]):
			return packed
		bytes = packed["bytes"]
		image_format = int(packed["image_format"])
	else:
		bytes = payload
	var atlas: Array = index["atlas"]
	var width: int = int(atlas[0])
	var height: int = int(atlas[1])
	var depth: int = int(atlas[2])
	var slice: int = width * height
	if image_format == Image.FORMAT_RGTC_R:
		if width % 4 != 0 or height % 4 != 0:
			return {"ok": false, "error": "the volume index %s is RGTC_R (BC4) but its atlas %dx%d is not a multiple of 4" % [label, width, height]}
		slice = (width / 4) * (height / 4) * 8
	if bytes.size() != slice * depth or bytes.size() != int(index["bytes"]):
		return {"ok": false, "error": "the volume blob has %d bytes, the index says %d for %dx%dx%d" % [bytes.size(), int(index["bytes"]), width, height, depth]}
	var images: Array[Image] = []
	for z: int in depth:
		images.append(Image.create_from_data(width, height, false, image_format, bytes.slice(z * slice, (z + 1) * slice)))
	if image_format == Image.FORMAT_RGTC_R:
		return _finish_layers(index, frames, images, width, height, depth, bytes.size())
	var texture := ImageTexture3D.new()
	var error: int = texture.create(image_format, width, height, depth, false, images)
	if error != OK:
		return {"ok": false, "error": "ImageTexture3D.create failed with error %d" % error}
	return _finish(index, frames, texture, false, width, height, depth, bytes.size())


static func _index_problem(index: Dictionary, label: String) -> String:
	for key: String in ["bytes", "atlas", "frames", "size", "cols"]:
		if not index.has(key):
			return "the volume index %s has no '%s'" % [label, key]
	if not (index["atlas"] is Array and (index["atlas"] as Array).size() >= 3 and index["size"] is Array and (index["size"] as Array).size() >= 3
			and index["frames"] is Array and not (index["frames"] as Array).is_empty() and (index["bytes"] is float or index["bytes"] is int) and (index["cols"] is float or index["cols"] is int)):
		return "the volume index %s is malformed (atlas and size need three numbers, frames a list, bytes and cols numbers)" % label
	var frames: Array = index["frames"]
	if frames.size() > MAX_FRAMES:
		return "the volume %s has %d frames, the loader takes at most %d" % [label, frames.size(), MAX_FRAMES]
	for entry: Variant in frames:
		if not _frame_ok(entry):
			return "the volume index %s has a frame without its lo, size, scale and t (lo and size three numbers each)" % label
	return ""


static func _finish(index: Dictionary, frames: Array, texture: Texture, layered: bool, width: int, height: int, depth: int, byte_count: int) -> Dictionary:
	var low := Vector3(INF, INF, INF)
	var high := Vector3(-INF, -INF, -INF)
	for f: int in frames.size():
		var frame: Dictionary = frames[f]
		var lo := Vector3(float(frame["lo"][0]), float(frame["lo"][1]), float(frame["lo"][2]))
		var size := Vector3(float(frame["size"][0]), float(frame["size"][1]), float(frame["size"][2]))
		low = low.min(lo)
		high = high.max(lo + size)
	var texels: Array = index["size"]
	var volume: Dictionary = {
		"ok": true, "texture": texture, "index": index, "frames": frames.size(),
		"cols": int(index["cols"]), "texels": Vector3(float(texels[0]), float(texels[1]), float(texels[2])),
		"atlas": Vector3(float(width), float(height), float(depth)), "bound_lo": low, "bound_size": high - low, "bytes": byte_count,
	}
	if layered:
		volume["layered"] = true
	return volume


## Written by tools/smoke/muzzle_puff_pack.py. RGTC_R is BC4: 8 bytes a 4x4 block of one slice.
const PACKED_FORMATS: Dictionary = {"r8": Image.FORMAT_R8, "rgtc_r": Image.FORMAT_RGTC_R}
const PACKED_ENCODINGS: Dictionary = {"raw": -1, "zstd": FileAccess.COMPRESSION_ZSTD, "deflate": FileAccess.COMPRESSION_DEFLATE}


## Not an ImageTexture3D: the Compatibility renderer refuses compressed 3D textures, yet create() returns OK and the
## texture samples garbage. A shader filters x and y and mixes the two layers around the point by hand.
static func _finish_layers(index: Dictionary, frames: Array, images: Array[Image], width: int, height: int, depth: int, byte_count: int) -> Dictionary:
	var layers := Texture2DArray.new()
	var error: int = layers.create_from_images(images)
	if error != OK:
		return {"ok": false, "error": "Texture2DArray.create_from_images failed with error %d" % error}
	return _finish(index, frames, layers, true, width, height, depth, byte_count)


## A cut payload is refused before it is decompressed.
static func _decode(label: String, index: Dictionary, payload: PackedByteArray) -> Dictionary:
	var format_name: String = str(index.get("format", "r8"))
	if not PACKED_FORMATS.has(format_name):
		return {"ok": false, "error": "the volume index %s has format '%s'; this loader reads %s" % [label, format_name, PACKED_FORMATS.keys()]}
	var encoding: String = str(index.get("encoding", "raw"))
	if not PACKED_ENCODINGS.has(encoding):
		return {"ok": false, "error": "the volume index %s has encoding '%s'; this loader reads %s" % [label, encoding, PACKED_ENCODINGS.keys()]}
	if encoding == "raw":
		return {"ok": true, "bytes": payload, "image_format": PACKED_FORMATS[format_name]}
	var stored_bytes: int = stored_size(index)
	if stored_bytes <= 0:
		return {"ok": false, "error": "the volume index %s is %s-encoded but has no stored_bytes" % [label, encoding]}
	if payload.size() != stored_bytes:
		return {"ok": false, "error": "the volume blob of %s has %d stored bytes, the index says %d" % [label, payload.size(), stored_bytes]}
	var unpacked: PackedByteArray = payload.decompress(int(index["bytes"]), PACKED_ENCODINGS[encoding])
	return {"ok": true, "bytes": unpacked, "image_format": PACKED_FORMATS[format_name]}


static func _frame_ok(entry: Variant) -> bool:
	if not (entry is Dictionary):
		return false
	var frame: Dictionary = entry
	for key: String in ["lo", "size"]:
		if not (frame.get(key) is Array) or (frame[key] as Array).size() < 3:
			return false
		for number: Variant in frame[key]:
			if not (number is float or number is int):
				return false
	for key: String in ["scale", "t"]:
		if not (frame.get(key) is float or frame.get(key) is int):
			return false
	return true
