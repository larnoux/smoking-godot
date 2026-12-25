# SPDX-License-Identifier: GPL-2.0-or-later
## What the portable setup says: its titles, messages, button labels, the primary action and the
## shareable error report, from the flow's plain values.
extends RefCounted

const ContentSetupFlow := preload("res://scripts/domain/content/content_setup_flow.gd")
const ContentSetupText := preload("res://scripts/domain/content/content_setup_text.gd")


static func title(state: String, needs_repair: bool, retry_command: String) -> String:
	match state:
		ContentSetupFlow.NEED_SOURCE:
			return "Repair game assets" if needs_repair else "Import Smokin’ Guns 1.1 assets"
		ContentSetupFlow.PLANNED:
			return "Repair game assets" if needs_repair else "Smokin’ Guns 1.1 found"
		ContentSetupFlow.DONE:
			return "You’re ready to play"
		ContentSetupFlow.INSPECTING, ContentSetupFlow.PLANNING:
			return "Checking Smokin’ Guns 1.1"
		ContentSetupFlow.IMPORTING:
			return "Importing 1.1 assets"
		ContentSetupFlow.DOWNLOADING:
			return "Downloading Smokin’ Guns 1.1"
		ContentSetupFlow.FAILED:
			match retry_command:
				ContentSetupFlow.COMMAND_DOWNLOAD: return "Download interrupted"
				ContentSetupFlow.COMMAND_INSPECT: return "Couldn’t verify 1.1 assets"
				ContentSetupFlow.COMMAND_PLAN: return "Couldn’t prepare the import"
	return ContentSetupText.title(state)


static func download_offer(host: String, bytes: int) -> String:
	var offer := "Third-party download"
	if not host.is_empty():
		offer += " from " + host
	if bytes > 0:
		offer += " · About %d MB" % ContentSetupText.megabytes(bytes)
	return offer


## `units` is `ContentSetupFlow.unit_progress()`.
static func import_activity(units: Dictionary) -> String:
	if int(units.get("percent", 0)) >= 100:
		return "Verifying imported assets."
	for unit: Dictionary in units.get("running", []):
		if not String(unit.get("map", "")).is_empty():
			return "Preparing maps…"
	if bool(units.get("resuming", false)):
		return "Reusing verified assets…"
	return "Preparing game files…"


## `seen`: needs_repair, rejected, refused, download_offer ("" when none), from_download, units,
## retry_command, reason, windows_install. "" keeps the flow's own message.
static func message(state: String, seen: Dictionary) -> String:
	var needs_repair := bool(seen.get("needs_repair", false))
	var retry_command := String(seen.get("retry_command", ""))
	match state:
		ContentSetupFlow.NEED_SOURCE:
			var text := "Use your 1.1 folder or download the original maps, models, textures and sounds."
			if bool(seen.get("rejected", false)):
				text = "We couldn’t verify the local files. Choose a complete Smokin’ Guns 1.1 folder."
			if needs_repair:
				text = "Some imported assets need repair. Use a Smokin’ Guns 1.1 folder or download the files again."
			if bool(seen.get("refused", false)):
				text = "Choose the folder that contains Smokin’ Guns 1.1."
			var offer := String(seen.get("download_offer", ""))
			if not offer.is_empty():
				text += "\n" + offer
			return text
		ContentSetupFlow.PLANNED:
			if needs_repair:
				return "Reimport assets from Smokin’ Guns 1.1. Your original files and saves stay untouched."
			if bool(seen.get("from_download", false)):
				return "Import maps, models, textures and sounds from your earlier download. No new download needed."
			return "Import maps, models, textures and sounds from your copy.\nYour original files stay untouched."
		ContentSetupFlow.INSPECTING, ContentSetupFlow.PLANNING:
			return "Checking the original game files."
		ContentSetupFlow.DOWNLOADING:
			return "You can cancel. Incomplete downloads start over."
		ContentSetupFlow.IMPORTING:
			return import_activity(seen.get("units", {}))
		ContentSetupFlow.CANCELLING:
			return "Waiting for setup to stop safely."
		ContentSetupFlow.CANCELLED:
			return "Retry to start the download again." if retry_command == ContentSetupFlow.COMMAND_DOWNLOAD \
				else "You can retry. Setup reuses verified work."
		ContentSetupFlow.DONE:
			return "Next time, open Smokin’ Guns from the Start menu." if bool(seen.get("windows_install", false)) \
				else "Next time, open Smokin’ Guns to play."
		ContentSetupFlow.FAILED:
			if retry_command == ContentSetupFlow.COMMAND_INSPECT and seen.get("reason") in \
					["unsupported_source", "source_missing", "archive_missing"]:
				return "Choose a complete, unmodified Smokin’ Guns 1.1 folder or download the original files."
	return ""


## action -> label, for every name in the screen's `ACTIONS`.
static func action_labels(state: String, needs_repair: bool, retry_command: String) -> Dictionary:
	var planned := state == ContentSetupFlow.PLANNED
	var labels := {"choose": "Choose another folder…" if planned else "Use a 1.1 folder…",
		"start": "Import assets", "another": "Choose folder…", "leave": "Close" if state == ContentSetupFlow.DONE else "Exit",
		"restart": "Play Now", "retry": "Retry", "cancel": "Cancelling…" if state == ContentSetupFlow.CANCELLING else "Cancel"}
	if planned and needs_repair:
		labels["start"] = "Repair assets"
	elif state == ContentSetupFlow.CANCELLED and retry_command == ContentSetupFlow.COMMAND_IMPORT:
		labels["retry"] = "Continue import"
	return labels


## "" when nothing in the row is primary: in `need_source` a pressable download offer is.
static func primary(state: String, offer_waiting: bool, can_start: bool, can_restart: bool,
		can_choose_another: bool, can_retry: bool, retry_command: String) -> String:
	if state == ContentSetupFlow.NEED_SOURCE:
		return "" if offer_waiting else "choose"
	if can_start:
		return "start"
	if can_restart:
		return "restart"
	if can_choose_another and (retry_command == ContentSetupFlow.COMMAND_INSPECT or not can_retry):
		return "another"
	return "retry" if can_retry else ""


## No path, detail or log: a reason the text does not know reads "unknown".
static func error_details(reason: String, command: String, exit_code: int) -> String:
	var safe_reason := reason if ContentSetupText.known_reasons().has(reason) else "unknown"
	if reason.begins_with(ContentSetupText.WORKER_FAILED_PREFIX):
		safe_reason = "worker_failed"
	var stage := command
	if stage not in [ContentSetupFlow.COMMAND_DOWNLOAD, ContentSetupFlow.COMMAND_INSPECT,
			ContentSetupFlow.COMMAND_PLAN, ContentSetupFlow.COMMAND_IMPORT]:
		stage = "startup"
	return "Smokin' Guns setup\nStage: %s\nReason: %s\nExit code: %d" % [stage, safe_reason, exit_code]
