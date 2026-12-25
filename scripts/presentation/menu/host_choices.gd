# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The maps a mode can play and the addresses this machine can be reached at, shared by the
## menu app and the server console so both screens draw from the same facts. Read afresh on
## every call: an archive can be staged, or a network come and go, while a menu is open.

const MapCatalogue = preload("res://scripts/domain/maps/map_catalogue.gd")
const MapCatalogueSource = preload("res://scripts/adapters/maps/map_catalogue_source.gd")
const HostAddresses = preload("res://scripts/adapters/network_match/host_addresses.gd")
const ModeChoice = preload("res://scripts/domain/match/mode_choice.gd")

const TEST_WORLDS_SETTING := "developer.show_options"


## In catalogue order (`UI_SortMapInfos`). An unplayable world is listed disabled with its
## reason, where the original silently omits a map whose archive is missing.
static func maps(mode: String = "", test_worlds: bool = false) -> Array[Dictionary]:
	var choices: Array[Dictionary] = []
	for item: MapCatalogue.Entry in MapCatalogueSource.shared().offered(test_worlds):
		if not ModeChoice.offers(item.id, mode):
			continue
		var label: String = item.label()
		if item.is_box():
			label += " (test world)"
		elif not item.playable:
			label += " - " + item.reason_text()
		choices.append({
			"id": item.id,
			"label": label,
			"enabled": item.playable,
			"detail": map_detail(item),
			"notice": item.reason_text(),
			"picture": item.levelshot_path,
		})
	return choices


static func kept_or(choices: Array[Dictionary], kept: String, otherwise: String) -> String:
	for choice: Dictionary in choices:
		if str(choice["id"]) == kept and bool(choice["enabled"]):
			return kept
	return otherwise


static func selected(choices: Array[Dictionary], wanted: String) -> String:
	var default_id: String = MapCatalogueSource.shared().default_id()
	var fallback: String = ""
	for choice: Dictionary in choices:
		var id: String = str(choice["id"])
		if id == wanted:
			return wanted
		if bool(choice["enabled"]) and (fallback.is_empty() or id == default_id):
			fallback = id
	return fallback


## From the map's own `.cfg` block; a map that ships no description says so, never invented prose.
static func map_detail(item: MapCatalogue.Entry) -> String:
	var parts: Array[String] = [item.label()]
	if not item.author.is_empty():
		parts.append("by %s" % item.author)
	if item.is_box():
		parts.append("A diagnostic world of boxes. It loads instantly and needs no private asset.")
	elif item.description.is_empty():
		parts.append("No description shipped with this map (%s)." % item.archive)
	else:
		parts.append("\n".join(item.description))
	return "\n".join(parts)


## Each labelled with what it is good for, as no ordering suits both a LAN and a remote game.
## No address is one disabled entry saying so; an empty picker reads as a broken screen.
static func addresses() -> Array[Dictionary]:
	var choices: Array[Dictionary] = []
	for held: String in HostAddresses.local_addresses():
		choices.append({"id": held, "label": HostAddresses.address_label(held), "enabled": true})
	if choices.is_empty():
		choices.append({"id": "", "label": "No network address on this machine",
			"enabled": false,
			"notice": "The server will still start, but only this machine can reach it."})
	return choices
