# SPDX-License-Identifier: GPL-2.0-or-later
## Discover UPnP off-thread. Gateway acceptance cannot guarantee delivery.
## Always release on exit because the mapping can outlive the process.
extends RefCounted

## Split by what the host must do next.
enum State {
	OFF,
	DISCOVERING,
	## The external address is public.
	MAPPED,
	## Mapped, but the address cannot be reached from the internet: an overlay VPN is the
	## way round.
	UNROUTABLE,
	## Nothing answered. Forwarding by hand still works.
	UNAVAILABLE,
	## A gateway answered and refused, or gave no usable address; see `reason`.
	FAILED,
}

## Shown in the router's table, where a human may read it.
const DESCRIPTION: String = "smoking"
const PROTOCOL: String = "UDP"
## Permanent: routers honour leases unevenly, and one that expires mid-match is worse than
## `release()`.
const LEASE_SECONDS: int = 0

const UNROUTABLE_EXACT: PackedStringArray = ["", "0.0.0.0", "255.255.255.255"]

## Local IPv4 addresses to try after the default interface. Empty asks
## `IP.get_local_addresses()`; a test supplies its own.
var interfaces: PackedStringArray = PackedStringArray()

var _state: int = State.OFF
var _external_address: String = ""
var _reason: String = ""
var _port: int = 0
var _mapped: bool = false
var _thread: Thread = null
var _mutex: Mutex = Mutex.new()
## Null builds a real `UPNP` on the thread; a test hands in a double.
var gateway: Object = null


## Returns at once. `threaded` false runs inline, for a suite or a headless server.
func begin(port: int, threaded: bool = true) -> void:
	if _state == State.DISCOVERING:
		return
	_port = port
	_set_state(State.DISCOVERING, "", "")
	if not threaded:
		_work()
		return
	_thread = Thread.new()
	var started: Error = _thread.start(_work)
	if started != OK:
		_thread = null
		_work()


## Safe to call more than once, and without `begin`.
func release() -> void:
	if _thread != null:
		if _thread.is_started():
			_thread.wait_to_finish()
		_thread = null
	if not _mapped:
		_set_state(State.OFF, "", "")
		return
	_mapped = false
	var device: Object = gateway
	if device != null and device.has_method("delete_port_mapping"):
		device.delete_port_mapping(_port, PROTOCOL)
	_set_state(State.OFF, "", "")


## Blocks. Only a test and a shutdown want this.
func join() -> void:
	if _thread != null and _thread.is_started():
		_thread.wait_to_finish()
		_thread = null


func state() -> int:
	_mutex.lock()
	var value: int = _state
	_mutex.unlock()
	return value


## Also set for UNROUTABLE: seeing the `100.x` address is what makes the explanation land.
func external_address() -> String:
	_mutex.lock()
	var value: String = _external_address
	_mutex.unlock()
	return value


func reason() -> String:
	_mutex.lock()
	var value: String = _reason
	_mutex.unlock()
	return value


## The exit path reads this, not the state: UNROUTABLE still owns a mapping.
func has_mapping() -> bool:
	return _mapped


func state_name(value: int = -1) -> String:
	var at: int = state() if value < 0 else value
	match at:
		State.OFF:
			return "off"
		State.DISCOVERING:
			return "discovering"
		State.MAPPED:
			return "mapped"
		State.UNROUTABLE:
			return "unroutable"
		State.UNAVAILABLE:
			return "unavailable"
		State.FAILED:
			return "failed"
	return "unknown"


## Never phrased as a promise.
func summary() -> String:
	var at: int = state()
	match at:
		State.OFF:
			return "port mapping off"
		State.DISCOVERING:
			return "asking the router to open UDP %d..." % _port
		State.MAPPED:
			return "router mapped UDP %d; friends connect to %s:%d" % [_port, external_address(), _port]
		State.UNROUTABLE:
			return "router mapped UDP %d, but %s cannot be reached from the internet: %s" % [_port, external_address(), reason()]
		State.UNAVAILABLE:
			return "no UPnP router answered; forward UDP %d by hand" % _port
		State.FAILED:
			return "the router refused to open UDP %d (%s); forward it by hand" % [_port, reason()]
	return "unknown"


## The UNROUTABLE rule, pure so it is testable: a wrong answer here looks like a working
## green state and a friend who cannot connect.
static func is_public_address(address: String) -> bool:
	var trimmed: String = address.strip_edges()
	if UNROUTABLE_EXACT.has(trimmed):
		return false
	# Only the named unreachable IPv6 ranges are refused; others are let through.
	if trimmed.contains(":"):
		var lower: String = trimmed.to_lower()
		if lower == "::" or lower == "::1":
			return false
		# fe80::/10 link-local, fc00::/7 unique-local.
		if lower.begins_with("fe8") or lower.begins_with("fe9") or lower.begins_with("fea") or lower.begins_with("feb"):
			return false
		if lower.begins_with("fc") or lower.begins_with("fd"):
			return false
		return true
	var parts: PackedStringArray = trimmed.split(".")
	if parts.size() != 4:
		return false
	var octets: Array[int] = []
	for part in parts:
		if part.is_empty() or not part.is_valid_int():
			return false
		var value: int = part.to_int()
		if value < 0 or value > 255:
			return false
		octets.append(value)
	# 0.0.0.0/8 this network, 127.0.0.0/8 loopback.
	if octets[0] == 0 or octets[0] == 127:
		return false
	# 10.0.0.0/8 private.
	if octets[0] == 10:
		return false
	# 172.16.0.0/12 private.
	if octets[0] == 172 and octets[1] >= 16 and octets[1] <= 31:
		return false
	# 192.168.0.0/16 private.
	if octets[0] == 192 and octets[1] == 168:
		return false
	# 100.64.0.0/10, RFC 6598 carrier-grade NAT: a gateway returns it after a real mapping.
	if octets[0] == 100 and octets[1] >= 64 and octets[1] <= 127:
		return false
	# 169.254.0.0/16 link-local, which is what a machine picks when DHCP failed.
	if octets[0] == 169 and octets[1] == 254:
		return false
	# 224.0.0.0/4 multicast and everything above it.
	if octets[0] >= 224:
		return false
	return true


