# Third-party components in the importer package

These notices cover the Python reference package built by `build_package.py`
in the development repository. For the components shipped with the Rust
importer, see the installed package's `licenses/` folder.

| Component | Where in the package | Source | Licence |
| --- | --- | --- | --- |
| CPython 3.14.4 interpreter and standard library | `runtime/python/` (`python.exe`, `python314.dll`, `python3.dll`, `python314.zip`, `DLLs/_ctypes.pyd`) | byte copies of members of the official embeddable CPython for 64-bit Windows, `python-3.14.4-embed-amd64.zip` from `https://www.python.org/ftp/python/3.14.4/`, pinned in `build_package.py` (`PYTHON_EMBED_*`) by its size, 12,034,740 bytes, and its SHA-256, `cda80a9b1e75c0f1b4f9872ca1b417f0d19bce32facc811aea9180e70fad5fb9`, the value python.org publishes on `https://www.python.org/downloads/release/python-3144/` (read 2026-10-21; the download had that hash, and the Authenticode signatures of its `python.exe` and `python314.dll` were Valid, signer Python Software Foundation). `python314.zip` is the PSF's own compiled standard library, unchanged; `python314._pth` is the one file of `runtime/python/` that `build_package.py` writes. The build reads the zip from a cache outside git, checks its size and hash first and refuses anything else (`python_embed_missing`, `python_embed_hash_mismatch`); the manifest records it as `python.assembled_from` | Python Software Foundation License, text in `licenses/PYTHON-LICENSE.txt`, the zip's own `LICENSE.txt` |
| libffi 3.x (`libffi-8.dll`) | `runtime/python/DLLs/` | the same zip | MIT, `Copyright (c) 1996-2022 Anthony Green, Red Hat, Inc and others`. The text ships in `licenses/PYTHON-LICENSE.txt`: the zip's `LICENSE.txt` carries libffi's MIT text (the section that opens `libffi - Copyright (c) 1996-2022`), and it is also quoted verbatim at the end of this file. An earlier version of this row said the installer did not ship it; the CPython 3.14.4 distribution does |
| OpenSSL 3.0.19 (`_hashlib.pyd`, `libcrypto-3.dll`) | `runtime/python/DLLs/` | the same zip: the copy of OpenSSL that CPython 3.14.4 for Windows bundles (the string `OpenSSL 3.0.19 27 Jan 2026` is in the DLL, and `ssl.OPENSSL_VERSION` of the same build prints it). Only these two files ship, for SHA-256 speed; not `_ssl.pyd`, not `libssl-3.dll`. A package built with `--without-openssl` carries neither and hashes with the interpreter's builtin `_sha2` | Apache License 2.0. OpenSSL's own licence text ships as `licenses/OPENSSL-LICENSE.txt`, a byte copy of `LICENSE.txt` at tag `openssl-3.0.19` of the OpenSSL repository (`https://raw.githubusercontent.com/openssl/openssl/openssl-3.0.19/LICENSE.txt`, fetched 2026-10-09 with the owner's permission, SHA-256 `7d5450cb2d142651b8afa315b5f238efc805dad827d91ba367d8516bc9d49e7a`), beside `licenses/OPENSSL-NOTICE.txt`, written by this project: component and version, the two files, and the copyright lines quoted from that tag's `README.md`. OpenSSL 3.0.19 has no NOTICE file at that tag. Both files ship only in a package built with OpenSSL; `packaging/notices/` holds them and `build_licenses` copies them. The full Apache-2.0 text is also in `licenses/PYTHON-LICENSE.txt` (the zip's `LICENSE.txt`), but that file does not name OpenSSL |
| Microsoft Visual C++ runtime (`vcruntime140.dll`, `vcruntime140_1.dll`) | `runtime/python/` | the same zip, unmodified (CPython 3.14.4 is built with Microsoft's compiler, `MSC v.1944`) | Microsoft Distributable Code, under the terms summarised in "Microsoft Visual C++ runtime terms" below, as the PSF passes it on: `licenses/PYTHON-LICENSE.txt` has the Python Software Foundation's "Additional Conditions for this Windows binary build" about Microsoft Distributable Code. One condition is not met by any build yet (the missing list below) |
| distlib simple launcher stub (`t64.exe`) | the first 108032 bytes of `SmokinGunsContent.exe` | `pip/_vendor/distlib/t64.exe` of the pip installed with the building CPython (the embeddable zip has no pip) | distlib licence (Python-style), text in `licenses/DISTLIB-LICENSE.txt` |
| Godot Engine export template (renamed `sg-content-worker.exe`) and `sg-content-worker.pck` | `runtime/godot/`, only when `--godot-exe` and `--worker-pack` are given. The same executable runs the map-worker kit (`runtime/maps/kit/`, below) | the project's own `windows_release_x86_64.exe` template and the worker pack built from `tools/content_importer/workers/godot/` | MIT for Godot itself plus the engine's bundled third-party licences. A package built with `--godot-exe` ships `licenses/GODOT-LICENSE.txt` (the engine's MIT notice) and `licenses/GODOT-COPYRIGHT.txt` (the components the engine binary says it bundles, with the text of the licences it names), byte copies of `tools/release/notices/`, both listed in the package manifest. The text was not typed or downloaded: the 4.7.2 release template wrote it through `Engine.get_license_text()`, `Engine.get_copyright_info()` and `Engine.get_license_info()`, formatted by `tools/release/godot_notices.gd`, and `tests/release/godot_notices_test.gd` pins the files; each starts with `Engine version: 4.7.2-stable (official), commit ed1daf0bf001b61586d9930840f2f1394092c079`. The build runs the template's `--version` and refuses to build (`godot_notices_missing`, `godot_notices_unreadable`, `godot_notices_no_version_header`, `godot_notices_engine_mismatch`) unless the header's version numbers, status, build name and commit agree with that line (the line carries 9 of the 40 commit digits; the body of the notices is not compared). A package without `--godot-exe` ships no engine and neither file. The notices are for that engine version only; the engine's text says "(see AUTHORS.md)" and no such file ships |
| tech3bsp, a Godot addon that reads Quake 3 BSP maps (`tech3bsp_reader.gd`, `BSPScene.gd` and its examples and shaders) | `app/content_importer/modules/maps/vendor/tech3bsp/` (every file of the folder, in every package; `maps/vendor/tech3bsp/` is the one non-Python tree `APP_SUBTREES` ships from `modules/`) | `https://github.com/daniel-abbott/tech3bsp`, commit `7adf74b7821db7c7c944343c65ae526ceed764f7` (the repository's only commit), vendored unmodified on 2026-10-09; `DERIVATION.md` and `manifest.json` in that folder give each file's SHA-256 and git blob id | MIT, `Copyright (c) 2025 Daniel Abbott`. The text ships as `licenses/TECH3BSP-LICENSE.txt`, a byte copy of the folder's `LICENSE` (the licence requires the notice to travel with copies). The map bake derives the generated reader from these files at run time; nothing else in the package is derived from them |

The map-worker kit (`runtime/maps/kit/`, only with `--map-kit-editor`) is not a third-party component: it is this repository's game code as text, the
importer's navigation tools and the settings files `project.binary` and `project.consumer.binary`, which the Godot editor writes (they are engine-format files
holding the project's own settings). It holds no engine; the engine it runs under is the Godot template above, whose licence note applies.

The kit's game code carries logic ported from the Smokin' Guns 1.1 sources (tag `v1.1`, commit `633725a6276cf2ab1be878d37fde0c953e79668a` of
`https://github.com/smokin-guns/SmokinGuns.git`), which are under the GNU GPL, version 2 or (at your option) any later version. The GPL notice for it is
`tools/release/notices/SMOKINGUNS-NOTICE.txt` and the licence text is `tools/release/notices/SMOKINGUNS-LICENSE.txt` (a byte copy of that commit's
`COPYING.txt`); the per-file derivation ledger is `planning/research/placeholder-poc/DIRTY_LICENSE.md`. Both files ship in this package's own `licenses/`
folder, in every package, kit or not: `build_licenses` copies them from `tools/release/notices/`, and the build refuses without them
(`smokinguns_notices_missing`). A release build also copies them into its own `licenses/` folder, beside this package, and carries the source code of the
build as an archive in its `source/` folder (the notice says where).

Still missing for a release, as of this file: the end-user terms the Microsoft Visual C++ runtime files require (the section on those terms below: distributors
and external end users must agree to terms that protect those files at least as much as Microsoft's own, and nothing in a build or its readme asks for that
agreement yet). This file is a list of what the package contains, not a legal conclusion.

Not in the package, by design: Pillow (the PNG/TGA work is the standard-library
`tga_png.py`), FFmpeg (only an executable named on the command line is ever run,
and only for the developer baseline OGG), any Smokin' Guns original asset, and
any file of the repository other than the importer code, the two unmodified
catalogue tools, the game code and settings of the map-worker kit (above; only
with `--map-kit-editor`, which a release always gives) and the notice files in
`licenses/`.

## Microsoft Visual C++ runtime terms

Read 2026-10-21, on the owner's go for the open licence items. `https://aka.ms/vs/18/redistribution` redirects to
`https://learn.microsoft.com/en-us/visualstudio/releases/2026/redistribution`, Microsoft's "Distributable Code for Visual Studio 2026" page: the
"Distributable List" (REDIST.TXT) that the Visual Studio licence terms refer to. Its "Visual C++ Runtime Files" entry lets the holder of a validly licensed
Visual Studio copy and distribute with their program, unmodified, any file of the Visual Studio folder `VC\redist` (where `vcruntime140.dll` and
`vcruntime140_1.dll` come from) except its `debug_nonredist` folders, subject to the licence terms of that Visual Studio. Of the same files taken from
Microsoft's download pages it says: "Distribution of the Visual C++ Runtime Redistributable package, merge modules, and individual binaries obtained from
those pages is limited to licensed Visual Studio users and is subject to its license terms."

The terms it refers to are the section "DISTRIBUTABLE CODE" of the Microsoft Software License Terms for Visual Studio Community 2026 (last updated
October 1, 2025; `https://visualstudio.microsoft.com/license-terms/vs2026-ga-community/`, read the same day in the document that page embeds). In short:
object code on the Distributable List may be copied and distributed in applications you develop, and you may let the distributors of those applications pass
it on. Whoever distributes it must add significant primary functionality to it in their application, require distributors and external end users to agree to
terms that protect it at least as much as Microsoft's terms, and indemnify Microsoft against claims about their application. They may not use Microsoft's
trademarks for the application or in a way that suggests Microsoft endorses it, and may not distribute the code so that any part of it falls under a licence
that requires source disclosure or a right for others to modify it (what Microsoft calls an "Excluded License").

How that reaches this package: this project does not build the two DLLs and holds no Visual Studio licence for them. They come unmodified inside the PSF's
distribution, built with Microsoft's compiler, and the PSF passes them on under its "Additional Conditions for this Windows binary build" in
`licenses/PYTHON-LICENSE.txt`: whoever further distributes programs that include the Microsoft Distributable Code must comply with Microsoft's restrictions
on distribution and, in particular, require distributors and external end users to agree to terms that protect it at least as much as Microsoft's own. The
importer is the significant functionality; the end-user agreement is the open item above.

Limits of this reading: the terms read are those of Visual Studio 2026, the version `aka.ms/vs/18` names; CPython 3.14.4 reports `MSC v.1944`, the Visual
Studio 2022 toolset, and the 2022 terms were not read. The separate "Microsoft Visual C++ v14 Redistributable and Runtime" licence terms (read the same day)
are those of the installer package an end user runs: they grant installation and use and forbid redistribution of that package, and they are not the route
these two files take. Nothing here is legal advice.

## libffi licence text

Source: `LICENSE.txt` of the pinned embeddable CPython 3.14.4 zip, whose `libffi-8.dll` the package ships (the same file ships as
`licenses/PYTHON-LICENSE.txt`; SHA-256 `935cf13e19f8c31b497d20b05d73623431a226b230c3599bc30fa3348979bc68`, the same bytes as the `LICENSE.txt` at
`sys.base_prefix` of the installed CPython 3.14.4, where it was read on 2026-10-20), lines 364-384, quoted verbatim between the fences:

```text
libffi - Copyright (c) 1996-2022  Anthony Green, Red Hat, Inc and others.
See source files for details.

Permission is hereby granted, free of charge, to any person obtaining
a copy of this software and associated documentation files (the
``Software''), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to
permit persons to whom the Software is furnished to do so, subject to
the following conditions:

The above copyright notice and this permission notice shall be
included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED ``AS IS'', WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```
