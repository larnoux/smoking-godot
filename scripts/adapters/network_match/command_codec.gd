# SPDX-License-Identifier: GPL-2.0-or-later
## A client's command batch (`MSG_COMMANDS`), packed by hand: the buttons and the aim byte, the
## gun lead, a dynamic command's stock angle, and the render tick lag compensation rewinds to.
extends RefCounted

const Command = preload("res://scripts/domain/participants/participant_command.gd")
const WireCommon = preload("res://scripts/adapters/network_match/wire_common.gd")

const MSG_COMMANDS: int = WireCommon.MSG_COMMANDS
const MAX_U32: int = WireCommon.MAX_U32

const BUTTON_JUMP: int = 1
const BUTTON_CROUCH: int = 2
const BUTTON_WALK: int = 4
const BUTTON_PRIMARY: int = 8
const BUTTON_ALTERNATE: int = 16
const BUTTON_RELOAD: int = 32
## Lean takes only the three keyboard values, so two bits; both set refuses the batch.
const BUTTON_LEAN_LEFT: int = 64
const BUTTON_LEAN_RIGHT: int = 128
const AIM_FLAG_V2: int = 1
const AIM_FLAG_ADS: int = 2
## The source's BUTTON_ACTIVATE (taking over a Gatling); the button byte is full.
const AIM_FLAG_USE: int = 4
## The source's BUTTON_USE_HOLDABLE (the Sharps scope); the button byte is full.
const AIM_FLAG_HOLDABLE: int = 8
## Always with AIM_FLAG_V2; the command then carries its stock angle.
const AIM_FLAG_DYNAMIC: int = 16
const AIM_FLAG_ALLOWED: int = AIM_FLAG_V2 | AIM_FLAG_ADS | AIM_FLAG_USE | AIM_FLAG_HOLDABLE | AIM_FLAG_DYNAMIC
## i16 per axis in hundredths of a degree: +-327.67 degrees, error at most 0.005 degrees.
const DYNAMIC_STOCK_SCALE: float = Command.STOCK_WIRE_SCALE
const DYNAMIC_STOCK_BYTES: int = 4
## One f32 ULP at the box edge may round outward; only that is normalized before the
## domain's strict bound.
const LEAD_WIRE_TOLERANCE: float = 0.00000003

const MAX_COMMANDS_PER_BATCH: int = 8
const COMMAND_BYTES: int = 26
## Fixed point: a sixteenth of a tick, and room in the u32 for 51 days of ticks.
const RENDER_TICK_FRACTION_BITS: int = 4
const RENDER_TICK_SCALE: float = 16.0


## The newest command and the few before it, so one lost packet rarely costs intent.
## `render_tick` is the fractional server tick the client drew others at for the newest
## command; lag compensation rewinds shots to it.
static func encode_commands(newest_seq: int, commands: Array, render_tick: float) -> PackedByteArray:
	var buffer := StreamPeerBuffer.new()
	buffer.put_u8(MSG_COMMANDS)
	buffer.put_u32(clampi(newest_seq, 0, MAX_U32))
	var fixed: float = floorf(render_tick * RENDER_TICK_SCALE) if is_finite(render_tick) else 0.0
	buffer.put_u32(int(clampf(fixed, 0.0, float(MAX_U32))))
	var count: int = mini(commands.size(), MAX_COMMANDS_PER_BATCH)
	buffer.put_u8(count)
	for index: int in range(commands.size() - count, commands.size()):
		var command: RefCounted = commands[index]
		buffer.put_float(command.move.x)
		buffer.put_float(command.move.y)
		buffer.put_float(command.aim_yaw)
		buffer.put_float(command.aim_pitch)
		buffer.put_u8(_pack_buttons(command))
		var dynamic: bool = command.aim_mode == Command.AIM_DYNAMIC
		buffer.put_u8((AIM_FLAG_V2 if command.aim_mode == Command.AIM_V2 or dynamic else 0) | (AIM_FLAG_DYNAMIC if dynamic else 0) | (AIM_FLAG_ADS if command.ads_held else 0) | (AIM_FLAG_USE if command.use_held else 0) | (AIM_FLAG_HOLDABLE if command.holdable_held else 0))
		buffer.put_float(command.gun_lead.x)
		buffer.put_float(command.gun_lead.y)
		if dynamic:
			buffer.put_16(Command.wire_stock_units(command.stock.x))
			buffer.put_16(Command.wire_stock_units(command.stock.y))
	return buffer.data_array


