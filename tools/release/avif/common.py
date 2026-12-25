# SPDX-License-Identifier: GPL-2.0-or-later
"""Pinned downloads and the accepted decoder hashes, shared by both builders."""
import hashlib
from pathlib import Path
import re
import shutil
import tarfile
from typing import NamedTuple
import urllib.request

READER = Path(__file__).resolve().parents[3] / "scripts/presentation/hd_menu/avif.gd"
LICENSES = {"LIBAVIF-LICENSE.txt": "libavif-1.4.2/LICENSE", "DAV1D-COPYING.txt": "dav1d-1.5.5/COPYING"}
CONSTANTS = {
    "MenuAVIF.exe": '    "MenuAVIF.exe": "{}",',
    "dav1d.dll": 'const DECODER := "{}"',
    "MenuAVIF": 'const LINUX_DECODER := "{}"',
}


class Pin(NamedTuple):
    name: str
    size: int
    sha256: str
    url: str


LIBAVIF = Pin("libavif-1.4.2.tar.gz", 14665927,
              "2b645287340ba5a631d268b551dc2d72bd73ac33335962dd36dcdb6d8366921d",
              "https://codeload.github.com/AOMediaCodec/libavif/tar.gz/refs/tags/v1.4.2")
DAV1D = Pin("dav1d-1.5.5.tar.xz", 1051484,
            "ca96b1d0ba3f01f55de7231d775892b64994ba061aaeeaaa4f662a390b3abf9e",
            "https://downloads.videolan.org/pub/videolan/dav1d/1.5.5/dav1d-1.5.5.tar.xz")


def sha256(path):
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def check(path, pin):
    size, digest = path.stat().st_size, sha256(path)
    if (size, digest) != (pin.size, pin.sha256):
        raise ValueError(f"{path} is not the pinned {pin.name}: {size} bytes, SHA-256 {digest}")


def fetch(pin, folder):
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / pin.name
    if not path.exists():
        print(f"Downloading {pin.url}", flush=True)
        partial = folder / (pin.name + ".part")
        with urllib.request.urlopen(pin.url, timeout=60) as response, partial.open("wb") as file:
            shutil.copyfileobj(response, file)
        check(partial, pin)
        partial.replace(path)
    check(path, pin)
    return path


def extract_sources(downloads, work):
    for pin in (LIBAVIF, DAV1D):
        with tarfile.open(fetch(pin, downloads)) as archive:
            archive.extractall(work, filter="data")


def new_folder(path):
    path = path.resolve()
    if path.exists() and (not path.is_dir() or any(path.iterdir())):
        raise ValueError(f"Choose a new or empty folder: {path}")
    path.mkdir(parents=True, exist_ok=True)
    return path


def deliver(files, work, output):
    for source in files:
        shutil.copy(source, output / source.name)
    for name, source in LICENSES.items():
        shutil.copyfile(work / source, output / name)


def accepted(reader=READER):
    text = reader.read_text(encoding="utf-8")
    hashes = {}
    for name, line in CONSTANTS.items():
        found = re.findall("^" + re.escape(line).replace(r"\{\}", "([0-9a-f]{64})") + "$", text, re.MULTILINE)
        if len(found) != 1:
            raise ValueError(f"Expected one accepted hash for {name} in {reader}")
        hashes[name] = found[0]
    return hashes


def report(output, names, print_constants, reader=READER):
    pins = accepted(reader)
    built = {name: sha256(output / name) for name in names}
    for name, digest in built.items():
        print(f"{digest}  {output / name}")
        print("  equals the hash the game accepts" if digest == pins[name]
              else f"  DIFFERENT: the game accepts only {pins[name]}")
    if print_constants:
        print(f"Lines for {reader.name}:")
        for name, digest in built.items():
            print(CONSTANTS[name].format(digest))
        return 0
    if all(digest == pins[name] for name, digest in built.items()):
        return 0
    print("The game refuses a decoder with another hash. --print-constants shows the lines to change.")
    return 3


def add_options(parser):
    parser.add_argument("output", type=Path, help="new or empty folder for the decoder and its licences")
    parser.add_argument("--downloads", type=Path, help="keep the pinned downloads here, and use those already present")
    parser.add_argument("--print-constants", action="store_true",
                        help="print the avif.gd lines that accept this build, and exit 0 even if the hashes differ")
