# Dependencies

No engine, interpreter, export template, game archive or compiled program is in this repository. The installers are built for Windows x64 and Linux x86-64, both on Windows. [BUILDING.md](BUILDING.md) lists every download with its version, address and hash, and one script fetches and checks them.

The components that the installers contain are listed in [THIRD_PARTY.md](../THIRD_PARTY.md) with their licenses.

| Dependency | Used for | Setup and integrity |
| --- | --- | --- |
| Compact Godot 4.8 engine and editor | Game and importer worker engine, game export, map kit | Compiled from the official source by [this recipe](../tools/release/compact_godot/README.md). Any 4.8-stable editor of commit 6b1d9928d can parse, run and export the source. |
| Engine reference ZIP | The engine, worker pack, map kit and notices in one file | Made by the `engine` stage. Its name and SHA-256 are in `tools/installer/reference_release.json`. |
| Official Godot 4.8 Linux template | Engine of the Linux game | From the official export templates. Pinned in the same file. |
| Rust 1.100.1, MSVC and CMake | Importer, launcher and Linux programs | `Cargo.lock` pins the crate versions and hashes. |
| FFmpeg 9.0.1 | Encodes the drawn Setup pictures | Used during the build only. |
| Python 3.14 | Build and audit scripts | Only needed on the build machine. |
| PowerShell 5.1 | Importer build wrapper | Part of Windows. |
| MenuAVIF decoder | HD menu pictures in the game | Compiled by [this recipe](../tools/release/avif/README.md). The game accepts only the hashes in `scripts/presentation/hd_menu/avif.gd`. |
| Finished menu artwork | HD menu in the installers | In `release_art`, listed with sizes and hashes in `release_art/art.json`. It has [its own terms](CREDITS.md). |
| User's Smokin' Guns 1.1 installation | Content inspection and imports | Read-only source. The importer records which archives it found. The original archives are not bundled. |
| Vendored Tech3 BSP reader | Map conversion | Source included, pinned MIT upstream `7adf74b7821db7c7c944343c65ae526ceed764f7`, file hashes in the vendor manifest. No addon download is needed. |

## Game source dependencies

The menu uses the game's existing settings controls and presets. The local
and network hosts also reference startup options, process detection, the
debug panel and first-person presentation scripts. These references must
resolve even when those features are inactive. They bring in source code
only. Optional alternative models and textures are separate content.

A source build looks for the menu in `user://hd_menu_avif` or the older
`user://hd_menu`. Keep the subdirectories intact. Without the artwork it uses
the standard menu. Use `--text-menu` to select that menu explicitly.
Map photographs come from locally imported content.

## Importer dependencies

The native installer handles archives, models and navigation. Godot
handles engine-specific conversion and verification. The package includes
dependency notices under `SmokinGunsContent/licenses/`. It does not include
a Python interpreter or the reference importer.
