# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## Confirm changes against the flow. Only describe content as active after restart.
## Show unknown reason codes with their details so failures remain actionable.

const ContentSetupFlow := preload("res://scripts/domain/content/content_setup_flow.gd")

## A fact the screen adds to `ContentSetupFlow.facts()` in `need_source`: how many game folders
## its search found, -1 or absent when it did not look.
const FACT_LOCATED := "located"
const FACT_DOWNLOAD := "download_offered"

## MiB: the size a player's file manager shows on Windows.
const MEGABYTE := 1048576
## The archive and what is unpacked from it are on disk together, before the store's own needs.
const DOWNLOAD_ROOM_GB := 1

## The prefix of a family: `worker_failed:<token>`.
const WORKER_FAILED_PREFIX := "worker_failed:"

## Must equal `ContentBoot.REASON_CONTENT_ABSENT`, which a domain file cannot preload; a test
## holds the two equal.
const START_REASON_ABSENT := "content_absent"

## code -> [what happened, what the player can do].
const REASONS := {
	# The runner and the setup flow.
	"importer_missing": ["The content installer that belongs to the game was not found.",
		"Reinstall the game or ask for help; there is nothing to retry here."],
	"invalid_request": ["The game was started with an installer, store or folder argument it cannot use.",
		"Correct or remove --content-importer, --content-store or --content-source and start again."],
	"importer_not_started": ["The content installer could not be started.",
		"Try again. If it keeps failing, the details below say why."],
	"importer_crashed": ["The content installer stopped without finishing and without saying why.",
		"Try again. What it did before it stopped is not known."],
	"terminal_event_mismatch": ["The installer misbehaved (terminal_event_mismatch): what it reported at the end disagrees with how it exited.",
		"Try again. If this keeps happening the installer is damaged or from another version."],
	"source_invalid": ["That is not a folder path the setup can use.",
		"Choose the folder with the folder button."],
	"report_unreadable": ["The installer finished, but the report it should have written could not be read.",
		"Try again."],
	"report_path_unavailable": ["The game found no safe place to write the installer's report.",
		"Choose a different folder, or start the game with a different --content-store."],
	"run_id_invalid": ["The game could not make a valid name for this run.",
		"This is a fault in the game. Try again."],
	"run_id_reused": ["The game tried to reuse the name of an earlier run.",
		"This is a fault in the game. Try again."],
	"cancelled": ["The setup was cancelled.", "Nothing further was started."],
	# The installer's command line and the files it writes.
	"invalid_arguments": ["The installer did not accept the arguments the game gave it.",
		"This is a fault in the game or a mismatched installer."],
	"invalid_run_id": ["The installer did not accept the name the game gave this run.",
		"Try again; every try uses a new name."],
	"run_id_in_use": ["The installer already has a run with the name the game gave this one.",
		"Try again; every try uses a new name."],
	"invalid_profile": ["The installer was given a source description it cannot read.",
		"This is a fault in the game or a mismatched installer."],
	"unknown_profile": ["The installer was asked for a content profile it does not know.",
		"This is a fault in the game or a mismatched installer."],
	"report_unwritable": ["The installer could not write its report file.",
		"Check that the disk has room and the game's data folder can be written, then try again."],
	"report_inside_source": ["The report would be written inside the folder you chose.",
		"Choose a folder that does not contain the game's data folder."],
	"store_inside_source": ["The content store would lie inside the folder you chose.",
		"Choose a folder that does not contain the content store."],
	"report_inside_store": ["The report would be written inside the content store.",
		"Start the game with a different --content-store."],
	"store_path_too_long": ["The path of the content store is too long for the installer (the limit is 96 characters).",
		"Start the game with --content-store set to a shorter path, for example directly under your user folder."],
	"path_too_long": ["A file the installer would write would have a path too long for Windows.",
		"Start the game with --content-store set to a shorter path."],
	# The folder the player chose.
	"source_missing": ["That folder was not found.",
		"Check that it exists and its drive is connected, then choose it again."],
	"unsupported_source": ["This is not a copy of the game that the installer supports: a game file differs from the one it expects.",
		"Choose another folder, one with an unmodified Smokin' Guns 1.1."],
	"archive_missing": ["The folder does not hold a game file the installer needs.",
		"Choose the whole game folder of Smokin' Guns 1.1; the details name the missing file."],
	"archive_is_link": ["A game file is reached through a link or shortcut, which the installer refuses.",
		"Choose a folder that holds the real files."],
	"archive_unreadable": ["A game file could not be read.",
		"Check the folder and the disk, then try again."],
	"source_busy": ["Another program has a game file open for writing.",
		"Close the other program, then try again."],
	"too_many_members": ["A game archive holds more files than the installer allows.",
		"It may be damaged or modified. Choose a clean copy."],
	"archive_expands_too_large": ["A game archive would expand to more than the installer allows.",
		"It may be damaged or modified. Choose a clean copy."],
	"compression_ratio_too_high": ["A game archive is compressed far more than a real one.",
		"It may be damaged or modified. Choose a clean copy."],
	"duplicate_member": ["A game archive lists the same file twice.",
		"It may be damaged or modified. Choose a clean copy."],
	"member_is_link": ["A game archive holds a link, which the installer refuses.",
		"It may be damaged or modified. Choose a clean copy."],
	"member_encrypted": ["A game archive holds an encrypted file, which the installer cannot read.",
		"It may be damaged or modified. Choose a clean copy."],
	"unsupported_compression": ["A game archive uses a compression the installer does not read.",
		"It may be damaged or modified. Choose a clean copy."],
	"member_too_large": ["A file inside a game archive is larger than the installer allows.",
		"It may be damaged or modified. Choose a clean copy."],
	"member_path_rejected": ["A game archive holds a file name the installer refuses.",
		"It may be damaged or modified. Choose a clean copy."],
	"member_corrupt": ["A file inside a game archive is damaged.",
		"Choose a clean copy of the game folder."],
	"member_not_found": ["A file the installer expected was not inside a game archive.",
		"Choose a clean copy of the game folder."],
	"required_members_missing": ["The game folder lacks files the installer needs to build the content.",
		"Choose the whole, unmodified game folder; the details name what is missing."],
	"member_size_mismatch": ["A file in a game archive is not the size its listing says.",
		"The archive may be damaged. Choose a clean copy."],
	# The content store.
	"store_busy": ["Another copy of the installer is using the content store.",
		"Wait until it has finished, then try again."],
	"store_io_failed": ["The installer could not write to the content store.",
		"Check the disk, its free space and permissions (an antivirus program can hold files), then try again."],
	"store_lock_failed": ["The installer could not take its lock on the content store.",
		"Check that the store's folder can be written, then try again."],
	"artifact_publish_failed": ["The installer could not save a finished item in the content store.",
		"Check the disk, its free space and permissions (an antivirus program can hold files), then try again."],
	"generation_stage_failed": ["The installer could not put the new installation together in the content store.",
		"Check the disk, its free space and permissions (an antivirus program can hold files), then try again."],
	"generation_publish_failed": ["The installer could not save the new installation in the content store.",
		"Check the disk, its free space and permissions (an antivirus program can hold files), then try again."],
	"activation_io_failed": ["The installer could not switch the store to the new content.",
		"Check the disk and permissions, then try again. The details say what failed."],
	"selection_busy": ["The record of which content is installed was busy.",
		"Try again."],
	"selection_corrupt": ["The record of which content is installed is damaged.",
		"Start the game with a different --content-store, or remove the damaged store folder yourself, then set up again."],
	"generation_missing": ["The installation the store points to is missing.",
		"The store may be damaged. Start with a different --content-store or remove the store folder yourself."],
	"lease_missing": ["The installer found a part of the store missing.",
		"The store may be damaged. Start with a different --content-store or remove the store folder yourself."],
	"generation_verification_failed": ["The new installation did not pass the installer's own check, so it was not activated.",
		"Try again. If it fails the same way, the store may be damaged."],
	"generation_corrupt_repair_unavailable": ["An installation in the store is damaged and the installer cannot repair it.",
		"The details name what to delete. Do that yourself, or start with a different --content-store."],
	"generation_identity_conflict": ["The store already holds a different installation under the same name.",
		"The store may be damaged. Start with a different --content-store."],
	"cache_record_corrupt": ["A record in the store's build cache is damaged.",
		"The store may be damaged. Start with a different --content-store."],
	"cache_object_corrupt": ["A file in the store's build cache is damaged.",
		"The store may be damaged. Start with a different --content-store."],
	"cache_output_missing": ["A file the store's build cache lists is missing.",
		"Try again. If it fails the same way, start with a different --content-store."],
	"nondeterminism_conflict": ["Building the same item twice gave different results.",
		"This is a fault in the installer. Try again."],
	"object_source_missing": ["A file the installer was about to store has disappeared.",
		"Try again. Check that nothing else is deleting files."],
	# The installer's own package.
	"package_modified": ["The installer's own files were changed or are damaged.",
		"Reinstall the game; there is nothing to retry here."],
	"godot_worker_missing": ["A part of the installer that converts files is missing.",
		"Reinstall the game."],
	# A conversion step.
	"module_failed": ["A step that builds the content failed.",
		"Try again. The details name the step."],
	"validation_failed": ["A built file did not pass the installer's check.",
		"Try again. The details name the file."],
	"validate_modified_output": ["A check of the built files changed them.",
		"This is a fault in the installer."],
	"undeclared_output": ["A step produced a file it had not announced.", "This is a fault in the installer."],
	"missing_output": ["A step did not produce a file it had announced.", "This is a fault in the installer."],
	"output_path_rejected": ["A step produced a file with a name the installer refuses.",
		"This is a fault in the installer."],
	"artifact_record_invalid": ["A step produced a record the installer cannot accept.",
		"This is a fault in the installer."],
	"recipe_invalid": ["A conversion recipe of the installer is invalid.", "This is a fault in the installer."],
	"recipe_archive_unknown": ["A conversion recipe names a game archive the installer does not know.",
		"This is a fault in the installer."],
	"tool_output_invalid": ["A conversion tool wrote output the installer cannot read.",
		"Try again. The details name the tool."],
	"options_invalid": ["A conversion step was given options it cannot use.", "This is a fault in the installer."],
	"catalogue_failed": ["Reading the game's models failed.", "Try again. The details say more."],
	"export_failed": ["Converting the game's models failed.", "Try again. The details say more."],
	"manifest_package_unknown": ["The model list names a package the installer does not know.",
		"This is a fault in the installer."],
	"index_path_unexpected": ["A converted model has an unexpected path.", "This is a fault in the installer."],
	"glb_missing": ["A converted model file is missing.", "Try again."],
	"glb_header_invalid": ["A converted model file is damaged.", "Try again."],
	"glb_json_invalid": ["A converted model file is damaged.", "Try again."],
	"glb_source_payload_ambiguous": ["A converted model file is ambiguous.", "This is a fault in the installer."],
	"worker_timeout": ["A conversion helper took too long and was stopped.", "Try again."],
	"worker_result_missing": ["A conversion helper ended without giving a result.", "Try again."],
	"worker_result_invalid": ["A conversion helper gave a result the installer cannot read.", "Try again."],
	"worker_script_error": ["A conversion helper logged an error although it reported success.",
		"Try again. If it keeps happening the installer has a fault."],
	"worker_rejected_request": ["A conversion helper refused the installer's request.",
		"This is a fault in the installer."],
	"worker_path_reused": ["The installer asked a conversion helper to reuse a work path.",
		"This is a fault in the installer."],
	# The map step.
	"maps_inputs_invalid": ["The game's map files do not hold the maps the way the installer expects.",
		"This is a fault in the installer. The details name the map or file."],
	"maps_none": ["The installer found no maps in the game's map files.", "This is a fault in the installer."],
	"maps_toolchain_absent": ["The part of the installer that builds the maps was not found.",
		"Reinstall the game; there is nothing to retry here."],
	"maps_toolchain_unusable": ["The part of the installer that builds the maps is damaged or incomplete.",
		"Reinstall the game; there is nothing to retry here."],
	"maps_kit_mismatch": ["The installer's map-building files changed after it started, or are damaged.",
		"Reinstall the game; there is nothing to retry here."],
	"maps_template_mismatch": ["The program the installer uses to build the maps changed after it started, or is damaged.",
		"Reinstall the game; there is nothing to retry here."],
	"maps_step_failed": ["Building the maps failed.", "Try again. The details name the step that failed and why."],
	"maps_path_budget": ["Building the maps would write a file with a path too long for Windows.",
		"Start the game with --content-store set to a shorter path."],
	# Faults of the installer itself (exit code 8).
	"unhandled_exception": ["The installer hit an unexpected fault.",
		"This is a bug. Keep the report file named below and report it."],
	"engine_identity_missing": ["The installer could not find out which engine build to convert for.",
		"This is a fault in the installer or its package."],
	"invalid_identifier": ["The installer found an invalid internal name.", "This is a fault in the installer."],
	"dependency_cycle": ["The installer's build steps depend on each other in a circle.",
		"This is a fault in the installer."],
	"duplicate_module": ["Two build steps of the installer have the same name.", "This is a fault in the installer."],
	"duplicate_node": ["Two build items of the installer have the same name.", "This is a fault in the installer."],
	"unknown_dependency": ["A build step depends on one the installer does not have.",
		"This is a fault in the installer."],
	"dependency_on_undeclared_module": ["A build step depends on one it did not declare.",
		"This is a fault in the installer."],
	"implementation_file_missing": ["A file of the installer's own code is missing.",
		"Reinstall the game."],
	"unknown_recipe": ["The installer was asked for a recipe it does not have.", "This is a fault in the installer."],
	"recipe_index_invalid": ["The installer's recipe list is invalid.", "This is a fault in the installer."],
	"unsupported_source_request": ["A build step asked for something the installer cannot give.",
		"This is a fault in the installer."],
	"invalid_node_options": ["A build item has options the installer cannot use.", "This is a fault in the installer."],
	"staging_collision": ["The installer's work folder already had files in the place it wanted.",
		"Try again."],
	"staging_exists": ["The installer's work folder already existed.", "Try again."],
	"undeclared_dependency": ["A build step used something it had not declared.",
		"This is a fault in the installer."],
	"unknown_module": ["The installer's plan names a step it does not have.", "This is a fault in the installer."],
	"staged_outputs_mismatch": ["The installer's staged files differ from what was built.",
		"This is a fault in the installer. Try again."],
	"staged_output_mismatch": ["A staged file differs from what was built.",
		"This is a fault in the installer. Try again."],
	"staged_generation_corrupt": ["The installation the installer staged is damaged.",
		"Try again."],
	"staged_generation_missing": ["The installation the installer staged has disappeared.", "Try again."],
	"artifact_source_mismatch": ["A built item does not match its source.", "This is a fault in the installer."],
	"duplicate_build": ["The same item appears twice in one installation.", "This is a fault in the installer."],
	"registration_invalid": ["The installation's record is invalid.", "This is a fault in the installer."],
	"duplicate_output_path": ["Two files would be installed at the same place.", "This is a fault in the installer."],
	"duplicate_asset_id": ["Two assets would be installed with the same name.", "This is a fault in the installer."],
	"native_format_conflict": ["Two built files disagree about the engine format.",
		"This is a fault in the installer."],
	"activation_selection_invalid": ["The installer built an invalid record of the new installation.",
		"This is a fault in the installer."],
	"store_not_locked": ["The installer tried to write to the store without holding its lock.",
		"This is a fault in the installer."],
	"snapshot_closed": ["The installer used the game folder after closing it.", "This is a fault in the installer."],
	"unknown_occurrence": ["The installer looked for a file it had not listed.", "This is a fault in the installer."],
	"unknown_archive": ["The installer was asked for an archive it does not know.",
		"This is a fault in the installer."],
	"destination_in_source_root": ["The installer was about to write inside the game folder and refused.",
		"This is a fault in the installer."],
	"destination_exists": ["The installer was about to overwrite a file and refused.",
		"This is a fault in the installer."],
	"destination_unwritable": ["The installer could not write a file it was extracting.",
		"Check the disk and permissions, then try again."],
	# The download of the original game.
	"download_source_unset": ["The game has no address to download the original game from.",
		"Choose the folder of a copy you already have."],
	"download_folder_unsafe": ["The folder the download would be unpacked into already holds other files, or cannot be used.",
		"The details name it. Move or remove what is there yourself, or choose the folder of a copy you already have."],
	"download_connect_failed": ["The download could not reach the server.",
		"Check the internet connection, then try again."],
	"download_http_status": ["The server did not hand out the download.",
		"Try again later. The details give the server's answer."],
	"download_incomplete": ["The download stopped before it was complete.",
		"Try again. If it keeps happening, check the internet connection."],
	"download_too_large": ["The download is larger than the game accepts.",
		"The file at the download address has changed. Choose the folder of a copy you already have."],
	"download_disk_failed": ["The downloaded files could not be written to the disk.",
		"Check that the disk has room and the folder can be written, then try again."],
	"download_not_archive": ["The download is not an archive the game can unpack, or it arrived damaged.",
		"Try again. If it keeps happening, choose the folder of a copy you already have."],
	"download_archive_lacks_game": ["The download does not hold the game's files.",
		"The file at the download address has changed. Choose the folder of a copy you already have."],
	"download_member_rejected": ["The download holds a file the game refuses to unpack.",
		"The details say which. Choose the folder of a copy you already have."],
}

