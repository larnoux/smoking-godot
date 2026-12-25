# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
const LINUX_DECODER := "1ec1183011a1ee805f097cf9ca3151deeee137f2051a60fe4b4e8e2f51e1d77c"
const SIZES := [
    Vector2i(4608,2592), Vector2i(4608,2592), Vector2i(7680,4320),
    Vector2i(2560,432), Vector2i(2560,432), Vector2i(2560,432),
    Vector2i(2016,2016), Vector2i(2376,3744), Vector2i(1560,2376),
    Vector2i(1728,1800), Vector2i(1632,1008), Vector2i(416,624),
    Vector2i(5120,2880), Vector2i(5120,2880), Vector2i(5120,2880),
    Vector2i(5120,2880), Vector2i(3840,2160)
]
const DECODER := "e3d06f91865b477b4cfced7b6960eb9bf51f2521bea5d10aed27d281300085af"
const EDITOR_FILES := {
    "dav1d.dll": "8597d6c5672b0251de1041898aa78b2dc6a39a0030b217a930df44463b30b188",
    "MenuAVIF.exe": "0a32b49948e6ded8e18d7332a35ad062c2385ce87b0ffa317f4dc14529999218",
    "vcruntime140.dll": "052ad6a20d375957e82aa6a3c441ea548d89be0981516ca7eb306e063d5027f4"
}
const PLATES := {
    "singleplayer": "2a0927ba8780125f6d3c8f054e8c8d0c140c0aea2653adbcd96b9488d2c33051",
    "multiplayer": "936c4973900be994f80081c6d44a23629f354075e26e56bde503cc67d43384fd",
    "settings": "c0625ba4044c087d5c02209a8fc995ca3313c31e77e99c9fd8d4d6ff097ab4be",
    "connect": "1b57cabaeacfe83d23425d7e0b8a03ad5ce9cca253da43fcc1ea70c4a1e34b7c",
    "wood": "36a9ca4fbfd76d732e089dbcfce6da8c2fe81d698e8fa866c8408e557fcb9f0c"
}
const KEYS := ["singleplayer","multiplayer","settings","connect","wood"]


static func plate(key: String, path: String) -> Image:
    if not PLATES.has(key) or not FileAccess.file_exists(path):
        return null
    var file := FileAccess.open(path, FileAccess.READ)
    if not file or file.get_length() > 4194304:
        return null
    var data := file.get_buffer(file.get_length())
    var hash := HashingContext.new()
    hash.start(HashingContext.HASH_SHA256)
    if data.is_empty() or hash.update(data) != OK or hash.finish().hex_encode() != PLATES[key]:
        return null
    return decode(12 + KEYS.find(key), data)


static func _verified_helper() -> String:
    if OS.get_name() == "Linux":
        var helper := OS.get_executable_path().get_base_dir().path_join("MenuAVIF/MenuAVIF")
        if not OS.has_feature("editor") and FileAccess.file_exists(helper) and FileAccess.get_sha256(helper) == LINUX_DECODER:
            return helper
        return ""
    if OS.get_name() != "Windows":
        return ""
    var folder := OS.get_executable_path().get_base_dir().path_join("MenuAVIF")
    if OS.has_feature("editor"):
        folder = ProjectSettings.globalize_path("res://work/MenuAVIF")
    var files := {"MenuAVIF.exe": EDITOR_FILES["MenuAVIF.exe"], "dav1d.dll": DECODER}
    if OS.has_feature("editor") and FileAccess.file_exists(folder.path_join("vcruntime140.dll")):
        files = EDITOR_FILES
    for name: String in files:
        var file := folder.path_join(name)
        if not FileAccess.file_exists(file) or FileAccess.get_sha256(file) != files[name]:
            return ""
    return folder.path_join("MenuAVIF.exe")


static func decode(slot: int, data: PackedByteArray) -> Image:
    if slot < 0 or slot >= SIZES.size() or data.is_empty() or data.size() > 4194304:
        return null
    var helper := _verified_helper()
    if helper.is_empty():
        return null
    var child := OS.execute_with_pipe(helper, PackedStringArray(), true)
    if child.is_empty():
        return null
    var stream: FileAccess = child["stdio"]
    var image := _exchange(stream, slot, data)
    stream.close()
    child["stderr"].close()
    return image


static func _exchange(stream: FileAccess, slot: int, data: PackedByteArray) -> Image:
    if not stream.store_32(slot) or not stream.store_32(data.size()) or not stream.store_buffer(data):
        return null
    var size: Vector2i = SIZES[slot]
    var count := size.x * size.y * 3
    var pixels := PackedByteArray()
    while pixels.size() < count:
        var chunk := stream.get_buffer(mini(count - pixels.size(), 1048576))
        if chunk.is_empty():
            return null
        pixels.append_array(chunk)
    return Image.create_from_data(size.x, size.y, false, Image.FORMAT_RGB8, pixels)
