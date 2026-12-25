# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The two words that tell a shipped build to boot a server instead of the game. Passed
## after `--`: an exported template aborts on `--scene`. Must preload nothing.

## Headless, authoritative, no presentation.
const DEDICATED_SERVER := "--dedicated-server"
## A window that runs the server in-process.
const SERVER_CONSOLE := "--server-console"
