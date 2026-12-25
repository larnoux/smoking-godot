# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Starts the dedicated server as a child process for Create Server, in the `--` words its
## `configure_from_args` reads. The caller owns `stop()`; a child left behind ends itself.

const ContentBoot := preload("res://scripts/adapters/content/content_boot.gd")
const ContentServices := preload("res://scripts/adapters/content/content_services.gd")
const HostCredential := preload("res://scripts/adapters/network_match/host_credential.gd")
const HostedServers := preload("res://scripts/adapters/network_match/hosted_servers.gd")
const HostTether := preload("res://scripts/adapters/network_match/host_tether.gd")

const SERVER_SCENE := "res://scenes/network_match/server.tscn"
const SERVER_CONSOLE_SCENE := "res://scenes/network_match/server_console.tscn"

const BootFlags := preload("res://scripts/domain/network_match/boot_flags.gd")
const BOOT_SERVER_FLAG := BootFlags.DEDICATED_SERVER
const BOOT_CONSOLE_FLAG := BootFlags.SERVER_CONSOLE


## "" for an ordinary game start. Pure, so `arguments()`'s output can be fed back in a test.
static func boot_scene_for_args(arguments: PackedStringArray) -> String:
	if arguments.has(BOOT_SERVER_FLAG):
		return SERVER_SCENE
	if arguments.has(BOOT_CONSOLE_FLAG):
		return SERVER_CONSOLE_SCENE
	return ""

## The one place the argument spelling lives, in `configure_from_args` order.
const FLAGS: Dictionary = {
	"port": "--port=",
	"host_tether": "--host-tether=",
	"max_clients": "--max-clients=",
	"bots": "--bots=",
	"seed": "--seed=",
	"frag_limit": "--frag-limit=",
	"score_limit": "--score-limit=",
	"duel_limit": "--duel-limit=",
	"time_limit": "--time-limit=",
	"fixture": "--fixture=",
	"gametype": "--gametype=",
	"difficulty": "--difficulty=",
	"bot_explore": "--bot-explore=",
	"bot_plans": "--bot-plans=",
	"bind": "--bind=",
	"loadout": "--loadout=",
	"friendly_fire": "--friendly-fire=",
	"voting": "--voting=",
	"br_teamrole": "--br-teamrole=",
	"br_respawns": "--br-respawns=",
	"br_tickets": "--br-tickets=",
	"br_wave_seconds": "--br-wave-seconds=",
	"movement_model": "--movement-model=",
	"velocity_step_msec": "--velocity-step-msec=",
}

var pid: int = -1
var port: int = 0
## Never logged and never an argument. `HostedServers.secret_for` gives it to this game's client.
var host_secret := PackedByteArray()
var _tether: HostTether = null


## Pure. `content_store` ("" on the development resolver) is passed on so the child runs on
## the same store; a shipped child without it has no content and says nothing.
static func arguments(config: Dictionary, project_path: String,
		content_store: String = "") -> PackedStringArray:
	var built := PackedStringArray(["--headless"])
	if not project_path.is_empty():
		built.append_array(["--path", project_path])
	# Editor only: an exported build aborts on `--scene` and is redirected by the boot flag.
	if not project_path.is_empty():
		built.append_array(["--scene", SERVER_SCENE])
	built.append("--")
	built.append(BOOT_SERVER_FLAG)
	if not content_store.is_empty():
		built.append(ContentBoot.STORE_ARGUMENT + "=" + content_store)
	built.append_array(user_arguments(config))
	return built


## The in-process console feeds these to `configure_from_args`: the `@export` names differ.
## An unset key is absent, never empty: `--gametype=` is taken literally.
static func user_arguments(config: Dictionary) -> PackedStringArray:
	var built := PackedStringArray()
	for key: Variant in FLAGS:
		if config.has(key):
			built.append("%s%s" % [FLAGS[key], config[key]])
	return built


## "" on success, else why not, for the screen.
func start(config: Dictionary) -> String:
	if pid > 0:
		return "A server is already running from this game."
	var executable := OS.get_executable_path()
	if executable.is_empty():
		return "This build cannot find its own executable to start a server with."
	var project := ProjectSettings.globalize_path("res://") if OS.has_feature("editor") else ""
	var wanted: Dictionary = config.duplicate()
	port = int(wanted.get("port", 0))
	if port < 1 or port > 65535:
		return "A server needs a port between 1 and 65535."
	_tether = HostTether.new()
	var tether_port := _tether.open()
	if tether_port > 0:
		wanted["host_tether"] = tether_port
	host_secret = HostCredential.mint()
	HostCredential.put_in_environment(host_secret)
	var started := OS.create_process(executable,
		arguments(wanted, project, ContentServices.store_root()))
	HostCredential.clear_environment()
	if started <= 0:
		_let_go()
		return "The server would not start. See the log beside the game."
	pid = started
	HostedServers.register(self)
	return ""


## Asked, not assumed: the child may have died.
func running() -> bool:
	return pid > 0 and OS.is_process_running(pid)


## Safe when nothing runs, and twice.
func stop() -> void:
	if pid > 0 and OS.is_process_running(pid):
		OS.kill(pid)
	pid = -1
	_let_go()
	HostedServers.forget(self)


func _let_go() -> void:
	host_secret = PackedByteArray()
	if _tether != null:
		_tether.close()
	_tether = null