## Commands in sequence order. `render_tick` is the whole tick of `render_time`. One invalid
## command refuses the whole batch.
static func decode_commands(bytes: PackedByteArray) -> Dictionary:
	var failure := {"ok": false, "error": "", "newest_seq": -1, "render_tick": 0, "render_time": 0.0, "commands": []}
	if bytes.size() < 10 or bytes[0] != MSG_COMMANDS:
		failure.error = "not_commands"
		return failure
	var buffer := StreamPeerBuffer.new()
	buffer.data_array = bytes
	buffer.seek(1)
	var newest_seq: int = buffer.get_u32()
	var render_fixed: int = buffer.get_u32()
	var render_tick: int = render_fixed >> RENDER_TICK_FRACTION_BITS
	var render_time: float = float(render_fixed) / RENDER_TICK_SCALE
	var count: int = buffer.get_u8()
	if count < 1 or count > MAX_COMMANDS_PER_BATCH or count > newest_seq + 1:
		failure.error = "invalid_count"
		return failure
	# Between all-plain and all-dynamic; every byte must be read.
	if bytes.size() < 10 + count * COMMAND_BYTES or bytes.size() > 10 + count * (COMMAND_BYTES + DYNAMIC_STOCK_BYTES):
		failure.error = "invalid_length"
		return failure
	var commands: Array[RefCounted] = []
	for index: int in count:
		if buffer.get_available_bytes() < COMMAND_BYTES:
			failure.error = "invalid_length"
			return failure
		var data := {
			"schema_version": Command.SCHEMA_VERSION,
			"sequence": newest_seq - (count - 1 - index),
			"move_x": buffer.get_float(),
			"move_y": buffer.get_float(),
			"aim_yaw": buffer.get_float(),
			"aim_pitch": buffer.get_float(),
		}
		var buttons: int = buffer.get_u8()
		if (buttons & BUTTON_LEAN_LEFT) != 0 and (buttons & BUTTON_LEAN_RIGHT) != 0:
			failure.error = "invalid_buttons"
			return failure
		data["lean"] = _lean_from_buttons(buttons)
		data["jump_held"] = (buttons & BUTTON_JUMP) != 0
		data["crouch_held"] = (buttons & BUTTON_CROUCH) != 0
		data["walk_held"] = (buttons & BUTTON_WALK) != 0
		data["primary_held"] = (buttons & BUTTON_PRIMARY) != 0
		data["alternate_held"] = (buttons & BUTTON_ALTERNATE) != 0
		data["reload_held"] = (buttons & BUTTON_RELOAD) != 0
		var aim_flags: int = buffer.get_u8()
		if (aim_flags & ~AIM_FLAG_ALLOWED) != 0:
			failure.error = "invalid_aim_flags"
			return failure
		var dynamic: bool = (aim_flags & AIM_FLAG_DYNAMIC) != 0
		if dynamic and (aim_flags & AIM_FLAG_V2) == 0:
			failure.error = "invalid_aim_flags"
			return failure
		data["aim_mode"] = Command.AIM_DYNAMIC if dynamic else Command.AIM_V2 if (aim_flags & AIM_FLAG_V2) != 0 else Command.AIM_VANILLA
		data["ads_held"] = (aim_flags & AIM_FLAG_ADS) != 0
		data["use_held"] = (aim_flags & AIM_FLAG_USE) != 0
		data["holdable_held"] = (aim_flags & AIM_FLAG_HOLDABLE) != 0
		data["gun_lead_yaw"] = buffer.get_float()
		data["gun_lead_pitch"] = buffer.get_float()
		if dynamic:
			if buffer.get_available_bytes() < DYNAMIC_STOCK_BYTES:
				failure.error = "invalid_length"
				return failure
			# The expression `ParticipantCommand.wire_stock` rounds with: exact to the bit.
			data["stock_yaw"] = float(buffer.get_16()) / DYNAMIC_STOCK_SCALE
			data["stock_pitch"] = float(buffer.get_16()) / DYNAMIC_STOCK_SCALE
		var lead_mode: int = int(data["aim_mode"])
		for entry: Array in [["gun_lead_yaw", Command.lead_limit_yaw(lead_mode)], ["gun_lead_pitch", Command.lead_limit_pitch(lead_mode)]]:
			var key: String = entry[0]
			var limit: float = entry[1]
			var value: float = float(data[key])
			if is_finite(value) and absf(value) > limit and absf(value) <= limit + LEAD_WIRE_TOLERANCE:
				data[key] = signf(value) * limit
		var error: String = Command.dictionary_validation_error(data)
		if not error.is_empty():
			failure.error = error
			return failure
		commands.append(Command.from_dictionary(data))
	if buffer.get_available_bytes() != 0:
		failure.error = "invalid_length"
		return failure
	return {"ok": true, "error": "", "newest_seq": newest_seq, "render_tick": render_tick, "render_time": render_time, "commands": commands}


static func _pack_buttons(command: RefCounted) -> int:
	var bits: int = 0
	if command.jump_held: bits |= BUTTON_JUMP
	if command.crouch_held: bits |= BUTTON_CROUCH
	if command.walk_held: bits |= BUTTON_WALK
	if command.primary_held: bits |= BUTTON_PRIMARY
	if command.alternate_held: bits |= BUTTON_ALTERNATE
	if command.reload_held: bits |= BUTTON_RELOAD
	# The direction, not the fraction: the server walks its lean out from the held direction.
	if command.lean < 0.0: bits |= BUTTON_LEAN_LEFT
	elif command.lean > 0.0: bits |= BUTTON_LEAN_RIGHT
	return bits


static func _lean_from_buttons(buttons: int) -> float:
	if (buttons & BUTTON_LEAN_LEFT) != 0:
		return -1.0
	if (buttons & BUTTON_LEAN_RIGHT) != 0:
		return 1.0
	return 0.0
