# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Choose one resolver at startup. Refuse a bad explicit or adjacent store.
## Only the default store may fall back to setup, and only with a screen.

const ContentAbi := preload("res://scripts/domain/content/content_abi.gd")
const ContentCapabilities := preload("res://scripts/domain/content/content_capabilities.gd")
const ContentStoreReader := preload("res://scripts/adapters/content/content_store_reader.gd")
const InstalledContentResolver := preload("res://scripts/adapters/content/installed_content_resolver.gd")
const LegacyDevelopmentResolver := preload("res://scripts/adapters/content/legacy_development_resolver.gd")
const SetupContentResolver := preload("res://scripts/adapters/content/setup_content_resolver.gd")

const STORE_ARGUMENT := "--content-store"
const VERIFY_ARGUMENT := "--content-verify"
const SETUP_ARGUMENT := "--content-setup"
const MODE_INSTALLED := "installed"
const MODE_DEVELOPMENT := "development"
const MODE_SETUP := "setup"
const INVALID_REQUEST := "invalid_request"

const FACT_EXPORTED := "exported"
const FACT_LEGACY_PACKS := "legacy_packs"
const FACT_DEFAULT_STORE := "default_store"
## `<the executable's folder>/content`, an absolute path the caller computes; "" or absent: none.
const FACT_BESIDE_STORE := "beside_store"
## As `CONTENT_BOOT ... route=<value>` prints them.
const ROUTE_LEGACY_PACKS := "legacy_packs"
const ROUTE_BESIDE_STORE := "beside_store"
const ROUTE_DEFAULT_STORE := "default_store"
## Stands for `store_missing` and `selection_missing`: nothing installed.
const REASON_CONTENT_ABSENT := "content_absent"
## The packaged importer's launcher; only named in a refusal's detail.
const IMPORTER_COMMAND := "SmokinGunsContent/SmokinGunsContent.exe"


## `now_seconds` is the clock the stamp's too-fresh rule reads (-1: the system clock). The
## default `facts`, `{}`, is an editor run.
static func select(user_arguments: PackedStringArray, default_role: Array, runtime: Dictionary,
		verify_files: bool = true, now_seconds: int = -1, facts: Dictionary = {}) -> Dictionary:
	var role := ContentCapabilities.create(default_role)
	if not role["ok"] or role["value"].is_empty():
		return _refusal(INVALID_REQUEST, "the role must be a non-empty list of client / server")
	var parsed := store_argument(user_arguments)
	if not parsed["ok"]:
		return _refusal(INVALID_REQUEST, String(parsed["path"]))
	var store: String = parsed["value"]
	var verify := verify_argument(user_arguments)
	if not verify["ok"]:
		return _refusal(String(verify["reason"]), String(verify["path"]))
	var setup := setup_argument(user_arguments)
	if not setup["ok"]:
		return _refusal(INVALID_REQUEST, String(setup["path"]))
	if setup["value"]:
		if not role["value"].has(ContentAbi.CAPABILITY_CLIENT):
			return _refusal(INVALID_REQUEST, "%s needs a process with a screen; a dedicated server has none, run the importer instead" % SETUP_ARGUMENT)
		return {"ok": true, "mode": MODE_SETUP, "resolver": SetupContentResolver.new(), "store_root": ""}
	var needed := runtime.duplicate()
	needed["required_capabilities"] = role["value"].values()
	var stamp_mode := String(verify["value"]) if verify_files else ""
	if not store.is_empty():
		return _open_store(store, role["value"], needed, verify_files, stamp_mode, now_seconds)
	# Rule 3: not a shipped build (or a caller that passes no facts).
	if not bool(facts.get(FACT_EXPORTED, false)):
		return {"ok": true, "mode": MODE_DEVELOPMENT, "resolver": LegacyDevelopmentResolver.new(),
			"store_root": ""}
	# Rule 4: a legacy data pack beside the executable.
	if bool(facts.get(FACT_LEGACY_PACKS, false)):
		return {"ok": true, "mode": MODE_DEVELOPMENT, "resolver": LegacyDevelopmentResolver.new(),
			"store_root": "", "route": ROUTE_LEGACY_PACKS}
	var default_store := String(facts.get(FACT_DEFAULT_STORE, ""))
	# Rule 4b: a `content` folder beside the executable wins over the default store, and a beside
	# folder that is not a readable store is a refusal, never left for it.
	var beside := String(facts.get(FACT_BESIDE_STORE, ""))
	if not beside.is_empty() and (beside.contains("://") or not beside.is_absolute_path()):
		return _refusal(INVALID_REQUEST, "the content folder beside the executable is not an absolute path: '%s'" % beside)
	if not beside.is_empty() and _something_at(beside):
		var from_beside := _open_store(beside, role["value"], needed, verify_files, stamp_mode, now_seconds)
		if not from_beside["ok"]:
			return beside_store_refused(String(from_beside["reason"]), String(from_beside["detail"]), beside)
		from_beside["route"] = ROUTE_BESIDE_STORE
		from_beside["chosen_because"] = beside_store_chosen(beside, default_store,
			not default_store.is_empty() and DirAccess.dir_exists_absolute(default_store))
		return from_beside
	# Rule 5: the default store.
	if default_store.is_empty():
		return _refusal(INVALID_REQUEST, "the game's local data folder is not known, so there is no default content store; start the game with %s=<an absolute folder> to choose one" % STORE_ARGUMENT)
	var opened := _open_store(default_store, role["value"], needed, verify_files, stamp_mode, now_seconds)
	if not opened["ok"]:
		return default_store_refused(String(opened["reason"]), String(opened["detail"]), default_store,
			role["value"].values())
	opened["route"] = ROUTE_DEFAULT_STORE
	return opened


