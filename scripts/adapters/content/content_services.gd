# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The resolver this process chose, held in one place so every consumer in the process agrees
## on one generation. The `ReleaseDataPack` autoload selects once, before the first scene; no
## consumer builds a resolver of its own or chooses a fallback. The state is static, so it
## belongs to the process.

const ContentResolver := preload("res://scripts/adapters/content/content_resolver.gd")

const MODE_INSTALLED := "installed"
const MODE_DEVELOPMENT := "development"

static var _resolver: ContentResolver = null
static var _store_root := ""
static var _refusal: Dictionary = {}
## Handed out while nothing is selected: the base class, which knows no asset.
static var _none: ContentResolver = null
static var _reported := false


## Takes `ContentBoot.select`'s result; a refusal is kept and the caller quits. A second call
## never replaces the first selection: it returns false and changes nothing.
static func install(chosen: Dictionary) -> bool:
	if _resolver != null or not _refusal.is_empty():
		return false
	if not bool(chosen.get("ok", false)):
		_refusal = {"reason": String(chosen.get("reason", "")), "detail": String(chosen.get("detail", ""))}
		return false
	var given: Variant = chosen.get("resolver")
	if not (given is ContentResolver):
		_refusal = {"reason": "invalid_request", "detail": "the selection carries no resolver"}
		return false
	_resolver = given
	_store_root = String(chosen.get("store_root", ""))
	return true


## Takes a selected resolver back when something the start needs next failed (the maps' pack
## would not mount), dropping its lease. A refusal already recorded is final.
static func refuse(reason: String, detail: String) -> bool:
	if not _refusal.is_empty():
		return false
	_resolver = null
	_store_root = ""
	_refusal = {"reason": reason, "detail": detail}
	return true


static func is_selected() -> bool:
	return _resolver != null


## Never null: before a selection or after a refusal, a resolver that refuses every lookup.
## Asking before any selection is a programming error, reported once.
static func resolver() -> ContentResolver:
	if _resolver != null:
		return _resolver
	if _refusal.is_empty() and not _reported:
		_reported = true
		push_error("CONTENT_SERVICES resolver asked before any selection; every lookup will be refused")
	if _none == null:
		_none = ContentResolver.new()
	return _none


static func mode() -> String:
	return "" if _resolver == null else _resolver.mode()


static func store_root() -> String:
	return _store_root


static func refusal() -> Dictionary:
	return _refusal.duplicate()
