# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Rebuild the injected home scene on return. SceneTree keys multiplayer by path and
## has no removal API, so the next client replaces the existing assignment.

const HostedServers = preload("res://scripts/adapters/network_match/hosted_servers.gd")


## "" on success, else why not, for the connection screen. With no home (no
## `--home-scene=`) the client is left where it is.
static func enter(tree: SceneTree, leaving: Node, home_scene: String) -> String:
	if tree == null:
		return "there is no scene tree to return to"
	if home_scene.is_empty() or not ResourceLoader.exists(home_scene):
		return "This build cannot find the menu."
	var packed: PackedScene = load(home_scene) as PackedScene
	if packed == null:
		return "This build cannot find the menu."
	var menu: Node = packed.instantiate()
	if menu == null:
		return "This build cannot open the menu."
	# A host's own server has no one left to serve. Not in `restore_tree`, whose contract
	# is tree state: a caller reusing only that would leak the server.
	var stopped := HostedServers.stop_hosted()
	if stopped > 0:
		print("[menu] stopped %d server(s) this game had started" % stopped)
	restore_tree(tree)
	tree.root.add_child(menu)
	tree.current_scene = menu
	if leaving != null and leaving != menu:
		# Not now: the caller is usually inside a handler on the node being freed.
		leaving.queue_free()
	return ""


## What a match leaves set: the poll flag (off for the client's own ENet pump), the pause
## and the captured mouse. Separate from `enter`, to be asserted without a scene.
static func restore_tree(tree: SceneTree) -> void:
	if tree == null:
		return
	tree.multiplayer_poll = true
	tree.paused = false
	if DisplayServer.get_name() != "headless":
		MouseCapture.set_mode(Input.MOUSE_MODE_VISIBLE)
