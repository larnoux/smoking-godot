# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## What a player types into the Join screen inside a web page. A page can open WebSockets alone,
## and a secure page only secure ones, so an installed game's plain host:port is out of its reach.

const JoinTarget = preload("res://scripts/domain/network_match/join_target.gd")

const PORTS := {"wss://": 443, "ws://": 80}
const WHY_NOT := "A browser reaches only servers whose address starts with wss://. For `%s` you need the installed game."


## The shape of `join_target.gd`'s `parse`; `address` keeps its scheme, as `web_socket_link.gd` dials it.
static func parse(typed: String, page_is_secure: bool) -> Dictionary:
	var text := typed.strip_edges()
	if text.is_empty():
		return _bad("Choose this site's match, or type the address of a server.")
	for scheme: String in PORTS:
		if not text.to_lower().begins_with(scheme):
			continue
		if scheme == "ws://" and page_is_secure:
			return _bad("This page is secure, so the server has to be too: the address must start with wss://.")
		var target := JoinTarget.parse(text.substr(scheme.length()).trim_suffix("/"), PORTS[scheme])
		if bool(target["ok"]):
			var host := str(target["address"])
			target["address"] = scheme + ("[%s]" % host if host.contains(":") else host)
		return target
	return _bad(WHY_NOT % text)


static func _bad(why: String) -> Dictionary:
	return {"ok": false, "address": "", "port": 0, "error": why}
