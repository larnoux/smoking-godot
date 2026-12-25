# SPDX-License-Identifier: GPL-2.0-or-later
extends RefCounted
## The third-party Linux archive has no pinned digest. Extract only the game archives,
## excluding community packs, and let installer inspect check each SHA-256 against
## the selected source profile.

const URL := "https://github.com/perpetual-hydrofoil/smokinguns/releases/download/v1.1-1/smokinguns.tar.gz"
## The host name the player is shown ("from <HOST>").
const HOST := "github.com"
## -1 when unknown.
const SIZE_BYTES := 493757359
const TITLE := "Smokin' Guns 1.1"
