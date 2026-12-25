# SPDX-License-Identifier: GPL-2.0-or-later
extends "res://scripts/adapters/content/content_resolver.gd"
## The resolver of a process showing the content setup screen: it knows no asset, and the base
## class already refuses every lookup. A setup the game chose by itself keeps why, here rather
## than in `ContentServices`, so the screen and the host read it from the one selected object.

const MODE_SETUP := "setup"

var _because := ""
var _because_detail := ""


func mode() -> String:
	return MODE_SETUP


## Returns this resolver.
func with_reason(reason: String, detail: String = "") -> RefCounted:
	_because = reason
	_because_detail = detail
	return self


## `content_absent` when nothing is installed; "" when `--content-setup` asked for the setup.
func because_reason() -> String:
	return _because


func because_detail() -> String:
	return _because_detail
