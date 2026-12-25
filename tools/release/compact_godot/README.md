# Build the compact Windows engine

The Windows game and its content importer run on one small Godot 4.8 release
template. A matching editor builds the map kit and is never shipped. This folder
builds both from the official Godot source. A second script then packs the
template, the importer files and the notices into the engine reference ZIP that
the installer build reads.

Run all commands in PowerShell from the root of the checkout.

## What you need

| Tool | Exact version |
| --- | --- |
| Windows | x64 |
| Python | 3.14 x64 |
| Visual Studio Build Tools 2026, C++ x64 tools | toolset 14.50.35717, `cl.exe` 19.50.35729 |
| Windows SDK | 10.0.26100.0 |
| Git | any recent version |

The script checks Python, the compiler and the SDK, and stops when one differs.
It downloads the rest (209 MB) and checks each size and SHA-256 before use:

| Download | From |
| --- | --- |
| Godot 4.8-stable source, commit `6b1d9928daae3867beddb1110a99468b4b09cf34` | `godotengine/godot` |
| ANGLE static libraries `chromium/7219` | `godotengine/godot-angle-static` |
| AccessKit 0.23.1 | `godotengine/godot-accesskit-c-static` |
| SCons 4.11.1 wheel | PyPI |

The full addresses and hashes are at the top of [build.py](build.py). SCons is
unpacked in the build folder. Your own Python packages are not touched.
ANGLE `chromium/8118.1`, which Godot 4.8 fetches by default, does not link with
this compiler.

## 1. Build the engine

```powershell
py -3.14 tools/release/compact_godot/build.py --source C:\godot-build --out work/engine --downloads work/downloads
```

`--source` and `--out` must be new folders. Keep the source path short, at most
100 characters and without a space. To work offline, put the four archives in
the downloads folder first. Lower `--jobs` (default 6) if memory runs out.

On a 16-thread desktop the template took 8 minutes and the editor 11. The source
folder grew to about 6.5 GB. The script then prints the size and SHA-256 of both
files, and whether each equals its pin. The template is pinned in
`tools/installer/reference_release.json`, the editor in [build.py](build.py).

| File in `work/engine` | Bytes | SHA-256 |
| --- | ---: | --- |
| `godot.windows.template_release.x86_64.exe` | 40,589,824 | `09c622bc6e873d00c90143ba2a23cfa3cede85f04be84e1e1ebd1a60abfdff71` |
| `godot.windows.editor.x86_64.exe` | 101,208,576 | `5840ce1bc253011df1e5bde3cd3a56bae462adc4a6b51d8a6d2fc3fd89e63c32` |

You can delete the source folder afterwards.

## 2. Build the reference ZIP

```powershell
py -3.14 tools/installer/build_reference.py --template work/engine/godot.windows.template_release.x86_64.exe --editor work/engine/godot.windows.editor.x86_64.exe --out work/reference
```

This takes about a minute. The output must be a new folder inside `work`. The
script runs the template once, without a window, to write Godot's licence and
copyright notices, and stops if they differ from the two files in
`tools/release/notices/compact`. It then writes the ZIP and `pins.json`, and
lists under `differs` what does not match
`tools/installer/reference_release.json`. An empty list means that your files
are the pinned ones.

## If your files differ

Another compiler, another SDK or any change to the game scripts in the map kit
gives other hashes. That is a normal result. The installer build accepts only
the pinned files, so record yours:

```powershell
py -3.14 tools/installer/build_reference.py --template work/engine/godot.windows.template_release.x86_64.exe --editor work/engine/godot.windows.editor.x86_64.exe --out work/reference-mine --pin
git commit -m "Pin my engine build" tools/installer/reference_release.json
```

* To build with a compiler or SDK that this page does not name, add
  `--other-toolchain` to the first command.
* If the notices differ, add `--write-notices`, read the change with `git diff`
  and commit it too.
* The Linux engine is not built here. Its pin is the official
  `templates/linux_release.x86_64` of the Godot 4.8-stable export templates and
  is kept as it is.

## What was measured

* Two builds of the engine, in two folders and with 6 and 4 jobs, gave the same
  bytes for the template and for the editor. Both ran on one machine with the
  tools listed above. A second machine has not been tried.
* The build passes three settings for this. `/d1trimfile` removes the build
  folder from the file names inside the program. `/Brepro` replaces the link time
  with a hash. `PYTHONHASHSEED=0` fixes a random number in the editor.
* An earlier template (40,591,360 bytes, SHA-256 `84fad8f7...`) was built without
  these settings. It contains the path of its build folder and its link time, so
  this recipe cannot give the same bytes.
* Two builds of the reference ZIP from the same sources, in two folders, gave the
  same bytes.
* Two different builds of the editor gave the same importer files and map kit.

## Options

[small.py](small.py) lists the modules the template leaves out. The template
uses full link-time optimization and `optimize=size_extra`. Vulkan and
Direct3D 12 are off. OpenGL 3 runs through ANGLE, which needs the ASTC decoder,
so the command line turns that module on again.

The editor is built without link-time optimization. Its class reference keeps
only the Korean translation, because compiling all of them together needs many
gigabytes of memory. This does not affect the template or the map kit.

## Notices

Step 2 already checks the notices. To write them alone:

```powershell
py -3.14 tools/release/compact_godot/notices.py --template work/engine/godot.windows.template_release.x86_64.exe --editor work/engine/godot.windows.editor.x86_64.exe --out work/engine-notices
```

Anyone who passes the template on must pass `GODOT-LICENSE.txt` and
`GODOT-COPYRIGHT.txt` on with it. The reference ZIP carries both.
