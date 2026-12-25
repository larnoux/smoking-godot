# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## `sg.content.selection/1`: the whole content of `active.json` and `previous.json`.
## Validates the shape only; whether the named generation exists and matches
## `registration_sha256` is the store reader's job.

const ContentAbi := preload("res://scripts/domain/content/content_abi.gd")

const FIELDS: Array[String] = ["schema", "generation_id", "registration_sha256"]


## Anything but a Dictionary is `wrong_type` at the document.
static func from_variant(data: Variant) -> Dictionary:
	if typeof(data) != TYPE_DICTIONARY:
		return ContentAbi.fail(ContentAbi.WRONG_TYPE, "")
	return from_dictionary(data)


static func from_dictionary(data: Dictionary) -> Dictionary:
	var shape := ContentAbi.check_object(data, ContentAbi.SELECTION_SCHEMA, FIELDS, [], "")
	if not shape["ok"]:
		return shape
	var generation_id := ContentAbi.hex_field(data, "generation_id", "")
	if not generation_id["ok"]:
		return generation_id
	var registration_sha256 := ContentAbi.hex_field(data, "registration_sha256", "")
	if not registration_sha256["ok"]:
		return registration_sha256
	return ContentAbi.ok({
		"schema": ContentAbi.SELECTION_SCHEMA,
		"generation_id": generation_id["value"],
		"registration_sha256": registration_sha256["value"],
	})
