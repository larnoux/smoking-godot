# AVIF decoder for the HD menu

The menu pictures are 8-bit AVIF files. Godot does not read AVIF here, so the
game starts a small separate program, `MenuAVIF`, once per picture. It is
[decoder.c](decoder.c) with libavif 1.4.2 and dav1d 1.5.5. The game starts a
decoder only if its SHA-256 is one of the constants in
[avif.gd](../../../scripts/presentation/hd_menu/avif.gd). Without an accepted
decoder the standard menu is used.

## Windows x64

You need Python 3.12 or newer and Visual Studio Build Tools with the "Desktop
development with C++" workload:

- MSVC toolset 14.50.35717, whose `cl.exe` reports version 19.50.35729
- Windows SDK 10.0.26100.0

Build Tools 18.5.1 (build 11716.220) contains both. Microsoft lists
[fixed-version installers](https://learn.microsoft.com/en-us/visualstudio/releases/2026/release-history);
a newer Build Tools version may bring another toolset. Then run:

```powershell
python tools/release/avif/build_windows.py C:\new-folder
```

The folder receives `MenuAVIF.exe`, `dav1d.dll` and the two licence texts. The
script finds Visual Studio itself and refuses another compiler version unless
you pass `--allow-other-toolset`. It does not change your Python or PATH.

## Linux x86-64

On Windows with WSL2, or on Linux, run:

```sh
python tools/release/avif/build_linux.py new-folder
```

- **On Windows** it imports a temporary Ubuntu 24.04 distribution named
  `menu-avif-build`, builds in it, and unregisters it. Other distributions stay
  as they are. Allow 2 GB of free disk space.
- **On Linux** it needs Ubuntu 24.04 with the exact package versions listed in
  `PACKAGES` in [build_linux.py](build_linux.py). In a fresh container or
  virtual machine with `python3`, add `--install-packages` as root to install
  them. Do not use that option on a system you work on: it can downgrade
  packages.

The packages come from the Ubuntu archive as it was on 2026-12-21, through
[snapshot.ubuntu.com](https://snapshot.ubuntu.com). The normal archive replaces
old versions when updates appear, and other versions can give another hash. The
script refuses them unless you pass `--allow-other-packages`.

The result is one static `MenuAVIF` that needs no shared library, the two
licence texts and `GLIBC-LICENSES.txt`.

## Options of both scripts

- `--downloads FOLDER` keeps the downloads and uses files already there, for a
  build without most of the network traffic. Every file is checked.
- `--print-constants` prints the lines to put in `avif.gd` so that the game
  accepts this build.

The exit code is 0 if every hash equals the accepted one, 3 if the build worked
but a hash differs, and 1 after an error. With `--print-constants` a finished
build always exits 0.

After changing `avif.gd`, search the repository for the old hash. The Setup
packager also checks `dav1d.dll`.

## Pinned downloads

| File | Used for | Bytes | SHA-256 |
| --- | --- | --- | --- |
| [libavif 1.4.2](https://codeload.github.com/AOMediaCodec/libavif/tar.gz/refs/tags/v1.4.2) | both | 14665927 | 2b645287340ba5a631d268b551dc2d72bd73ac33335962dd36dcdb6d8366921d |
| [dav1d 1.5.5](https://downloads.videolan.org/pub/videolan/dav1d/1.5.5/dav1d-1.5.5.tar.xz) | both | 1051484 | ca96b1d0ba3f01f55de7231d775892b64994ba061aaeeaaa4f662a390b3abf9e |
| [Meson 1.12.1](https://pypi.org/project/meson/1.12.1/) | Windows | 1108668 | 930bc7542cbd9f57009e182fd014eba48cf1a0180a7b9006d2d32d8f168d8b02 |
| [NASM 2.16.03](https://www.nasm.us/pub/nasm/releasebuilds/2.16.03/win64/nasm-2.16.03-win64.zip) | Windows | 513543 | 3ee4782247bcb874378d02f7eab4e294a84d3d15f3f6ee2de2f47a46aa7226e6 |
| [Ninja 1.12.1](https://github.com/ninja-build/ninja/releases/download/v1.12.1/ninja-win.zip) | Windows | 275425 | f550fec705b6d6ff58f2db3c374c2277a37691678d6aba463adcbb129108467a |
| [CMake 4.2.3](https://github.com/Kitware/CMake/releases/download/v4.2.3/cmake-4.2.3-windows-x86_64.zip) | Windows | 50391842 | eb4ebf5155dbb05436d675706b2a08189430df58904257ae5e91bcba4c86933c |
| [Ubuntu Base 24.04.5](https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release/ubuntu-base-24.04.5-base-amd64.tar.gz) | Linux, from Windows | 30028293 | e77b6f10c2590cef872b33ee9f635a0e3fd1f57fb074c0e52b5c7f56147a0c86 |

## What was measured

All builds ran on one Windows 11 computer, each script twice, in different
folders.

- `dav1d.dll`: both builds equal the hash the game accepts.
- Linux `MenuAVIF`: both builds equal the hash the game accepts.
- `MenuAVIF.exe`: both builds equal the hash the game accepts.

Another computer, compiler version or Windows SDK update has not been measured.

## Protocol

Each run reads a little-endian uint32 slot, a uint32 length and that many AVIF
bytes, and writes a packed RGB8 picture without a header. The slot fixes the
picture size. The first twelve slots are the menu archive members in numeric
order; the next five are single-player, multiplayer, settings, connect and
loading wood. The program ends itself after 15 seconds.

## Licences

`decoder.c` and the scripts are GPL-2.0-or-later. libavif and dav1d are under
BSD 2-Clause licences, and libavif contains parts of libyuv under BSD 3-Clause.
Ship `LIBAVIF-LICENSE.txt` and `DAV1D-COPYING.txt` with the decoder.

The Linux program also contains the GNU C Library, under LGPL-2.1-or-later, and
small parts of the GCC runtime, under GPL-3.0-or-later with the GCC Runtime
Library Exception. `build_linux.py` writes `GLIBC-LICENSES.txt`, which names the
Ubuntu source packages and holds the glibc licence texts of the system that built
the program. Ship it with the Linux decoder. The build stops if a licence text is
missing.
