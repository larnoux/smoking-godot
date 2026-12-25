# SPDX-License-Identifier: GPL-2.0-or-later
# Source-derived spectator driving: Smokin' Guns v1.1 commit
# 633725a6276cf2ab1be878d37fde0c953e79668a,
#   code/game/g_active.c 672-721 (BUTTON_ATTACK cycles forward, FIRE2 backward, Duel
#     spends FIRE2 on map parts), 724-734 (the upmove press edge leaves a follow),
#     1911-1925 (SpectatorClientEndFrame: SPECTATOR_FOLLOW copies the followed view),
#   code/game/g_cmds.c 895-896 (SetTeam keeps the view angles and origin), 931-946
#     (StopFollowing), 948-974 (ChaseCam_CheckClient: whom a viewer may follow),
#   code/cgame/cg_draw.c 3316-3324 (CG_DrawFollow: "Following <name>").
# Copyright (C) 1999-2005 Id Software, Inc.; 2000-2003 Iron Claw Interactive;
# 2005-2012 Smokin' Guns. GNU GPL version 2 or later; WITHOUT ANY WARRANTY.
extends RefCounted
## The host starts and ends spectating. While active, pass input through handle_input
## and advance the camera once per presented frame using the host's port.
const SpectatorViewCamera = preload("res://scripts/presentation/spectating/spectator_view_camera.gd")
const SpectatorLocalInput = preload("res://scripts/presentation/spectating/spectator_local_input.gd")
const SpectatorState = preload("res://scripts/domain/spectating/spectator_state.gd")
const TeamState = preload("res://scripts/domain/modes/team_state.gd")


## `aim` is `Vector2(yaw, pitch)`; free flight resumes with `velocity` when the follow ends.
class Eye extends RefCounted:
	var position: Vector3
	var aim: Vector2
	var velocity: Vector3

	func _init(at: Vector3, looking: Vector2, carrying: Vector3) -> void:
		position = at
		aim = looking
		velocity = carrying


## What the director asks of its host; the defaults are a host with nothing.
class Port extends RefCounted:
	func state() -> SpectatorState:
		return null

	func viewer_slot() -> int:
		return -1

	## False ends the watch from `advance`.
	func still_watching(_slot: int) -> bool:
		return true

	## Answers `get_camera()`, `get_aim()`, `get_rid()`.
	func viewer_body() -> CharacterBody3D:
		return null

	## Only one of the death view and the spectator view may hold the camera.
	func end_death_view() -> void:
		pass

	func watch_begun(_slot: int) -> void:
		pass

	func roster_size() -> int:
		return 0

	func roster_id(_index: int) -> String:
		return ""

	## Holds `teams` and `duel_part`, both keyed by roster slot.
	func match_replica() -> RefCounted:
		return null

	## Seated, alive and in the world.
	func is_standing(_index: int) -> bool:
		return false

	func follow_eye(_index: int) -> Eye:
		return null

	## False in Duel, where the source spends FIRE2 on map parts (`g_active.c:682-719`).
	func reverse_cycle_bound() -> bool:
		return true

	## Answers `set_spectating` and `set_followed_body`.
	func presenter() -> Object:
		return null

	## Answers `set_followed_id`.
	func hud() -> Object:
		return null


## Presentation only: the authority holds just the fact that the spectator is watching.
var view: SpectatorViewCamera = SpectatorViewCamera.new()
var input: SpectatorLocalInput = SpectatorLocalInput.new()
var port: Port = Port.new()


func _init(host_port: Port = null) -> void:
	if host_port != null:
		port = host_port


## From where the spectator stood and looked: `SetTeam` keeps their view angles and origin
## (`g_cmds.c:895-896`), so the view does not jump.
func begin() -> void:
	var body: CharacterBody3D = port.viewer_body()
	if not is_instance_valid(body):
		return
	var camera: Camera3D = body.get_camera()
	if camera == null:
		return
	port.end_death_view()
	port.watch_begun(port.viewer_slot())
	var aim: Vector2 = body.get_aim()
	input.begin(aim)
	# `owner` puts away the legs; the gun is the presenter's, as the camera knows no match.
	view.begin(camera, camera.global_position, aim,
		{"exclude": [body.get_rid()], "owner": body})
	var presenter: Object = port.presenter()
	if is_instance_valid(presenter):
		presenter.call(&"set_spectating", true)


