# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## What a player types into the Join screen, and what a refused join says back to them.
## Pure: no socket, no node.

const DEFAULT_PORT: int = 27960
const MIN_PORT: int = 1
const MAX_PORT: int = 65535


## `{"ok": bool, "address": String, "port": int, "error": String}`. `error` names the
## wrong part and quotes what the player wrote.
static func parse(typed: String, default_port: int = DEFAULT_PORT) -> Dictionary:
	var text := typed.strip_edges()
	if text.is_empty():
		return _bad("Type the address of a server to join.")
	# A pasted URL would otherwise reach the socket and fail as "could not reach".
	if text.contains("/"):
		return _bad("An address is a host and an optional port, not a link: `%s`." % text)
	if text.contains(" "):
		return _bad("An address cannot contain a space: `%s`." % text)

	var host := text
	var port := default_port
	if text.begins_with("["):
		# Only the bracket form tells an IPv6 literal from a host and a port.
		var close := text.find("]")
		if close < 0:
			return _bad("An address opening with `[` has to close it: `%s`." % text)
		host = text.substr(1, close - 1)
		var rest := text.substr(close + 1)
		if not rest.is_empty():
			if not rest.begins_with(":"):
				return _bad("Only a port may follow `]`: `%s`." % text)
			var read := _port(rest.substr(1), text)
			if not str(read["error"]).is_empty():
				return read
			port = int(read["port"])
	elif text.count(":") > 1:
		# An IPv6 literal with no port; splitting on the last colon would dial another machine.
		host = text
	elif text.count(":") == 1:
		var parts := text.split(":")
		host = parts[0]
		var read := _port(parts[1], text)
		if not str(read["error"]).is_empty():
			return read
		port = int(read["port"])

	if host.strip_edges().is_empty():
		return _bad("There is no host in `%s`." % text)
	return {"ok": true, "address": host, "port": port, "error": ""}


## Every refusal token `dedicated_server` can send, as a player would put it.
const REFUSALS: Dictionary = {
	"protocol_mismatch":
		"That server is running a different version of the game. Both of you need the same build.",
	"build_mismatch":
		"That server is running a different build of the game. Both of you need the same build.",
	"fixture_mismatch":
		"That server is playing a different map from the one this build would load.",
	"server_full": "That server is full. Try again when somebody leaves.",
	"malformed_auth": "The server did not understand this build's join request.",
	"server_shutdown": "The server shut down.",
	"left_match": "You left the match.",
}


## "" when there is nothing to explain. An unknown token is shown, not swallowed.
static func refusal_text(reason: String) -> String:
	var token := reason.strip_edges()
	if token.is_empty():
		return ""
	if REFUSALS.has(token):
		return str(REFUSALS[token])
	# The client's `connect_failed:<engine error>`: nothing answered.
	if token.begins_with("connect_failed"):
		return "No answer from that address. Check the address, and that the server is running."
	return "The server refused the join: %s" % token


static func _port(text: String, whole: String) -> Dictionary:
	var digits := text.strip_edges()
	if digits.is_empty():
		return _bad("There is no port after the colon in `%s`." % whole)
	if not digits.is_valid_int():
		return _bad("The port has to be a number, not `%s`." % digits)
	var value := int(digits)
	if value < MIN_PORT or value > MAX_PORT:
		return _bad("A port is between %d and %d, and `%d` is not." % [MIN_PORT, MAX_PORT, value])
	return {"ok": true, "address": "", "port": value, "error": ""}


static func _bad(why: String) -> Dictionary:
	return {"ok": false, "address": "", "port": 0, "error": why}
