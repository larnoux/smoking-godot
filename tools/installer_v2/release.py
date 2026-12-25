"""Package the audited Installed build as Windows Setup."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile
import zipfile

HERE = Path(__file__).resolve().parent
# Cached bytecode would count as an extra file in the fresh copy of the source tree.
sys.dont_write_bytecode = True
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))
import notices
import pack
import release_art
import release_repository
import windows_setup
from source_archive import verify_archive
from content_importer.modules.maps.pck_table import read_pack
from branding import art
from branding.build import version_parts

SETUP = pack.NAME + " Setup.exe"
ROOT = HERE.parents[1]
ZIP_README = "licenses/PACKAGE.txt"
BOOK_NOTE = "hd_menu/BOOK_PHOTO_SOURCE.txt"


def read_decoder(path):
    reader = (ROOT / release_art.READER).read_text(encoding="utf8")
    return release_art.decoder(path, release_art.WINDOWS_DECODER, release_art.WINDOWS_NOTICES, reader)


def check_artwork(files, index, local):
    release_art.check_game(files, ROOT)
    if not local:
        release_art.check_release(files, index)


def stage_menu(data, art, decoder, index, local):
    files = release_art.stage(art, data)
    check_artwork(files, index, local)
    notes = {BOOK_NOTE: (HERE / "BOOK_PHOTO_SOURCE.txt").read_bytes()}
    for name, blob in (decoder | notes).items():
        target = data / name
        target.parent.mkdir(parents=True, exist_ok=True)
        with target.open("xb") as output:
            output.write(blob)
    return {name: digest for name, (_, digest) in files.items()}


def version_key(value):
    key = version_parts(value)
    pack.require(value == ".".join(map(str, key)), "Use four canonical Windows version numbers")
    return key


def previous_pairs(version, records):
    current = version_key(version)
    lines = []
    for old, record in records.items():
        pack.require(version_key(old) < current, "Setup must be newer than every supported release")
        pair = [record[name] for name in ("inventory", "launcher")]
        pack.require(all(re.fullmatch("[a-f0-9]{64}", s) for s in pair), "Invalid previous release hash")
        lines.append(":".join(pair))
    return "\n".join(lines)


def check_packs(standard, setup):
    def entries(path):
        table = read_pack(path)
        with path.open("rb") as stream:
            result = {}
            for item in table.entries:
                stream.seek(item.offset)
                result[item.path] = hashlib.sha256(stream.read(item.size)).digest()
        return result

    a, b = entries(standard), entries(setup)
    config = "res://project.binary"
    pack.require(a.pop(config) != b.pop(config), "Missing installer project settings")
    if a != b:
        changed = sorted(k for k in a.keys() | b.keys() if a.get(k) != b.get(k))
        raise ValueError(f"Setup differs from the audited game: {changed[:6]}")


def stage_game(archive, data):
    names = set()
    for entry in archive.infolist():
        if entry.is_dir():
            continue
        name = pack.relative(entry.filename.replace("\\", "/"))
        pack.require(name.casefold() not in names, f"Duplicate file: {name}")
        names.add(name.casefold())
        if name.casefold().startswith("content/"):
            raise ValueError("Never package a prepared content store")
        if name == ZIP_README or name not in ("SmokinGuns.exe", "SmokinGuns.pck", "version.json") and not name.startswith(
                ("SmokinGunsContent/", "source/", "licenses/")):
            continue
        target = data / name
        target.parent.mkdir(parents=True, exist_ok=True)
        with archive.open(entry) as src, target.open("xb") as dest:
            shutil.copyfileobj(src, dest)
    metadata = json.loads((data / "version.json").read_bytes())
    pack.require(metadata["content_route"] == "installed" and "packed_store" not in metadata,
                 "Only data-free Installed builds can produce Setup")
    pack.require((data / "SmokinGunsContent/SmokinGunsContent.exe").is_file(), "Missing native importer")
    pack.require(len(list((data / "source").glob("smoking-source-*.zip"))) == 1, "Missing source archive")
    worker = data / pack.WORKER
    pack.require(pack.digest(worker) == pack.digest(data / "SmokinGuns.exe"), "Worker engine mismatch")
    worker.unlink()
    return metadata


def stage_source(data, metadata, commit, index, files, local):
    facts = metadata["source_archive"]
    source, = (data / "source").iterdir()
    pack.require(metadata["dirty"] is False and facts["prefix"] == "smoking-source-" + metadata["commit"] + "/",
                 "Wrong source revision")
    verify_archive(source, facts, commit, index, files if local else None)
    facts.update(repository=None if local else release_repository.REPOSITORY,
                 index_sha256=hashlib.sha256(index).hexdigest(),
                 development_commit=json.loads(index)["source_commit"])
    if local:
        facts["modified_files"] = release_repository.modified(index, files)
    metadata["official"] = not local


def write_version(data, metadata, artwork):
    metadata.pop("distribution", None)
    metadata.update(artwork=artwork, terms=(notices.TERMS if metadata["official"] else notices.LOCAL + notices.TERMS))
    (data / "version.json").write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf8")


def check_payload(data, allowed=()):
    for path in data.rglob("*"):
        if not path.is_file():
            continue
        relative = path.relative_to(data).as_posix()
        if relative in allowed or relative == BOOK_NOTE:
            continue
        name = relative.lower()
        if (name.startswith(("hd_menu/", "menuavif/", "content/", "assets/"))
                or path.name.lower().startswith(("vcruntime", "msvcp"))
                or path.suffix.lower() in {".pk3", ".bsp", ".avif", ".ttf", ".otf"}
                or (name.startswith("setup/") and name not in {
                    "setup/table.webp", "setup/previous.png", "setup/next.png", "setup/manage.ico"})):
            raise ValueError(f"Unexpected Windows payload: {name}")


def stage_notices(data, local):
    for name in ("FILIPPOV-WEAPONS.txt", "HD-ARTWORK.txt"):
        artwork = HERE.parent / "release/notices" / name
        pack.require((data / "licenses" / name).read_bytes() == artwork.read_bytes(),
                     f"Artwork notice differs from release source: {name}")
    (data / "licenses/SOURCE_LAYOUT.txt").write_text(
        (notices.LOCAL if local else "") + notices.TERMS + "\n"
        "GameData/source contains the game, importer, Windows launcher and Setup sources.\n"
        "See version.json for the revision and SHA-256 and .release-sync.json for individual files.\n"
        "Setup graphics come from the menu artwork; see HD-ARTWORK.txt and FILIPPOV-WEAPONS.txt.\n"
        "For the album portrait see hd_menu/BOOK_PHOTO_SOURCE.txt and SMOKIN_GUNS_LICENSE.txt.\n"
        "For Valeriy Filippov's weapon artwork see FILIPPOV-WEAPONS.txt.\n"
        "For HD artwork credits and terms see HD-ARTWORK.txt.\n"
        "Keep the font licenses in hd_menu/fonts and the libavif and dav1d notices here.\n"
        "See LAUNCHER-RUST-NOTICES.zip here and the importer notices in SmokinGunsContent/licenses.\n",
        encoding="utf8")


def build(args, previous, index, files):
    pack.require(pack.digest(args.zip) == args.sha256.lower(), "Build ZIP changed after its scan")
    pack.require(not args.out.exists(), f"Use a new output directory: {args.out}")
    decoder = read_decoder(args.decoder)
    with tempfile.TemporaryDirectory(prefix=".setup-", dir=args.out.parent) as scratch:
        stage = Path(scratch)
        data = stage / "app/GameData"
        with zipfile.ZipFile(args.zip) as archive:
            metadata = stage_game(archive, data)
        stage_source(data, metadata, args.release_commit, index, files, args.local_build)
        game = data / "SmokinGuns.pck"
        check_packs(game, args.pack)
        shutil.copyfile(args.pack, game)
        artwork = stage_menu(data, args.art, decoder, index, args.local_build)
        write_version(data, metadata, artwork)
        stage_notices(data, args.local_build)
        rc = stage / "rc"
        art.build(release_art.setup_art(args.art, index, args.local_build), data / "Setup", rc, pack.NAME, args.version)
        windows_setup.resources(args.rc, rc, data, args.version)
        (data / "licenses/LAUNCHER-RUST-NOTICES.zip").write_bytes(notices.launcher_notices(args.sdk))
        (data / "README.txt").write_text(
            f"Smokin' Guns for Windows {args.version}\nBuild {metadata['build']}\n"
            + (notices.LOCAL if args.local_build else "") +
            "Use Play or Manage Smokin' Guns in Start. Import assets from Smokin' Guns 1.1.\n"
            "Additional weapon artwork by Valeriy Filippov (https://wallerion.artstation.com/).\n"
            "See licenses/FILIPPOV-WEAPONS.txt for the models covered and their terms.\n"
            "See licenses/HD-ARTWORK.txt for HD artwork credits and terms.\n"
            "The program is free software under the GNU GPL. See licenses/SOURCE_LAYOUT.txt,\n"
            "version.json, source and SmokinGunsContent/licenses.\n",
            encoding="utf8")
        check_payload(data, artwork.keys() | decoder.keys())
        report = pack.finish(stage, args.sdk, rc, args.version, previous)
        report.update(build=metadata["build"], commit=metadata["commit"], dirty=metadata["dirty"],
                      official=metadata["official"], file=SETUP, zip_sha256=args.sha256.lower(),
                      game=pack.describe(game), source_archive=metadata["source_archive"],
                      importer=pack.describe(data / "SmokinGunsContent/SmokinGunsContent.exe"), artwork=artwork,
                      decoder={name: hashlib.sha256(blob).hexdigest() for name, blob in decoder.items()},
                      branding="menu artwork", store_smoke=metadata["store_smoke"]["status"])
        deliver = stage / "publish"
        deliver.mkdir()
        (stage / SETUP).rename(deliver / SETUP)
        (deliver / (SETUP + ".sha256")).write_text(report["package"]["sha256"] + "  " + SETUP + "\n",
                                                    encoding="ascii", newline="\n")
        (deliver / "build.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf8")
        deliver.rename(args.out)
    print(json.dumps(report))


def compiler():
    found = shutil.which("rc.exe")
    if found:
        return Path(found)
    kits = Path(os.environ.get("ProgramFiles(x86)", "C:/Program Files (x86)")) / "Windows Kits/10/bin"
    choices = sorted(kits.glob("10.*/x64/rc.exe"), key=lambda p: tuple(map(int, p.parents[1].name.split("."))))
    pack.require(choices, "Install the Windows SDK or set SG_RC_EXE")
    return choices[-1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--preflight", action="store_true")
    for name in ("rc", "sdk", "zip", "pack", "out", "repository"):
        parser.add_argument("--" + name, type=Path, required=name == "repository")
    parser.add_argument("--art", type=Path, help="artwork folder with art.json (default: release_art in --repository)")
    parser.add_argument("--decoder", type=Path, required=True, help="folder with MenuAVIF.exe, dav1d.dll and their licence texts")
    parser.add_argument("--local-build", action="store_true",
                        help="accept a committed change in your own copy and mark the result as unofficial")
    parser.add_argument("--release-commit", required=True)
    parser.add_argument("--version")
    parser.add_argument("--sha256")
    args = parser.parse_args()
    args.art = args.art or args.repository / release_art.FOLDER
    index, files = release_repository.verify(ROOT, args.repository, args.release_commit,
                                             pristine=args.preflight, local=args.local_build)
    config = json.loads((HERE / "windows_releases.json").read_bytes())
    args.version = args.version or config["candidate"]
    previous = previous_pairs(args.version, config["previous"])
    args.rc = (args.rc or compiler()).resolve(strict=True)
    pack.require(shutil.which("ffmpeg"), "ffmpeg required for Windows Setup")
    if args.preflight:
        check_artwork(release_art.load(args.art), index, args.local_build)
        release_art.setup_art(args.art, index, args.local_build)
        read_decoder(args.decoder)
        print(args.version)
        return
    if not all((args.zip, args.pack, args.out, args.sha256)):
        parser.error("Provide --zip, --pack, --sha256 and --out")
    build(args, previous, index, files)


if __name__ == "__main__":
    main()
