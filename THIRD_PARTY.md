# Third-party components

This page lists the third-party software and fonts in the Windows and Linux
installers, and in this repository. It is an index, not a legal conclusion.
It does not say that everything is cleared for redistribution.

The port's own code is [GPL-3.0-or-later](LICENSE). Artwork has its own page,
[docs/CREDITS.md](docs/CREDITS.md). Tools that are only needed to build are in
[docs/DEPENDENCIES.md](docs/DEPENDENCIES.md).

Paths such as `licenses/` are folders of the installed game.

## Components

| Component | Version | License | Where it is used | License text |
| --- | --- | --- | --- | --- |
| Smokin' Guns game code | Tag `v1.1`, commit `633725a6276cf2ab1be878d37fde0c953e79668a` | GPL-2.0-or-later | Game rules ported to the game and the importer. See [source provenance](docs/PROVENANCE.md). | [Notice](tools/release/notices/SMOKINGUNS-NOTICE.txt), [GPL 2](tools/release/notices/SMOKINGUNS-LICENSE.txt) |
| Godot Engine | 4.8-stable, commit `6b1d9928daae3867beddb1110a99468b4b09cf34` | MIT. Its bundled libraries have their own licenses. | The game and the importer's conversion worker. Windows has a [compact build](tools/release/compact_godot/README.md), Linux the official template. | Windows: [Godot](tools/release/notices/compact/GODOT-LICENSE.txt), [bundled libraries](tools/release/notices/compact/GODOT-COPYRIGHT.txt). Linux: [Godot](tools/release/notices/GODOT-LICENSE.txt), [bundled libraries](tools/release/notices/GODOT-COPYRIGHT.txt) |
| tech3bsp | Commit `7adf74b7821db7c7c944343c65ae526ceed764f7` | MIT | Reads the original maps in the importer. The [source](tools/content_importer/modules/maps/vendor/tech3bsp/DERIVATION.md) is in this repository. | [License](tools/content_importer/modules/maps/vendor/tech3bsp/LICENSE), [notice](tools/release/notices/TECH3BSP-LICENSE.txt) |
| Rust crates | See [Rust crates](#rust-crates) | Named by each crate | Importer, Windows launcher and Setup, Linux Setup | In the archives listed below |
| zlib-ng | In `libz-ng-sys` 1.1.22 (importer) and 1.1.33 (launcher) | Zlib | Windows importer and launcher | In the same archives |
| Rust standard library | 1.100.1 | MIT or Apache-2.0, with parts under other terms | Importer, Windows launcher and Setup, Linux Setup | Folder `rust` in the importer's archive on both systems |
| musl, LLVM libunwind and GCC startup files | From the musl target of Rust 1.100.1 | musl: MIT. libunwind: Apache-2.0 with LLVM exception. GCC files: GPL-3.0-or-later with GCC Runtime Library Exception. | Linux importer and Setup | [musl](tools/release/notices/linux/MUSL-COPYRIGHT.txt), [libunwind](tools/release/notices/linux/LIBUNWIND-LICENSE.txt), [GPL 3](LICENSE), [GCC exception](tools/release/notices/linux/GCC-EXCEPTION.txt) |
| libavif | 1.4.2 | BSD-2-Clause, with parts under other terms | [MenuAVIF](tools/release/avif/README.md), which decodes the menu pictures | `licenses/LIBAVIF-LICENSE.txt` |
| dav1d | 1.5.5 | BSD-2-Clause | MenuAVIF | `licenses/DAV1D-COPYING.txt` |
| GNU C Library | Ubuntu package 2.39-0ubuntu8.13 | LGPL-2.1-or-later | MenuAVIF on Linux | `licenses/GLIBC-LICENSES.txt` |
| GCC runtime | Ubuntu package 13.3.0-6ubuntu2~24.04.2 | GPL-3.0-or-later with GCC Runtime Library Exception | MenuAVIF on Linux | [GPL 3](LICENSE), [GCC exception](tools/release/notices/linux/GCC-EXCEPTION.txt) |
| Microsoft C runtime | MSVC toolset 14.50.35717 | Microsoft's Visual Studio terms | Linked into the Windows programs | Not included |
| Anton | The file in [release_art](release_art/README.md) | SIL OFL 1.1 | Menu headings | [License](release_art/fonts/anton-OFL.txt) |
| Oswald | The file in [release_art](release_art/README.md) | SIL OFL 1.1 | Menu and loading screen text | [License](release_art/fonts/oswald-OFL.txt) |

The [notices folder](tools/release/notices/README.txt) has a short guide to the
texts that ship with the game.

## Rust crates

A lock file pins the exact version and hash of every crate. The archive in the
installed game names each crate with its license and holds the license texts.

| Program | Lock file | Archive in the installed game |
| --- | --- | --- |
| Importer | [Cargo.lock](tools/installer/Cargo.lock) | `SmokinGunsContent/licenses/RUST-NOTICES.zip` |
| Windows launcher and Setup | [Cargo.lock](tools/installer_v2/launcher/Cargo.lock) | `licenses/LAUNCHER-RUST-NOTICES.zip` |
| Linux Setup | [Cargo.lock](tools/installer_v2/linux/native/Cargo.lock) | `licenses/LAUNCHER-RUST-NOTICES.zip` |

A lock file also lists crates that never reach the program, such as those used
only for tests.

## Not in the installers

An older Python importer used CPython, libffi and OpenSSL. The installers do not
contain it. Its [component list](tools/content_importer/packaging/THIRD_PARTY.md)
and the OpenSSL [license](tools/content_importer/packaging/notices/OPENSSL-LICENSE.txt)
and [notice](tools/content_importer/packaging/notices/OPENSSL-NOTICE.txt) are
still in this repository.
