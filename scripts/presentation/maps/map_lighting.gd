# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived R_ColorShiftLightingBytes: SG 1.1 633725a6276cf2ab1be878d37fde0c953e79668a,
# code/renderer/tr_bsp.c:101-126. Copyright 1999-2005 Id Software; 2000-2003 Iron Claw;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; without warranty.
extends RefCounted
## Default windowed reference: mapOverBrightBits=2, overbrightBits=0, gamma=intensity=1.
static func windowed_lightmap(source: Image) -> Image:
	var image := source.duplicate() as Image
	image.clear_mipmaps()
	image.convert(Image.FORMAT_RGB8)
	var bytes := image.get_data()
	for index in range(0, bytes.size(), 3):
		var red := int(bytes[index]) << 2
		var green := int(bytes[index + 1]) << 2
		var blue := int(bytes[index + 2]) << 2
		var maximum := maxi(red, maxi(green, blue))
		if maximum > 255:
			red = int(red * 255.0 / maximum)
			green = int(green * 255.0 / maximum)
			blue = int(blue * 255.0 / maximum)
		bytes[index] = red
		bytes[index + 1] = green
		bytes[index + 2] = blue
	return Image.create_from_data(image.get_width(), image.get_height(), false, Image.FORMAT_RGB8, bytes)