## The download adapter's `PHASE_*`.
const DOWNLOAD_STEPS: Array[String] = ["download", "scan", "unpack"]
const DOWNLOAD_STEP_LABELS := {"download": "Download", "scan": "Reading", "unpack": "Unpacking"}
const DOWNLOAD_PHASES := {"download": "Downloading the game", "scan": "Reading the download",
	"unpack": "Unpacking the game files"}

## Streams the event reader refused: "the installer misbehaved", with the code shown.
const MISBEHAVED := {
	"event_not_json": "a line of its progress output was not JSON",
	"event_not_object": "a line of its progress output was not an object",
	"event_schema_unknown": "its progress output used a format the game does not know",
	"event_field_missing": "a line of its progress output lacked a required field",
	"event_run_id_changed": "its progress output changed the run it belongs to",
	"event_sequence_gap": "its progress output skipped a line",
	"event_after_terminal": "it wrote progress after its final result",
	"terminal_event_invalid": "its final result was incomplete",
}

const PHASES := {
	"start": "Starting",
	"snapshot": "Reading the game files",
	"plan": "Working out what to build",
	"build": "Building",
	"progress": "Building",
	"generation": "Putting the content together",
	"activate": "Selecting the new content",
	"prune": "Removing old content that is no longer needed",
}

