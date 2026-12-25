extends RefCounted
## The sentences a player reads about a vote.

const AdminCommand = preload("res://scripts/domain/admin/admin_command.gd")
const VotePackage = preload("res://scripts/domain/vote/vote_package.gd")

## A passed package that stopped after some of its changes.
const PART_LANDED := "part_landed"


static func refusal_text(reason: String, wait_seconds: int) -> String:
	match reason:
		"voting_off":
			return "Voting is switched off on this server."
		"vote_running":
			return "A vote is already running."
		"change_coming":
			return "The host is about to change the match."
		"not_a_voter":
			return "You cannot vote while spectating."
		"no_vote":
			return "No vote is running."
		"stale_vote":
			return "That vote is already over."
		"already_voted":
			return "You have already voted."
		"not_host":
			return "Only the host can do that."
		"too_fast":
			return "Too many requests at once. Wait a moment."
		"not_playing":
			return "You can only vote while a match is being played."
		"match_just_began":
			return "The match has just begun. Wait %s before calling a vote." % _seconds(wait_seconds)
		"called_too_soon":
			return "You called a vote a moment ago. Wait %s before calling another." % _seconds(wait_seconds)
		"too_many_calls":
			return "You have called as many votes as one match allows."
		"empty_package":
			return "That vote would change nothing."
		"too_many_changes":
			return "One vote can hold at most %d changes." % VotePackage.MAX_CHANGES
		"not_votable":
			return "That cannot be put to a vote."
		"seat_changed":
			return "A bot in that vote has already left its seat."
		"bots_clash":
			return "The Bots option moves bots by itself. Vote on adding or removing bots separately."
		"option_unused":
			return "That mode does not use one of those options. Vote on them separately."
		PART_LANDED:
			return "Only part of the vote could be applied."
	return AdminCommand.refusal_text(reason)


## `state` is a `MSG_VOTE_STATE` message; "" while the vote is still undecided.
static func outcome_text(state: Dictionary) -> String:
	var reason: String = str(state.get("reason", ""))
	match str(state.get("outcome", "")):
		"landed":
			return "Vote passed."
		"failed":
			return "Vote failed."
		"cancelled":
			return _cancelled_text(reason)
		"refused":
			if reason == PART_LANDED:
				return "The vote passed, but only part of it could be applied."
			return ("The vote passed, but nothing was changed. %s" % refusal_text(reason, 0)).strip_edges()
	return "Vote passed." if str(state.get("phase", "")) == "passed" else ""


static func _cancelled_text(reason: String) -> String:
	match reason:
		"host":
			return "The host cancelled the vote."
		"voting_off":
			return "The vote was cancelled: the host switched voting off."
		"match_changed":
			return "The vote was cancelled: the match has changed."
		"change_coming":
			return "The vote was cancelled: the host is about to change the match."
	return "The vote was cancelled."


static func _seconds(count: int) -> String:
	return "1 second" if count == 1 else "%d seconds" % count