## Carrier-grade NAT and a second router in the building need different advice: only the
## second is fixed by forwarding on the outer router.
static func unroutable_reason(address: String) -> String:
	var parts: PackedStringArray = address.strip_edges().split(".")
	if parts.size() == 4 and parts[0].is_valid_int() and parts[1].is_valid_int():
		var first: int = parts[0].to_int()
		var second: int = parts[1].to_int()
		if first == 100 and second >= 64 and second <= 127:
			return "your provider puts you behind its own NAT (%s), which a forwarded port cannot reach past - use a VPN overlay" % address
		if first == 10 or (first == 172 and second >= 16 and second <= 31) or (first == 192 and second == 168):
			return "this router is itself behind another one (%s): forward UDP the same way on the outer router, or use a VPN overlay" % address
	return "the address the router gave us (%s) is not one the internet can route - use a VPN overlay" % address


## Runs on the thread. It publishes only through `_set_state`, which holds the mutex.
func _work() -> void:
	var device: Object = gateway
	if device == null:
		device = UPNP.new()
		gateway = device

	var found: int = _discover(device)
	if found != UPNP.UPNP_RESULT_SUCCESS or int(device.get_device_count()) <= 0:
		# UPnP switched off and a blocked SSDP reply look the same; neither is an error.
		var why: String = _result_text(device, found) if found != UPNP.UPNP_RESULT_SUCCESS else "no gateway offered a mapping"
		_set_state(State.UNAVAILABLE, "", why)
		return

	var added: int = int(device.add_port_mapping(_port, _port, DESCRIPTION, PROTOCOL, LEASE_SECONDS))
	if added != UPNP.UPNP_RESULT_SUCCESS:
		_set_state(State.FAILED, "", _result_text(device, added))
		return
	_mapped = true

	var address: String = str(device.query_external_address()).strip_edges()
	if address.is_empty():
		# The mapping is real, so `release()` still has work to do.
		_set_state(State.FAILED, "", "the router would not say what our public address is")
		return
	if not is_public_address(address):
		_set_state(State.UNROUTABLE, address, unroutable_reason(address))
		return
	_set_state(State.MAPPED, address, "")


## The default interface often is not the router's on a desktop with virtual adapters, so
## each routable local address is tried until one finds a gateway. Returns the last result.
func _discover(device: Object) -> int:
	var found: int = int(device.discover())
	if found == UPNP.UPNP_RESULT_SUCCESS and int(device.get_device_count()) > 0:
		return found
	if not device.has_method("set_discover_multicast_if"):
		return found
	for address in _candidate_interfaces():
		device.set_discover_multicast_if(address)
		found = int(device.discover())
		if found == UPNP.UPNP_RESULT_SUCCESS and int(device.get_device_count()) > 0:
			return found
	# Leave the interface unset rather than pinned to the last thing that failed.
	device.set_discover_multicast_if("")
	return found


## 169.254 addresses belong to stub or disconnected adapters and fail to bind
## (WSAEADDRNOTAVAIL).
func _candidate_interfaces() -> PackedStringArray:
	if not interfaces.is_empty():
		return interfaces
	var candidates: PackedStringArray = PackedStringArray()
	for address in IP.get_local_addresses():
		if address.contains(":") or address.begins_with("127.") or address.begins_with("169.254."):
			continue
		candidates.append(address)
	return candidates


func _set_state(value: int, address: String, why: String) -> void:
	_mutex.lock()
	_state = value
	_external_address = address
	_reason = why
	_mutex.unlock()


## Unnamed results fall through to the number: a number beats a wrong guess.
func _result_text(device: Object, result: int) -> String:
	if device != null and device.has_method("result_text"):
		return str(device.result_text(result))
	match result:
		UPNP.UPNP_RESULT_NOT_AUTHORIZED:
			return "the router refused: UPnP is switched off or restricted"
		UPNP.UPNP_RESULT_NO_GATEWAY:
			return "no internet gateway was found"
		UPNP.UPNP_RESULT_NO_DEVICES:
			return "no UPnP device answered"
		UPNP.UPNP_RESULT_CONFLICT_WITH_OTHER_MAPPING, UPNP.UPNP_RESULT_CONFLICT_WITH_OTHER_MECHANISM:
			return "another mapping already holds that port"
		UPNP.UPNP_RESULT_NO_PORT_MAPS_AVAILABLE:
			return "the router has no mapping slots left"
		UPNP.UPNP_RESULT_HTTP_ERROR, UPNP.UPNP_RESULT_SOCKET_ERROR:
			return "the router could not be reached"
		UPNP.UPNP_RESULT_INVALID_GATEWAY:
			return "the gateway that answered is not one we can use"
	return "UPnP result %d" % result
