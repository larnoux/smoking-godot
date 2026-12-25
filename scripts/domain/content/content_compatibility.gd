# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Check registration against the runtime ABI, engine, physics, platform, architecture
## and capabilities. Missing or mistyped keys fail. native_format.hash records origin
## only and does not affect compatibility.

const ContentAbi := preload("res://scripts/domain/content/content_abi.gd")


## Reason codes, in this order: `content_abi_mismatch`, `native_format_mismatch`,
## `capability_missing`. An empty array means compatible.
static func check(registration: Dictionary, runtime: Dictionary) -> Array:
	var reasons: Array[String] = []
	if not _same_int(registration.get("content_abi"), runtime.get("content_abi")):
		reasons.append(ContentAbi.CONTENT_ABI_MISMATCH)
	var native: Variant = registration.get("native_format")
	if native != null:
		var format: Dictionary = native if typeof(native) == TYPE_DICTIONARY else {}
		if not _same_text(format.get("version"), runtime.get("engine_version")) \
				or not _same_text(format.get("physics"), runtime.get("physics")) \
				or not _same_text(format.get("platform"), runtime.get("platform")) \
				or not _same_text(format.get("arch"), runtime.get("arch")):
			reasons.append(ContentAbi.NATIVE_FORMAT_MISMATCH)
	if not _has_all(registration.get("capabilities"), runtime.get("required_capabilities")):
		reasons.append(ContentAbi.CAPABILITY_MISSING)
	return reasons


static func _same_int(a: Variant, b: Variant) -> bool:
	return typeof(a) == TYPE_INT and typeof(b) == TYPE_INT and a == b


static func _same_text(a: Variant, b: Variant) -> bool:
	return typeof(a) == TYPE_STRING and typeof(b) == TYPE_STRING and a == b


## An unreadable requirement (absent or not an Array) must not pass.
static func _has_all(offered: Variant, needed: Variant) -> bool:
	if typeof(offered) != TYPE_ARRAY or typeof(needed) != TYPE_ARRAY:
		return false
	var have: Array = offered
	var wanted: Array = needed
	for capability: Variant in wanted:
		if not have.has(capability):
			return false
	return true
