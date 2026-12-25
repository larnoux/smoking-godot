# SPDX-License-Identifier: GPL-2.0-or-later
# Layout and hover layers from Smokin' Guns 1.1 ui/main.menu lines 13-311.
extends RefCounted

const ContentImage = preload("res://scripts/adapters/content/content_image.gd")
const ContentAliases = preload("res://scripts/domain/content/content_aliases.gd")
const CANVAS := Vector2(640, 480)
const GLOWS := ["create_h", "join_h", "settings_h", "demos_h", "exit_h"]


static func texture(path: String) -> Texture2D:
	return ContentImage.load_texture(ContentAliases.UPSTREAM + "sg_pak0/ui/" + path + ".tga", true, false)


static func available() -> bool:
	return texture("bg/main") != null and texture("bg/items") != null


static func hit(at: Vector2, size: Vector2, regions: Array) -> int:
	var point := at * CANVAS / size
	for region: Array in regions:
		if Rect2(region[1], region[2], region[3], region[4]).has_point(point):
			return region[0]
	return -1


static func draw(canvas: Control, active: int) -> void:
	canvas.draw_set_transform(Vector2.ZERO, 0, canvas.size / CANVAS)
	_layer(canvas, "bg/main")
	if active >= 0:
		_layer(canvas, "bg/" + GLOWS[active], Rect2(Vector2.ZERO, CANVAS), 0.5)
	_layer(canvas, "bg/items")
	_layer(canvas, "wq3_assets/logo", Rect2(145, -1, 350, 138))
	_layer(canvas, "wq3_assets/sg_logo2", Rect2(5, 427, 48, 48))


static func _layer(canvas: Control, path: String, rect := Rect2(Vector2.ZERO, CANVAS), alpha := 1.0) -> void:
	var image := texture(path)
	if image:
		canvas.draw_texture_rect(image, rect, false, Color(1, 1, 1, alpha))