## Every end of the watch goes through here: half an end, such as a followed body left
## hidden, is worse than none.
func end() -> void:
	view.end()
	_announce_followed("")
	var presenter: Object = port.presenter()
	if is_instance_valid(presenter):
		presenter.call(&"set_spectating", false)
		presenter.call(&"set_followed_body", "")


## Following copies the followed view whole (`g_active.c:1911-1925`); a target no longer
## followable drops the spectator to free flight where the camera is.
func advance(delta: float) -> void:
	var slot: int = port.viewer_slot()
	if not port.still_watching(slot):
		end()
		return
	if slot < 0:
		# No seat, nobody to follow; the jump latch still moves every step.
		var free_up: float = input.up()
		view.jump_pressed(free_up)
		view.advance(input.move(), free_up, input.aim, delta)
		return
	var spectators: SpectatorState = port.state()
	refresh_followable(slot)
	_announce_followed(followed_id(slot))
	# Read once: its latch moves on every call, so a second read would swallow the press
	# (`g_active.c:734`).
	var up: float = input.up()
	var freed: bool = view.jump_pressed(up)
	var target: int = spectators.follow_target(slot)
	if freed and target >= 0:
		# No flight this step: the source copied the followed origin before it stopped following.
		stop_following(slot)
		return
	if target >= 0 and spectators.is_followable(target):
		var eye: Eye = port.follow_eye(target)
		if eye != null:
			var presenter: Object = port.presenter()
			if is_instance_valid(presenter):
				presenter.call(&"set_followed_body", port.roster_id(target))
			view.follow(eye.position, eye.aim, eye.velocity)
			return
	if target >= 0:
		stop_following(slot)
	view.advance(input.move(), up, input.aim, delta)


## True when the event was the spectator's. Attack cycles forward (`g_active.c:672-675`), the `aim`
## control, FIRE2, backward (`:678-721`). Nothing is sent: nobody learns where the spectator looks.
func handle_input(event: InputEvent) -> bool:
	if not view.active:
		return false
	if input.on_input(event):
		if view.attack_pressed(input.attack_held()):
			cycle_follow(1)
		return true
	if event.is_action(&"aim"):
		if event.is_action_pressed(&"aim") and port.reverse_cycle_bound():
			cycle_follow(-1)
		return true
	return false


## `StopFollowing` (`g_cmds.c:931-946`): free flight from where the camera is.
func stop_following(slot: int) -> void:
	port.state().stop_following(slot)
	input.begin(view.aim())
	_announce_followed("")
	var presenter: Object = port.presenter()
	if is_instance_valid(presenter):
		presenter.call(&"set_followed_body", "")


## "" while the spectator flies.
func followed_id(slot: int) -> String:
	var target: int = port.state().follow_target(slot)
	return port.roster_id(target) if target >= 0 else ""


## `ChaseCam_CheckClient` (`g_cmds.c:948-974`): seated, alive, not the viewer, in the viewer's own Duel
## part. Filled for this host's viewer only, as followable is a relation, not a property.
func refresh_followable(viewer: int) -> void:
	var replica: RefCounted = port.match_replica()
	var spectators: SpectatorState = port.state()
	var my_part: int = int(replica.duel_part.get(viewer, 0))
	# A team spectator follows only their own side (`g_cmds.c:955-961`).
	var my_side: int = TeamState.side_of_spectator(int(replica.teams.get(viewer, TeamState.TEAM_FREE)))
	for index: int in port.roster_size():
		var standing: bool = port.is_standing(index)
		var same_part: bool = my_part == 0 or int(replica.duel_part.get(index, 0)) == my_part
		var same_side: bool = my_side == TeamState.TEAM_NONE or int(replica.teams.get(index, TeamState.TEAM_FREE)) == my_side
		spectators.set_followable(index, index != viewer and same_part and same_side and standing)


## `direction`: +1 FIRE, -1 FIRE2.
func cycle_follow(direction: int) -> void:
	var slot: int = port.viewer_slot()
	var spectators: SpectatorState = port.state()
	if slot < 0 or spectators == null:
		return
	refresh_followable(slot)
	spectators.cycle_follow(slot, direction)
	_announce_followed(followed_id(slot))


## Every follow change passes here, for "Following <name>" (`cg_draw.c:3316-3324`).
func _announce_followed(id: String) -> void:
	var hud: Object = port.hud()
	if is_instance_valid(hud) and hud.has_method(&"set_followed_id"):
		hud.call(&"set_followed_id", id)
