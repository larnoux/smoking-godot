# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Lets a hosted server notice that the game which started it is gone. The engine reports only on
## a process's own children, so the server cannot ask about its parent.

const ADDRESS := "127.0.0.1"
const ATTACH_MSEC := 3000

var _listener: TCPServer = null
var _line: StreamPeerTCP = null


## The game's end: the port to give the server, or 0. Never accepted, because the operating
## system completes the connection and drops it with this process.
func open() -> int:
	_listener = TCPServer.new()
	if _listener.listen(0, ADDRESS) != OK:
		_listener = null
		return 0
	return _listener.get_local_port()


## The server's end. Waits, because loopback answers at once unless the game has already gone.
func attach(port: int) -> void:
	_line = StreamPeerTCP.new()
	if _line.connect_to_host(ADDRESS, port) != OK:
		_line.disconnect_from_host()
	var deadline := Time.get_ticks_msec() + ATTACH_MSEC
	while not holds() and _line.get_status() == StreamPeerTCP.STATUS_CONNECTING \
			and Time.get_ticks_msec() < deadline:
		OS.delay_msec(5)


## True until the game's end has gone.
func holds() -> bool:
	if _line == null:
		return false
	_line.poll()
	return _line.get_status() == StreamPeerTCP.STATUS_CONNECTED


func close() -> void:
	if _listener != null:
		_listener.stop()
	_listener = null