const BUTTONS := {
	"choose": "Choose folder...",
	"start": "Start",
	"cancel": "Cancel",
	"retry": "Try again",
	"another": "Choose another folder...",
	"leave": "Leave",
	"restart": "Restart the game",
	# Not footer buttons: the one beside each folder the search found, and the download's.
	"use_found": "Use this folder",
	"download": "Download",
}

const TITLES := {
	ContentSetupFlow.NEED_SOURCE: "Set up the game content",
	ContentSetupFlow.INSPECTING: "Checking the folder",
	ContentSetupFlow.PLANNING: "Planning",
	ContentSetupFlow.PLANNED: "Ready to install",
	ContentSetupFlow.IMPORTING: "Installing the content",
	ContentSetupFlow.CANCELLING: "Cancelling",
	ContentSetupFlow.DONE: "Content installed",
	ContentSetupFlow.FAILED: "Setup stopped",
	ContentSetupFlow.CANCELLED: "Setup cancelled",
	ContentSetupFlow.DOWNLOADING: "Downloading the game",
}


## The `worker_failed:` family appears as one example.
static func known_reasons() -> PackedStringArray:
	var codes := PackedStringArray()
	for code: String in REASONS:
		codes.append(code)
	for code: String in MISBEHAVED:
		codes.append(code)
	codes.append(WORKER_FAILED_PREFIX + "exit_1")
	return codes


