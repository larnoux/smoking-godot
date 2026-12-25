# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## This machine's addresses as Create Server offers them: best first, each labelled.

const KIND_OVERLAY := "overlay"
const KIND_LAN := "lan"
const KIND_PUBLIC := "public"
## 100.64/10 that is the provider's NAT: nobody outside can reach it.
const KIND_CARRIER := "carrier"

## Matched case-insensitively against the interface's names. Exit-node VPNs (NordLynx is
## WireGuard underneath) are absent because nothing can dial into them.
const OVERLAY_INTERFACES: Array[String] = ["tailscale", "zerotier", "nebula", "hamachi",
	"radmin", "netmaker", "tinc"]

## What Windows gives an adapter that found no DHCP server; never offered.
const LINK_LOCAL_PREFIX := "169.254."


## Best first: `{"address", "kind", "label"}`.
static func local_address_entries() -> Array[Dictionary]:
	return judge(IP.get_local_interfaces())


static func local_addresses() -> Array[String]:
	var found: Array[String] = []
	for entry: Dictionary in local_address_entries():
		found.append(str(entry["address"]))
	return found


## Over `IP.get_local_interfaces()`'s shape; pure, so other machines can be asserted.
static func judge(interfaces: Array) -> Array[Dictionary]:
	var overlay: Dictionary = {}
	var usable: Array[String] = []
	var holds_private := false
	for interface: Variant in interfaces:
		var described: Dictionary = interface as Dictionary
		if described == null:
			continue
		var named := _is_overlay_interface(described)
		for held: Variant in described.get("addresses", []) as Array:
			var address := str(held)
			if not _is_offerable(address):
				continue
			if not usable.has(address):
				usable.append(address)
			if named:
				overlay[address] = true
			if _is_private(address):
				holds_private = true

	var entries: Array[Dictionary] = []
	for address: String in usable:
		var kind := _kind_of(address, overlay.has(address), holds_private)
		entries.append({"address": address, "kind": kind,
			"label": "%s  %s" % [address, _suffix_for(kind)]})
	entries.sort_custom(func(first: Dictionary, second: Dictionary) -> bool:
		var left := _rank(str(first["kind"]), str(first["address"]))
		var right := _rank(str(second["kind"]), str(second["address"]))
		if left != right:
			return left < right
		return str(first["address"]) < str(second["address"]))
	return entries


## No IPv6: a colon would make `join_target.parse`'s `host:port` ambiguous.
static func _is_offerable(address: String) -> bool:
	return not address.is_empty() and not address.contains(":") \
		and not address.begins_with("127.") and not address.begins_with(LINK_LOCAL_PREFIX)


static func _is_overlay_interface(described: Dictionary) -> bool:
	var names := "%s %s" % [str(described.get("friendly", "")), str(described.get("name", ""))]
	var lowered := names.to_lower()
	for hint: String in OVERLAY_INTERFACES:
		if lowered.contains(hint):
			return true
	return false


static func _kind_of(address: String, on_overlay_adapter: bool, holds_private: bool) -> String:
	if on_overlay_adapter:
		return KIND_OVERLAY
	if _is_private(address):
		return KIND_LAN
	if _is_cgnat(address):
		# With a private address in hand a router does the NAT, so an unnamed 100.64/10 is an
		# overlay; without one it is the carrier's own NAT.
		return KIND_OVERLAY if holds_private else KIND_CARRIER
	return KIND_PUBLIC


static func address_kind(address: String) -> String:
	for entry: Dictionary in local_address_entries():
		if str(entry["address"]) == address:
			return str(entry["kind"])
	return KIND_PUBLIC


static func address_label(address: String) -> String:
	for entry: Dictionary in local_address_entries():
		if str(entry["address"]) == address:
			return str(entry["label"])
	return address


static func _suffix_for(kind: String) -> String:
	match kind:
		KIND_OVERLAY:
			return "(VPN overlay - works from anywhere)"
		KIND_LAN:
			return "(this network only)"
		KIND_CARRIER:
			return "(your provider's NAT - others cannot reach this)"
	return "(public address)"


## 10/8, 172.16/12 and 192.168/16.
static func _is_private(address: String) -> bool:
	if address.begins_with("192.168.") or address.begins_with("10."):
		return true
	return _in_second_octet(address, "172", 16, 31)


## 100.64.0.0/10, RFC 6598.
static func _is_cgnat(address: String) -> bool:
	return _in_second_octet(address, "100", 64, 127)


static func _in_second_octet(address: String, first: String, low: int, high: int) -> bool:
	var parts: PackedStringArray = address.split(".")
	if parts.size() != 4 or parts[0] != first or not parts[1].is_valid_int():
		return false
	var second := int(parts[1])
	return second >= low and second <= high


## Overlay first: it is the one reachable from elsewhere.
static func _rank(kind: String, address: String) -> int:
	match kind:
		KIND_OVERLAY:
			return 0
		KIND_LAN:
			return 1 if address.begins_with("192.168.") else 2
		KIND_CARRIER:
			return 4
	return 3