## Also called after the map checks of the default store's generation refuse. A process with a
## screen gets the setup, keeping the reason; a dedicated server gets a refusal naming the
## importer command and the store. Nothing is deleted or repaired.
static func default_store_refused(reason: String, detail: String, default_store: String,
		default_role: Array) -> Dictionary:
	if default_role.has(ContentAbi.CAPABILITY_CLIENT):
		var because := REASON_CONTENT_ABSENT if _is_absent(reason) else reason
		return {"ok": true, "mode": MODE_SETUP, "resolver": SetupContentResolver.new().with_reason(because, detail),
			"store_root": "", "route": ROUTE_DEFAULT_STORE, "reason": because, "detail": detail}
	return _refusal(reason, "%s; a dedicated server has no screen to set content up on. Install the content with the importer, for example: %s import --source <your Smokin' Guns 1.1 folder> --store \"%s\" --profile server (or start with %s=<an installed store>)" % [
		detail if not detail.is_empty() else reason, IMPORTER_COMMAND, default_store, STORE_ARGUMENT])


## Also called after the map checks of the beside store's generation refuse. A refusal for every
## role: neither the default store nor the setup is tried instead.
static func beside_store_refused(reason: String, detail: String, folder: String) -> Dictionary:
	return _refusal(reason, "the content folder beside the executable, %s, is not a usable content store (%s). It is used because it sits beside the executable, so this start does not fall back to the default store or to the content setup: repair, move or rename that folder, or start with %s=<a store folder>" % [
		folder, reason if detail.is_empty() else "%s: %s" % [reason, detail], STORE_ARGUMENT])


## Printed as `CONTENT_STORE_CHOSEN <sentence>`. `default_present`: a folder exists at
## `default_store`, which this start left aside.
static func beside_store_chosen(folder: String, default_store: String, default_present: bool) -> String:
	var text := "the content store beside the executable is used, %s: it was chosen because it sits beside the executable" % folder
	if default_present:
		text += "; the default store %s also exists and was left aside (not opened)" % default_store
	return text + ". Start with %s=<a store folder> to use another store." % STORE_ARGUMENT


## A file counts too: a file named `content` is a broken store, not an absent one.
static func _something_at(path: String) -> bool:
	return DirAccess.dir_exists_absolute(path) or FileAccess.file_exists(path)


static func _is_absent(reason: String) -> bool:
	return reason == ContentAbi.STORE_MISSING or reason == ContentAbi.SELECTION_MISSING


