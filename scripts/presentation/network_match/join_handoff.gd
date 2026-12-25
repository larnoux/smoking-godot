# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Enter the network client through the same state as launcher arguments. Pass the
## home scene explicitly so menu_return.gd can restart it without a circular import.

const CLIENT_SCENE := "res://scenes/network_match/client.tscn"
const HostedServers = preload("res://scripts/adapters/network_match/hosted_servers.gd")
const Protocol = preload("res://scripts/adapters/network_match/net_protocol.gd")


## Connects nothing, so it can be asserted without a socket. An empty `home_scene` leaves
## the client's own. It guards a renamed `@export`, which would quietly dial 127.0.0.1.
static func configure(client: Node, target: Dictionary, player_name: String, home_scene: String = "") -> String:
	if client == null:
		return "no client to configure"
	if not bool(target.get("ok", false)):
		return str(target.get("error", "that is not an address"))
	for wanted: String in ["read_command_line", "address", "port", "player_name", "autoconnect", "home_scene", "host_secret"]:
		if not _has_property(client, wanted):
			return "the client has no `%s`; it was renamed or retyped" % wanted
	client.set("read_command_line", false)
	client.set("address", str(target["address"]))
	client.set("port", int(target["port"]))
	client.set("autoconnect", true)
	client.set("host_secret", HostedServers.secret_for(str(target["address"]), int(target["port"])))
	if not home_scene.is_empty():
		client.set("home_scene", home_scene)
	# The server's own rule, for the client's logs and screenshot names. Padding alone, or
	# a slot's own spelling, leaves the client's default.
	var chosen := Protocol.sanitize_player_name(player_name)
	if not chosen.is_empty():
		client.set("player_name", chosen)
	return ""


## "" on success, else why not, in words for the join screen's status row.
static func enter(tree: SceneTree, target: Dictionary, player_name: String, home_scene: String = "",
		hd_connection: bool = false) -> String:
	if tree == null:
		return "there is no scene tree to hand over"
	var packed: PackedScene = load(CLIENT_SCENE) as PackedScene
	if packed == null:
		return "This build cannot find the network client."
	var client: Node = packed.instantiate()
	var trouble := configure(client, target, player_name, home_scene)
	if not trouble.is_empty():
		client.free()
		return trouble
	var leaving: Node = tree.current_scene
	client.set("hd_connection", hd_connection)
	tree.root.add_child(client)
	tree.current_scene = client
	if leaving != null and leaving != client:
		# Not now: the menu button that started this is still inside its `pressed` dispatch.
		leaving.queue_free()
	return ""


static func _has_property(node: Node, name: String) -> bool:
	for property: Dictionary in node.get_property_list():
		if str(property["name"]) == name:
			return true
	return false
