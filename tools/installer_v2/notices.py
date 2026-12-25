"""Collect dependency notices and the license summary for both installers."""
from __future__ import annotations

import io
import re
import subprocess
import tomllib
import zipfile
from pathlib import Path

import build_launcher

HERE = Path(__file__).resolve().parent
MANIFEST = HERE / "launcher/Cargo.toml"

TERMS = """The program is free software under the GNU General Public License, version 3
or later. Code from Smokin' Guns 1.1 keeps its GPL-2.0-or-later notices. See
LICENSE in the source archive and licenses/SMOKINGUNS-NOTICE.txt.
Artwork has its own terms. They are in licenses/HD-ARTWORK.txt,
licenses/FILIPPOV-WEAPONS.txt and hd_menu/BOOK_PHOTO_SOURCE.txt.
The player imports the maps, models, textures and sounds from a copy of
Smokin' Guns 1.1. They are not included.
"""
LINUX_TERMS = TERMS.replace("licenses/SMOKINGUNS-", "SmokinGunsContent/licenses/SMOKINGUNS-")
LOCAL = """This is a local build. It was not made or checked by the project. Its source
is the archive named in version.json, from the builder's own copy.
"""


def launcher_notices(sdk: Path) -> bytes:
    if sdk:
        sdk = sdk.resolve(strict=True)
    cargo = sdk / "cargo/bin/cargo.exe" if sdk else "cargo"
    home = sdk / "cargo" if sdk else Path(build_launcher.environment(None).get("CARGO_HOME", Path.home() / ".cargo"))
    return rust_notices(cargo, home, MANIFEST, "x86_64-pc-windows-msvc", build_launcher.environment(sdk), "Launcher ")


def rust_library_notices(env) -> list[tuple[str, bytes]]:
    sysroot = subprocess.run(["rustc", "--print", "sysroot"], env=env, check=True, capture_output=True, text=True)
    rust = Path(sysroot.stdout.strip()) / "share/doc/rust"
    licenses = sorted((rust / "licenses").glob("*.txt"))
    if not licenses:
        raise ValueError(f"No Rust license files in {rust}")
    texts = [("rust/" + path.relative_to(rust).as_posix(), path.read_bytes())
             for path in (rust / "COPYRIGHT-library.html", *licenses)]
    if not all(text.strip() for _, text in texts):
        raise ValueError(f"Empty Rust license file in {rust}")
    return texts


def rust_notices(cargo, home, manifest, target, env, prefix="", library=()) -> bytes:
    result = subprocess.run(
        [str(cargo), "tree", "--manifest-path", str(manifest), "--locked", "--offline",
         "--target", target, "-e", "normal,build", "--prefix", "none",
         "--format", "{p}"], env=env, check=True,
        capture_output=True, text=True, encoding="utf-8")
    locked = {(p["name"], p["version"]): p for p in tomllib.loads(manifest.with_name("Cargo.lock").read_text(encoding="utf-8"))["package"]}
    selected = set()
    for line in result.stdout.splitlines():
        match = re.fullmatch(r"([^ ]+) v([^ ]+)(?: \(.*\))?", line)
        if not match:
            raise ValueError(f"Unexpected cargo tree line: {line}")
        key = match.group(1), match.group(2)
        if key not in locked:
            raise ValueError(f"Dependency missing from Cargo.lock: {key}")
        if "source" in locked[key]:
            if locked[key]["source"] != "registry+https://github.com/rust-lang/crates.io-index":
                raise ValueError(f"Unsupported dependency source: {key}")
            selected.add(key)
    if not selected:
        raise ValueError("Cargo tree did not report registry dependencies")
    registry = home / "registry/src"
    files = []
    index = [f"{prefix}Rust dependencies for {target}", ""]
    for name, version in sorted(selected):
        matches = list(registry.glob(f"*/{name}-{version}"))
        if len(matches) != 1:
            raise ValueError(f"Expected one registry source for {name} {version}; found {len(matches)}")
        root = matches[0]
        package = tomllib.loads((root / "Cargo.toml").read_text(encoding="utf-8"))["package"]
        if (package["name"], package["version"]) != (name, version):
            raise ValueError(f"Registry metadata mismatch: {name} {version}")
        notice_files = {p for p in root.iterdir() if p.is_file() and p.name.lower().startswith(("license", "licence", "copying", "notice"))}
        if package.get("license-file"):
            license_file = (root / package["license-file"]).resolve(strict=True)
            if not license_file.is_relative_to(root.resolve()) or not license_file.is_file():
                raise ValueError(f"Invalid license-file: {name} {version}")
            notice_files.add(license_file)
        if name == "libz-ng-sys":
            notice_files.add(root / "src/zlib-ng/LICENSE.md")
        if not notice_files:
            raise ValueError(f"No license or notice files found: {name} {version}")
        index.append(f"{name} {version}: {package.get('license', 'see included license file')}")
        for file in sorted(notice_files):
            files.append((f"{name}-{version}/{file.relative_to(root).as_posix()}", file.read_bytes()))
    output = io.BytesIO()
    with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("README.txt", "\n".join(index) + "\n")
        for path, contents in [*files, *library]:
            archive.writestr(path, contents)
    return output.getvalue()
