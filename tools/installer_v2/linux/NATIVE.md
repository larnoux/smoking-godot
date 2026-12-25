# Smokin' Guns for Linux

Download **Smokin-Guns-Setup-Linux-x86_64.run** and its **.sha256** from the
same release. Open a terminal in the download folder and run

```sh
sha256sum -c Smokin-Guns-Setup-Linux-x86_64.run.sha256 &&
chmod +x Smokin-Guns-Setup-Linux-x86_64.run &&
./Smokin-Guns-Setup-Linux-x86_64.run
```

Choose **Install**, then **Play now**. Browse to your own Smokin' Guns 1.1
folder in asset setup. Allow several minutes for conversion and 5 GB free
if downloading the originals. Setup never modifies your original files.

The graphical installer uses X11 or XWayland and a system sans-serif font.
Use Tab or the arrow keys to move, Space or Enter to select and Esc to close.
With no usable display or font, run from a terminal. Use `--text` to force
the terminal menu.
There, type **I** and press Enter to install, then press Enter to play.

Use **Play Smokin' Guns** or **Manage Smokin' Guns** from Applications.
Reopen the download to update or repair program files. This installer checks
the installed version and refuses older builds even in unattended mode.

Setup checks the target filesystem before staging. It allows at least
200 MB for application files plus 3.6 GB for a fresh local import.
It checks the content filesystem again before opening asset setup or
running a direct import. A download can require 4.8 GB at that point.
If less is available, use a local 1.1 folder. When the filesystem does
not report available space, check it manually.

Uninstall keeps imported assets and preferences by default. Review the
sizes and select any verified imported assets or recognized game settings
you also want removed. Unchecked items, unknown files, saves and original
1.1 files stay in place. Some cache and report files can remain. In the
terminal, confirm with `REMOVE`. Unattended `uninstall -y` removes only
the application and its unmodified desktop entries.

## Compatibility

Use a regular desktop account on x86-64 Linux with glibc, Godot 4.8 compatible
graphics drivers and a desktop session. The installer, launcher and importer
are static executables. Godot uses the system glibc and graphics stack.
No sudo, Wine, Python, FUSE or separately installed Godot is needed.
Use a writable local filesystem supporting execution, symlinks, flock and
renameat2 with RENAME_NOREPLACE. ARM, musl-only systems and network drives
are outside this build's target. On the HD tabletop, select the green book
to switch between the HD and original artwork. If the tabletop is missing or
cannot load, the game shows its standard menu.

The default install is under ~/.local/share. An absolute XDG_DATA_HOME
overrides it. Use the same environment when installing and playing.
Terminal commands are available even without a desktop menu.

```sh
sg="${XDG_DATA_HOME:-$HOME/.local/share}/smokin-guns/smokin-guns"
"$sg" verify
"$sg" import --source "/path/to/Smokin' Guns 1.1"
"$sg" play
"$sg" manage
"$sg" uninstall
```

The Content directory beside the launcher stores local generations. Old
generations are retained because the Linux game cannot hold Windows file
leases. Allow extra space for updates. Keep the download for repairs.

## Build Linux Setup

Linux Setup is built on Windows, from the finished Windows Setup of the same
version. Build that first. The two installers then hold the same game: the
builder unpacks the Windows installer, exports the game again for Linux from
the source archive inside it, and stops if any game file differs.

### What you need

- The Windows output folder. It holds Setup and `build.json`.
- Python 3.11 or newer and FFmpeg.
- A Godot 4.8 editor of the commit named in `tools/installer/reference_release.json`.
- `templates/linux_release.x86_64` from the official Godot 4.8 export templates.
  The builder checks its SHA-256 against `linux_engine` in the same file.
- The output folder of the [Linux decoder build](../../release/avif/README.md).
  `MenuAVIF` must have the hash in `scripts/presentation/hd_menu/avif.gd`. The
  folder must also hold `LIBAVIF-LICENSE.txt`, `DAV1D-COPYING.txt` and
  `GLIBC-LICENSES.txt`.
- Cargo with the `x86_64-unknown-linux-musl` standard library, and `rust-lld`.

Point Cargo at the linker before you start:

```powershell
$env:CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER = '<path to rust-lld.exe>'
$env:CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_RUSTFLAGS = '-C link-self-contained=yes'
```

### Build

Take `$sha` from the `.sha256` file beside Windows Setup and `$commit` from
`source_archive.commit` in `build.json`. Run the builder from a checkout of that
commit. `$scratch` and `$out` must be new folders outside the checkout.

```powershell
python tools/installer_v2/linux/native_release.py --windows $windows --commit $commit --sha256 $sha --engine $template --decoder $decoder --editor $editor --scratch $scratch --output $out
```

The result is `Smokin-Guns-Setup-Linux-x86_64.run` with its `.sha256` file.
You can delete `$scratch` afterwards.

The menu images, fonts, photo credit and artwork notices come from the Windows
installer. Setup carries one copy of Godot. It writes separate game and import
worker executables and verifies both before switching to the new installation.
The source archive named in `version.json` includes the Linux sources. When
`source/linux.zip` is present, unpack it over that tree for new or changed
Linux sources. A local Windows build gives a local Linux build, and both say
so in `version.json`.

### Check

Run the installer as an ordinary user on a disposable Linux account. Install,
import from a 1.1 folder, play, repair and remove. `play --headless` checks the
start without a window or sound.
