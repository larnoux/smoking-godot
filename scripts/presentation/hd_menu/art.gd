extends RefCounted
## A verified data archive is never mounted in the project's resource namespace.
signal verified

const VERSION = preload("res://scripts/presentation/hd_menu/version.gd")
const AVIF = preload("res://scripts/presentation/hd_menu/avif.gd")
const AVIF_SHA256 := "b8af510e8e1642b81fbe486101273380a75a697060749c8c999daedf483d092f"
var _decoded: Array[Image] = []
var archive := ZIPReader.new()
var pack_path := ""
var checked_by_host := false

func open_art() -> bool:
    var path: String = ProjectSettings.get_setting("hd_menu/pack_path", "user://hd_menu/menu.zip")
    if not pack_path.is_empty():
        path = pack_path
    if not FileAccess.file_exists(path):
        return false
    var digest := FileAccess.get_sha256(path)
    if not checked_by_host and digest not in [VERSION.SHA256, AVIF_SHA256] or archive.open(path) != OK:
        return false
    if digest == AVIF_SHA256:
        for i in 12:
            var image := AVIF.decode(i, archive.read_file("%d.avif" % i))
            if image == null:
                close_art()
                return false
            _decoded.append(image)
        print("HD_MENU_AVIF_READY images=12")
    verified.emit()
    return true

func read_art(name: String) -> PackedByteArray:
    return archive.read_file(name)

func take_texture(index: int) -> Image:
    if checked_by_host and archive.file_exists("%d.webp" % index):
        return read_image("%d.webp" % index)
    if _decoded.is_empty():
        return read_image("%d.%s" % [index, "jpg" if index < 6 else "png"])
    var image := _decoded[index]
    _decoded[index] = null
    return image

func read_image(name: String) -> Image:
    var image := Image.new()
    var data := read_art(name)
    if name.ends_with(".jpg"):
        image.load_jpg_from_buffer(data)
    elif name.ends_with(".webp"):
        image.load_webp_from_buffer(data)
    else:
        image.load_png_from_buffer(data)
    return image

func close_art() -> void:
    _decoded.clear()
    archive.close()

# Each residual predicts a float bit pattern from the left, upper and upper-left
# samples. 255 escapes to a signed 32-bit residual in the trailing stream.
func decode_depth(packed: PackedByteArray) -> PackedByteArray:
    const WIDTH := 3072
    const COUNT := WIDTH * 1728
    var stream := packed.decompress(COUNT * 5, FileAccess.COMPRESSION_ZSTD)
    if stream.size() < COUNT:
        push_error("Depth stream is incomplete")
        return PackedByteArray()
    var pixels := PackedInt32Array()
    pixels.resize(COUNT)
    var offset := COUNT
    var delta := 0
    for j in COUNT:
        var code := int(stream[j])
        if code == 255:
            if offset + 4 > stream.size(): return PackedByteArray()
            delta += stream.decode_s32(offset)
            offset += 4
        else:
            delta += (code >> 1) ^ -(code & 1)
        pixels[j] = delta + (pixels[j-WIDTH] if j >= WIDTH else 0)
    assert(offset == stream.size())
    return pixels.to_byte_array()