static func is_known_reason(code: String) -> bool:
	return REASONS.has(code) or MISBEHAVED.has(code) or code.begins_with(WORKER_FAILED_PREFIX)


static func reason_line(code: String, detail: String = "") -> String:
	if code.is_empty():
		return "The run failed without giving a reason code." + ("" if detail.is_empty() else " " + detail)
	if MISBEHAVED.has(code):
		return "The installer misbehaved (%s): %s, so nothing it said after that can be trusted. " % [
			code, MISBEHAVED[code]] + "Try again. If it keeps happening the installer is damaged or from another version."
	if code.begins_with(WORKER_FAILED_PREFIX):
		return "A conversion helper reported a failure (%s). Try again; the details say more." % code
	if REASONS.has(code):
		var row: Array = REASONS[code]
		return "%s %s" % [row[0], row[1]]
	return code if detail.is_empty() else "%s: %s" % [code, detail]


static func title(state: String) -> String:
	return String(TITLES.get(state, state))


static func button_label(action: String) -> String:
	return String(BUTTONS.get(action, action))


static func phase_label(phase: String) -> String:
	if phase.is_empty():
		return "Working"
	return String(PHASES.get(phase, phase))


## Map counts belong to the current build step, which the importer sends as the first word of
## its progress reason.
static func progress_label(event: Dictionary) -> String:
	var phase := String(event.get("phase", ""))
	if String(event.get("module_id", "")) != "maps" or phase not in ["build", "progress"]:
		return phase_label(phase)
	var step := String(event.get("reason", "")).get_slice(" ", 0)
	var steps := {
		"stage": "Preparing maps",
		"survey": "Inspecting maps",
		"collision": "Preparing map geometry",
		"play": "Building map visuals",
		"light_grid": "Preparing map lighting",
		"visibility": "Preparing map visibility",
		"navigation_trace": "Building bot routes",
		"navigation": "Checking bot routes",
		"pack": "Packing maps",
		"verify": "Checking the map package",
		"spawn_survey": "Checking player start positions",
		"record": "Saving map results",
		"load": "Checking installed maps",
	}
	return String(steps.get(step, "Building maps"))