## `role` is a ContentCapabilities. The lease is released when the resolver cannot be made.
static func _open_store(store: String, role: Variant, needed: Dictionary, verify_files: bool,
		stamp_mode: String, now_seconds: int) -> Dictionary:
	var opened := ContentStoreReader.open_selected(store, "active", needed, verify_files, stamp_mode,
		now_seconds)
	if not opened["ok"]:
		var detail := String(opened.get("detail", ""))
		var path := String(opened.get("path", ""))
		var text := detail
		if not path.is_empty():
			text = path if detail.is_empty() else "%s [%s]" % [detail, path]
		return _refusal(String(opened["reason"]), text)
	var made := InstalledContentResolver.create(opened, role)
	if not made["ok"]:
		var lease: RefCounted = opened["lease"]
		lease.release()
		return _refusal(INVALID_REQUEST, "the opened generation was refused: %s" % made["path"])
	return {"ok": true, "mode": MODE_INSTALLED, "resolver": made["value"], "store_root": store,
		"checked": opened["checked"], "stamp_state": opened["stamp_state"],
		"stamp_note": opened["stamp_note"]}


## The value is an absolute path with `/` separators and no trailing slash, or "" when the
## argument is absent.
static func store_argument(user_arguments: PackedStringArray) -> Dictionary:
	var found := 0
	var value := ""
	var i := 0
	while i < user_arguments.size():
		var argument := user_arguments[i]
		if argument == STORE_ARGUMENT:
			found += 1
			if i + 1 >= user_arguments.size():
				return ContentAbi.fail(INVALID_REQUEST, "%s has no value" % STORE_ARGUMENT)
			value = user_arguments[i + 1]
			i += 1
		elif argument.begins_with(STORE_ARGUMENT + "="):
			found += 1
			value = argument.substr(STORE_ARGUMENT.length() + 1)
		i += 1
		if found > 1:
			return ContentAbi.fail(INVALID_REQUEST, "%s is given more than once" % STORE_ARGUMENT)
	if found == 0:
		return ContentAbi.ok("")
	var path := value.replace("\\", "/")
	if path.is_empty():
		return ContentAbi.fail(INVALID_REQUEST, "%s has an empty value" % STORE_ARGUMENT)
	if path.contains("://") or not path.is_absolute_path():
		return ContentAbi.fail(INVALID_REQUEST, "%s must be an absolute path, not '%s'" % [
			STORE_ARGUMENT, value])
	while path.length() > 1 and path.ends_with("/") and not path.ends_with(":/"):
		path = path.substr(0, path.length() - 1)
	return ContentAbi.ok(path)


## `fast` when the argument is absent.
static func verify_argument(user_arguments: PackedStringArray) -> Dictionary:
	var found := 0
	var value := ""
	var i := 0
	while i < user_arguments.size():
		var argument := user_arguments[i]
		if argument == VERIFY_ARGUMENT:
			found += 1
			if i + 1 >= user_arguments.size():
				return ContentAbi.fail(ContentAbi.INVALID_CONTENT_VERIFY, "%s has no value" % VERIFY_ARGUMENT)
			value = user_arguments[i + 1]
			i += 1
		elif argument.begins_with(VERIFY_ARGUMENT + "="):
			found += 1
			value = argument.substr(VERIFY_ARGUMENT.length() + 1)
		i += 1
		if found > 1:
			return ContentAbi.fail(ContentAbi.INVALID_CONTENT_VERIFY,
				"%s is given more than once" % VERIFY_ARGUMENT)
	if found == 0:
		return ContentAbi.ok(ContentAbi.VERIFY_FAST)
	if not ContentAbi.VERIFY_MODES.has(value):
		return ContentAbi.fail(ContentAbi.INVALID_CONTENT_VERIFY, "%s must be %s, not '%s'" % [
			VERIFY_ARGUMENT, " or ".join(ContentAbi.VERIFY_MODES), value])
	return ContentAbi.ok(value)


## The flag takes no value and is given once. `--content-setup-x` is another argument.
static func setup_argument(user_arguments: PackedStringArray) -> Dictionary:
	var found := 0
	for argument: String in user_arguments:
		if argument == SETUP_ARGUMENT:
			found += 1
		elif argument.begins_with(SETUP_ARGUMENT + "="):
			return ContentAbi.fail(INVALID_REQUEST, "%s takes no value, not '%s'" % [SETUP_ARGUMENT, argument])
		if found > 1:
			return ContentAbi.fail(INVALID_REQUEST, "%s is given more than once" % SETUP_ARGUMENT)
	return ContentAbi.ok(found == 1)


static func _refusal(reason: String, detail: String) -> Dictionary:
	return {"ok": false, "reason": reason, "detail": detail}
