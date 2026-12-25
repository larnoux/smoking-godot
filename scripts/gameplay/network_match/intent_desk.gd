# SPDX-License-Identifier: GPL-2.0-or-later
## Apply inventory requests to the driven body. Spectate, join, leave and team changes
## always target the peer's own seat. Refuse suicide during takeover because that
## seat is already dead.
extends RefCounted

const IntentCodec = preload("res://scripts/adapters/network_match/intent_codec.gd")


static func apply(session: Object, slot: String, body: String, participant_ids: PackedStringArray, intent: Dictionary) -> Dictionary:
	var accepted: bool = false
	match str(intent.kind):
		IntentCodec.INTENT_PURCHASE:
			return session.purchase(body, str(intent.item))
		IntentCodec.INTENT_SELECT_WEAPON:
			accepted = session.select_weapon(body, str(intent.weapon))
		IntentCodec.INTENT_SELECT_INSTANCE:
			accepted = session.select_instance(body, str(intent.instance))
		IntentCodec.INTENT_SELECT_PISTOL_PAIR:
			accepted = session.select_pistol_pair(body, str(intent.left), str(intent.right))
		IntentCodec.INTENT_SUICIDE:
			if body != slot:
				return {"accepted": false, "reason": "driving"}
			accepted = session.request_suicide(slot)
		IntentCodec.INTENT_TAKE_OVER:
			# The decoder bounded it by `MAX_ACTORS`; this roster may be shorter.
			var target: int = int(intent.target)
			if target < 0 or target >= participant_ids.size():
				return {"accepted": false, "reason": "bad_target"}
			return session.request_take_over(slot, participant_ids[target])
		IntentCodec.INTENT_SPECTATE:
			# `team s`, allowed in every gametype: `SetTeam`'s spectator branch comes before
			# any gametype test (`g_cmds.c:656`).
			accepted = session.request_spectate(slot)
		IntentCodec.INTENT_LEAVE_SESSION:
			# The dead duellist's attack (`g_active.c:1809-1821`) leaves their wave early and keeps
			# `realspec` false, so the next wave picks them up. Refused in every other mode.
			accepted = session.request_duel_spectate(slot)
		IntentCodec.INTENT_JOIN_PLAY:
			accepted = session.request_join_play(slot)
		IntentCodec.INTENT_DROP:
			# The thrown gun's spawn reaches the peers this tick, behind this answer on the
			# same reliable channel.
			return session.request_drop(body)
		IntentCodec.INTENT_TEAM:
			# `Cmd_Team_f`. Checked again after the decoder: the session must never see a token
			# the wire could not have carried, whatever calls this.
			if not (IntentCodec.INTENT_VALUES[IntentCodec.INTENT_TEAM]["team"] as Array).has(str(intent.team)):
				return {"accepted": false, "reason": "bad_team"}
			return session.request_team_switch(slot, str(intent.team))
	return {"accepted": accepted, "reason": "" if accepted else "refused"}