const GROUP_LABELS := {
	ContentSetupFlow.GROUP_PREPARE: "Preparing maps",
	ContentSetupFlow.GROUP_GEOMETRY: "Map geometry",
	ContentSetupFlow.GROUP_VISUALS: "Map visuals",
	ContentSetupFlow.GROUP_LIGHTING: "Map lighting",
	ContentSetupFlow.GROUP_VISIBILITY: "Map visibility",
	ContentSetupFlow.GROUP_ROUTES: "Bot routes",
	ContentSetupFlow.GROUP_ROUTE_CHECKS: "Checking bot routes",
	ContentSetupFlow.GROUP_FINISH: "Finishing maps",
	ContentSetupFlow.GROUP_FILES: "Game files",
	ContentSetupFlow.GROUP_OTHER: "Other steps",
}

const UNIT_LABELS := {
	"stage": "Preparing maps", "survey": "Inspecting maps", "collision": "Map geometry",
	"play": "Map visuals", "light_grid": "Map lighting", "visibility": "Map visibility",
	"trace": "Bot routes", "check": "Checking bot routes", "prune": "Checking bot routes",
	"pack": "Packing maps", "verify": "Checking the map package",
	"spawn_survey": "Checking player start positions", "record": "Saving map results",
	"load": "Checking installed maps", "images": "Images", "audio": "Audio",
	"actor_facts": "Actor facts", "models": "Models",
}

