# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The server handles this process started, for the way back to the menu to stop. Static:
## `join_handoff.enter` frees the menu holding one long before the host leaves the match.

static var _hosted_here: Array = []


static func register(handle: RefCounted) -> void:
	if not _hosted_here.has(handle):
		_hosted_here.append(handle)


static func forget(handle: RefCounted) -> void:
	_hosted_here.erase(handle)


static func stop_hosted() -> int:
	var stopped := 0
	for handle: Variant in _hosted_here.duplicate():
		if handle == null:
			continue
		if bool(handle.call("running")):
			handle.call("stop")
			stopped += 1
	_hosted_here.clear()
	return stopped


## Empty unless this process runs the server at that address, so the secret answers no other.
static func secret_for(address: String, port: int) -> PackedByteArray:
	if address != "127.0.0.1" and address != "localhost":
		return PackedByteArray()
	for handle: Variant in _hosted_here:
		if handle != null and int(handle.get("port")) == port and bool(handle.call("running")):
			return handle.get("host_secret")
	return PackedByteArray()


## Believed running, not ever started.
static func hosted_count() -> int:
	return _hosted_here.size()
