# Build the installers

This page goes from a clean Windows computer to `Smokin' Guns Setup.exe`, and
then to `Smokin-Guns-Setup-Linux-x86_64.run`. Both are built on Windows from
this repository and public downloads. No earlier release of the game is needed.

The installers contain no files from Smokin' Guns 1.1. Players import those
from their own copy.

## 1. Install these programs

| Program | Version | Where |
| --- | --- | --- |
| Windows | 10 or 11, x64 | |
| Python | 3.14 x64 | [python-3.14.4-amd64.exe](https://www.python.org/ftp/python/3.14.4/python-3.14.4-amd64.exe), 30,310,128 bytes, SHA-256 `b571567bd11ea98fd7a2cf85791d2c8557a63b1e04e9d1dae665a275cac87f1b` |
| Git for Windows | any recent version | [git-scm.com](https://git-scm.com/download/win) |
| Visual Studio Build Tools 2026 | 18.5.1, with MSVC toolset 14.50.35717 (`cl.exe` 19.50.35729) and Windows SDK 10.0.26100.0 | [fixed-version installers](https://learn.microsoft.com/en-us/visualstudio/releases/2026/release-history) |
| WSL2 | any | `wsl --install --no-distribution` in an administrator terminal |

In the Visual Studio installer choose **Desktop development with C++**. WSL2 is
only used to build the Linux menu decoder.

Allow 5 GB of free disk space. A new engine needs 9 GB more while it compiles.

## 2. Get the source

```powershell
git clone https://github.com/larnoux/smoking-godot.git
cd smoking-godot
```

## 3. Build

One script does everything. Give it a work folder outside the checkout. Its path
may have at most 48 characters and no spaces. The script creates the folder and
keeps every download, setting and temporary file there.

```powershell
$work = 'C:\sg-build'
py -3.14 tools/release/build_installers.py check    --work $work
py -3.14 tools/release/build_installers.py tools    --work $work
py -3.14 tools/release/build_installers.py engine   --work $work
py -3.14 tools/release/build_installers.py decoders --work $work
py -3.14 tools/release/build_installers.py windows  --work $work
py -3.14 tools/release/build_installers.py linux    --work $work
```

`all` in place of a stage name runs the six in this order. You can repeat a
stage. The engine and decoder stages keep finished programs. Delete their
folders to build them again.

| Stage | What it does | Time | Result in the work folder |
| --- | --- | --- | --- |
| `check` | Names every missing program or wrong version | seconds | |
| `tools` | Downloads the tools listed below | 1 minute, on a fast connection | `tools`, `rust`, `linux_release.x86_64` |
| `engine` | Compiles the [compact Godot engine and its editor](../tools/release/compact_godot/README.md), then packs the engine reference ZIP | 20 minutes | `engine`, `engine-reference.zip` |
| `decoders` | Compiles the [menu picture decoders](../tools/release/avif/README.md) | a few minutes | `decoders` |
| `windows` | Compiles the importer and launcher, exports the game and packs Setup | 7 minutes | `windows` |
| `linux` | Compiles the Linux programs, exports the game again, compares it with the Windows one and packs the installer | 2.5 minutes | `linux` |

The times are from one 16-thread desktop computer. The `windows` folder holds
Setup, its `.sha256` file and `build.json`. The `linux` folder holds the `.run`
file and its `.sha256` file. You can delete the work folder afterwards.

If you already have the engine or the decoders, name them with `--engine`,
`--reference-zip` and `--decoders`. `--help` lists all options.

### What the script downloads

Each file is checked before use. To work without most of the network traffic,
put the files in the `downloads` folder of the work folder first.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| [rustup-init 1.29.3](https://static.rust-lang.org/rustup/archive/1.29.3/x86_64-pc-windows-msvc/rustup-init.exe) | 12,839,424 | `38027d51d69a5d05493627a0634dbea52d6cd793c8f072d2373d3f4163eec7db` |
| [FFmpeg 9.0.1 essentials](https://github.com/GyanD/codexffmpeg/releases/download/9.0.1/ffmpeg-9.0.1-essentials_build.zip) | 111,253,802 | `fec81ae03971d9dd4be3ebe02e263bd2ec1d789483f931bdba5f5715e65da2e9` |
| [CMake 4.2.3](https://github.com/Kitware/CMake/releases/download/v4.2.3/cmake-4.2.3-windows-x86_64.zip) | 50,391,842 | `eb4ebf5155dbb05436d675706b2a08189430df58904257ae5e91bcba4c86933c` |
| [Godot 4.8 export templates](https://github.com/godotengine/godot-builds/releases/download/4.8-stable/Godot_v4.8-stable_export_templates.tpz) | 1,351,038,273 | `b8469c093e25fab3b78c8e3e12474cd962550116ba363eac7bb83adc9c730c78` |

- **Rust.** `rustup-init` installs Rust 1.100.1 and the
  `x86_64-unknown-linux-musl` target into the work folder. It checks its own
  downloads. Your own Rust installation and PATH stay as they are.
- **Rust packages.** Cargo downloads the versions in the three `Cargo.lock`
  files from crates.io and checks the hashes in them.
- **FFmpeg** encodes the drawn Setup pictures as WebP, PNG, BMP and ICO. It is
  not shipped.
- **Export templates.** The script reads only `linux_release.x86_64` out of the
  archive on the server, about 30 MB, and checks its SHA-256,
  `b82e14a8372e07ac58abf333459175bbe2c156e2c66258390dcc7adb4900a535`.
  If the whole archive is in the downloads folder, it uses that.

The `engine` and `decoders` stages have their own download lists in the two
linked pages.

## Official and local builds

Without `--local-build` the script accepts only an unchanged clone at the
published `main` branch. The installers then name that commit.

To build a change of your own, commit it and add `--local-build` to every
command. Both installers then say that they are local builds. The source archive
inside them is your own commit.

## If a hash differs

The build stops when an input is not the pinned one. This is normal with another
compiler version, or after a change to a script that is part of the map kit.
Record your own files, commit them and make a local build:

- **Engine.** Add `--pin` to the `engine` stage. It writes your engine into
  `tools/installer/reference_release.json` and its notices into
  `tools/release/notices/compact`. Read `git diff`, then commit.
- **Decoder.** Run the decoder script with `--print-constants` and put the lines
  in `scripts/presentation/hd_menu/avif.gd`. See its [page](../tools/release/avif/README.md).
- **Artwork.** [release_art/README.md](../release_art/README.md) says how to
  change a picture.
- **Compiler.** Add `--other-toolchain` to accept another Python, MSVC or Rust
  version.

## What was measured

One commit was built twice on the same computer, in two work folders. The two
installers did **not** have the same hash. Do not expect yours to match a
published one. Almost everything inside them was equal:

- **Setup:** 216 of 219 files, among them the importer and the engine. The game
  pack differed in 180 bytes, because Godot gives the nodes of exported scenes
  random numbers. An archive of licence texts holds the time of the build. The
  third file is the list of hashes.
- **Linux:** 204 of 210 files. The game pack, two licence archives and a small
  source archive differed for the same reasons, and two files that hold their
  hashes.

The Windows launcher contains the hash of the file list, so it differs too. The
two builds used the same engine and decoder files.

The page of the [engine](../tools/release/compact_godot/README.md#what-was-measured)
and the page of the [decoders](../tools/release/avif/README.md#what-was-measured)
say what was compared for them. No second computer has been tried.

## What the build does not check

The script does not import a game or play the result, and `version.json` says
so. Install the result, import your 1.1 folder and play a match before you give
it to anyone.

## Terms

Read the [code license](../LICENSE) and [artwork terms](CREDITS.md) before
sharing an installer or picture. Keep the source archive and licence files
in the installer.