## The running units named on the screen at most; the rest are counted.
const MAX_RUNNING_NAMES := 4
## Under this the time left is not given in numbers.
const ETA_MINUTE_SECONDS := 60.0


static func group_label(group: String) -> String:
	return String(GROUP_LABELS.get(group, group))


## `row` is one of `unit_progress()["groups"]`. A one-unit group is one step for the whole set
## (every map is lit in one process), so it gets a word: "1/1" would read as one map lit.
static func group_count(row: Dictionary) -> String:
	if int(row["total"]) == 1:
		return "done" if int(row["done"]) >= 1 else "pending"
	return "%d/%d" % [int(row["done"]), int(row["total"])]


## Rounded; at least 1 for any byte at all.
static func megabytes(bytes: int) -> int:
	if bytes <= 0:
		return 0
	return maxi(1, roundi(float(bytes) / float(MEGABYTE)))


## `size` in bytes, -1 when not known.
static func download_offer(title: String, host: String, size: int) -> String:
	var what := "Download %s from %s" % [title, host]
	if size > 0:
		what += " (about %d MB)" % megabytes(size)
	return what + ". It is a copy shared by a third party; the installer checks its game files before use. Needs about %d GB free." % DOWNLOAD_ROOM_GB


static func download_phase_label(phase: String) -> String:
	return String(DOWNLOAD_PHASES.get(phase, phase))


