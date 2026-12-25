# Run and build

Commands below use PowerShell from the repository root on Windows. Supply your own Godot editor and matching export templates; none are bundled. See [dependencies](DEPENDENCIES.md). To make the installers, see [Build the installers](BUILDING.md).

```powershell
$godot = 'C:\path\to\Godot_v4.8-stable_win64_console.exe'
& $godot --headless --path . --editor --quit
```

With no original content, open the existing setup screen explicitly:

```powershell
& $godot --path . -- --content-setup
```

The screen can be inspected without an importer, but importing needs a built importer package. [CONTENT_IMPORTER.md](CONTENT_IMPORTER.md) says how to build one. If you have a package, also from an installed copy of the game, provide its absolute executable path:

```powershell
& $godot --path . -- --content-setup '--content-importer=C:\sg-build\SmokinGunsContent\SmokinGunsContent.exe'
```

Choose your own Smokin' Guns 1.1 folder. The setup writes a separate local content store and reports; it does not change the original installation. The default store is under `%LOCALAPPDATA%\SmokinGunsGodot\content`. Reports live in the project's Godot user-data directory. A source/editor start without arguments uses the developer content route, which expects content that is not included. Use the editor for setup inspection and import; export the game before playing imported maps. Godot's editor process cannot mount the installed map pack and correctly refuses it with `map_pack_unmountable_here`.

Export an asset-free Windows executable with the matching export templates installed. Create `build/` first; the supplied preset includes production resources and dynamic configuration/JSON/shaders, and excludes tools, documentation, build outputs, content and restricted asset paths:

```powershell
New-Item -ItemType Directory build -Force | Out-Null
& $godot --headless --path . --export-release 'Windows Source' build/SmokinGuns.exe
```

Keep `SmokinGuns.exe` and `SmokinGuns.pck` together.

## Engine version limitation

On Windows, a game exported with the official Godot templates refuses content made by the project's importer, with the reason `native_format_mismatch`. The game compares its engine version text with the text recorded in the content store, and both must be identical. The importer's pinned engine reports `4.8-stable (custom_build)`; an official template reports `4.8-stable (official)`.

To play imported content, export with the matching template. The [engine recipe](../tools/release/compact_godot/README.md) builds it from the official Godot source, together with its editor. Name the template under `custom_template/release` in the export preset, or let the [installer build](BUILDING.md) do all of this.

With a matching template, start the game on a previously imported client store:

```powershell
& .\build\SmokinGuns.exe -- '--content-store=C:\sg-content\client'
```

The client profile includes the capabilities required for local play. A dedicated server can use a smaller server-profile store:

```powershell
& .\build\SmokinGuns.exe --headless -- --dedicated-server '--content-store=C:\sg-content\server'
```

The exported local menu includes joining a server. Inspect `scripts/runtime/dedicated_server.gd` and `network_client.gd` for supported command-line options. No compatibility with the original game's network protocol is claimed.

This preset builds the game code, not a complete distribution. The [installer build](BUILDING.md) adds the importer, the notices and the source archive. Test every package before sharing it.

An exported interactive game with no legacy packs first checks the `content` directory beside its executable, then the default store, then enters setup if needed. Place the built `SmokinGunsContent/` package beside the game executable, or pass `--content-importer=<absolute executable path>`. A dedicated server refuses unavailable content with a diagnostic instead of presenting setup. These existing Installed-route rules are retained unchanged.

Successful parsing or setup startup proves neither full gameplay fidelity nor a complete playable installation. This repository contains no original game content. Setup and the game's content setup screen can download Smokin' Guns 1.1 from a third-party mirror when you choose that option.
