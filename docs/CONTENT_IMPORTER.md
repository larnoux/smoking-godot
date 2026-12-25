# Content importer

The importer inspects a user-selected Smokin' Guns 1.1 installation and builds a separate versioned content store. It keeps hash-verified sources, deterministic cache keys, package-integrity checks, generation verification and explicit activation. Original inputs are read only. Converted outputs remain local and are not cleared for redistribution.

## Windows Setup and launcher

The Rust crate in `tools/installer_v2/launcher` builds both **Smokin' Guns Setup.exe**
and the installed launcher. Setup can use your existing 1.1 folder or, with your
confirmation, download `smokinguns.tar.gz` from the third-party mirror
[perpetual-hydrofoil/smokinguns `v1.1-1`](https://github.com/perpetual-hydrofoil/smokinguns/releases/tag/v1.1-1).
Setup then runs the importer on the local files. See [source provenance](PROVENANCE.md)
for the official engine's `v1.1` tag and later `ioq3-synchro` branch.

`tools/installer_v2/release.py` reads the version from `windows_releases.json`.
It needs the audited game ZIP and the game pack exported for Setup.
Both exports, the importer and the launcher come from one release commit.
Setup verifies the source archive inside the ZIP against that commit's
`.release-sync.json` and bundles it unchanged. [Build the installers](BUILDING.md) gives the commands. The release scripts
generate the Setup artwork and verify the [HD menu inputs](DEPENDENCIES.md).

## Build the Windows x64 content importer

The importer is written in Rust. The build uses Python to prepare the Godot
worker, verify the navigation inputs and check the exported game packs.
Players need neither Python nor Rust.

The [installer build](BUILDING.md) makes the importer as one of its steps. To
make it alone, use a clean committed checkout, an existing destination parent
and an absent or empty output directory. Supply the engine reference ZIP that
`tools/installer/reference_release.json` pins, for the engine, worker pack,
map kit and notices. The [engine recipe](../tools/release/compact_godot/README.md)
builds that ZIP. The builder checks
the archive digest, compiles with Cargo.lock, checks the native DLL imports,
audits every file and verifies the package identity. Before accepting the
package, it also checks that the importer rejects an empty game folder
because the original archives are missing.

```powershell
.\tools\release\build_importer_package.ps1 `
    -ReferenceZip 'C:\sg-build\engine-reference.zip' `
    -RustSdk 'C:\sg-build\rust' `
    -OutDir 'C:\sg-build\SmokinGunsContent'
```

The game's engine version text must match the bundled Godot worker exactly.
See [the export limitation](GETTING_STARTED.md#engine-version-limitation).
Use the [dependency list](DEPENDENCIES.md) for build prerequisites.
The standalone importer reads the original game locally and never downloads its data.

Use the package:

```powershell
$importer = 'C:\sg-build\SmokinGunsContent\SmokinGunsContent.exe'
& $importer identity --report 'C:\sg-build\identity.json'
& $importer inspect --source 'C:\Games\SmokinGuns' --report 'C:\sg-build\inspect.json'
& $importer plan --source 'C:\Games\SmokinGuns' --store 'C:\sg-content\client' --profile client
& $importer import --source 'C:\Games\SmokinGuns' --store 'C:\sg-content\client' --profile client --report 'C:\sg-build\import.json'
& $importer verify --store 'C:\sg-content\client'
```

Use `--profile server` for the smaller dedicated-server store. Keep store and report paths outside the original installation, and report files outside the store. Windows store-root length is bounded by the importer's contract; prefer a short absolute path. See the retained `tools/content_importer/contracts/V1_CONTRACT.md` and CLI help for activation, rollback and pruning.

Open **Manage Smokin' Guns** in Start or hold Shift while launching the installed
game to import or repair assets. Completed modules with matching inputs can be reused.

Setup shows weighted progress, active work, and an estimate when enough work has finished. After an interruption, choose the same original game folder and use the same content store to resume. The importer reuses saved work that still verifies and rebuilds play bundles during a resumed map build.

The source check covers parsing, setup startup, importer build inputs and the map worker. It does not establish a fresh full-content import, render quality, exported-game packaging or operation on another operating system. Full imports need the user's local original archives and can take substantial time.