## "212 / 471 MB", or "212 MB" while `total` is not known (-1).
static func download_count(step_state: String, done: int, total: int) -> String:
	if step_state == "pending" or step_state == "done":
		return step_state
	if total < 0:
		return "%d MB" % megabytes(done)
	return "%d / %d MB" % [megabytes(done), megabytes(total)]


const STEPS: Array[String] = ["Locate", "Check", "Install", "Done"]


## A failure or cancel belongs to the step whose run it ended (`command`), one with no run to
## the first. The download is part of finding the game, so it is on the first step.
static func step_index(state: String, command: String = "") -> int:
	match state:
		ContentSetupFlow.NEED_SOURCE, ContentSetupFlow.DOWNLOADING:
			return 0
		ContentSetupFlow.INSPECTING, ContentSetupFlow.PLANNING, ContentSetupFlow.PLANNED:
			return 1
		ContentSetupFlow.IMPORTING:
			return 2
		ContentSetupFlow.CANCELLING:
			return 0 if command == ContentSetupFlow.COMMAND_DOWNLOAD else 2
		ContentSetupFlow.DONE:
			return 3
	if command == ContentSetupFlow.COMMAND_IMPORT:
		return 2
	if command == ContentSetupFlow.COMMAND_INSPECT or command == ContentSetupFlow.COMMAND_PLAN:
		return 1
	return 0


## "Map visuals: br_cobber", or the step alone for a unit of the whole set.
static func unit_label(kind: String, map: String) -> String:
	var step := String(UNIT_LABELS.get(kind, kind))
	return step if map.is_empty() else "%s: %s" % [step, map]


## "Working on: A, B, C, D, +3 more"; `units` is `unit_progress()["running"]`.
static func running_line(units: Array) -> String:
	if units.is_empty():
		return ""
	var names := PackedStringArray()
	for index: int in mini(units.size(), MAX_RUNNING_NAMES):
		var row: Dictionary = units[index]
		names.append(unit_label(String(row["kind"]), String(row["map"])))
	if units.size() > MAX_RUNNING_NAMES:
		names.append("+%d more" % (units.size() - MAX_RUNNING_NAMES))
	return "Working on: " + ", ".join(names)


static func failed_line(units: Array) -> String:
	if units.is_empty():
		return ""
	var names := PackedStringArray()
	for item: Variant in units:
		var row: Dictionary = item
		names.append(unit_label(String(row["kind"]), String(row["map"])))
	return "Failed: " + ", ".join(names)


static func percent_line(percent: int) -> String:
	return "%d%%" % clampi(percent, 0, 100)


static func resume_line(reused: int) -> String:
	return "Resuming: %d step%s already done" % [reused, "" if reused == 1 else "s"]


## Never in seconds. A negative `seconds` is no estimate.
static func eta_line(seconds: float) -> String:
	if seconds < 0.0 or not is_finite(seconds):
		return ""
	if seconds < ETA_MINUTE_SECONDS:
		return "Less than a minute left"
	return "About %d min left" % roundi(seconds / 60.0)


## No number and no path: the screen lists the counts and the store on the lines under it.
static func plan_sentence(plan: Dictionary) -> String:
	if int(plan.get("nodes", 0)) == 0:
		return "The plan holds no items."
	if int(plan.get("build", 0)) == 0:
		return "Nothing needs to be built: everything is already in the content store. Starting sets it up as the installed content."
	var sentence := "Starting builds the content from this folder and sets it up in the content store."
	if int(plan.get("reuse", 0)) > 0:
		sentence += " What the content store already holds is reused."
	return sentence


## Why the game opened the setup by itself. `reason` is the token the start printed; "" for a
## setup asked for with `--content-setup`. That start changed nothing, and no more is said.
static func start_reason_sentence(reason: String) -> String:
	if reason.is_empty():
		return ""
	if reason == START_REASON_ABSENT:
		return "No game content is installed yet."
	return "The installed game content was refused (%s) and has not been changed." % reason


## `facts` is `ContentSetupFlow.facts()`.
static func state_message(state: String, facts: Dictionary) -> String:
	var failure: Dictionary = facts.get("failure", {})
	var unchanged := bool(facts.get("installed_unchanged", false))
	match state:
		ContentSetupFlow.NEED_SOURCE:
			var refusal: Dictionary = facts.get("refusal", {})
			var lead := source_lead(int(facts.get(FACT_LOCATED, -1)), bool(facts.get(FACT_DOWNLOAD, false)))
			if refusal.is_empty():
				return lead
			return reason_line(String(refusal.get("reason", "")), String(refusal.get("detail", ""))) + " " + lead
		ContentSetupFlow.INSPECTING:
			return "Checking that this folder is a copy of the game the installer supports."
		ContentSetupFlow.PLANNING:
			return "Working out what has to be built."
		ContentSetupFlow.PLANNED:
			return plan_sentence(facts.get("plan", {}))
		ContentSetupFlow.IMPORTING:
			return "Installing the content. You can cancel. Content that is already installed stays as it is until the new content is complete."
		ContentSetupFlow.CANCELLING:
			if String(facts.get("command", "")) == ContentSetupFlow.COMMAND_DOWNLOAD:
				return "Cancelling. Waiting for the download to stop and its files to be removed."
			return "Cancelling. Waiting for the installer to stop."
		ContentSetupFlow.DOWNLOADING:
			return "Downloading the original game and unpacking its game files. You can cancel. Nothing is installed until the installer has checked them."
		ContentSetupFlow.DONE:
			return restart_sentence(facts.get("result", {}))
		ContentSetupFlow.FAILED:
			var lead := reason_line(String(failure.get("reason", "")), String(failure.get("detail", "")))
			return lead + _installed_sentence(unchanged)
		ContentSetupFlow.CANCELLED:
			return "The setup was cancelled." + _installed_sentence(unchanged)
	return state


## `located` is -1 when the screen did not look. A found folder is never called supported: only
## the installer's check says that. Every answer promises the folder is only read.
static func source_lead(located: int, download: bool = false) -> String:
	var ask := "Choose the folder that holds your copy of Smokin' Guns 1.1%s. The folder is only read." % [
		", or download the game" if download else ""]
	if located < 0:
		return ask
	if located == 0:
		return "No copy of Smokin' Guns was found in the usual places. " + ask
	if located == 1:
		return "A copy of Smokin' Guns was found on this computer. Choose the folder to use: that one, or another. The folder is only read."
	return "Copies of Smokin' Guns were found on this computer. Choose the folder to use: one of them, or another. The folder is only read."


## Never says the new content is in use: a restart is needed first.
static func restart_sentence(result: Dictionary) -> String:
	var activated: Variant = result.get("activated")
	if typeof(activated) == TYPE_BOOL and not bool(activated):
		return "This content was already installed. Restart the game to use it."
	if typeof(activated) == TYPE_BOOL:
		return "The content is installed and selected. Restart the game to use it."
	return "The installer finished. Restart the game to use the content."


static func _installed_sentence(unchanged: bool) -> String:
	return " Your installed content is unchanged." if unchanged else ""
