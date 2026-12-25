"""Pin a build to one commit and export its exact files.

An official build needs the published branch. --local-build accepts any origin and branch."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import re
import stat
import subprocess
import sys
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from source_archive import checked_paths, indexed_paths

INDEX = ".release-sync.json"
REPOSITORY = "larnoux/smoking-godot"
ORIGIN = re.compile(r"(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)larnoux/smoking-godot(?:\.git)?/?", re.I)
REQUIRED = {"project.godot", "export_presets.cfg", "tools/installer/src/main.rs",
            "tools/installer_v2/launcher/src/main.rs", "tools/installer_v2/release.py",
            "tools/installer_v2/release_repository.py", "tools/installer_v2/source_archive.py",
            "tools/installer_v2/release_art.py", "tools/installer_v2/pe_image.py",
            "tools/installer_v2/branding/art.py", "tools/installer_v2/BOOK_PHOTO_SOURCE.txt",
            "tools/release/build_importer_package.ps1", "tools/release/notices/compact/GODOT-LICENSE.txt",
            "tools/release/notices/FILIPPOV-WEAPONS.txt", "tools/release/notices/HD-ARTWORK.txt",
            "tools/release/notices/compact/GODOT-COPYRIGHT.txt"}


def git(repo, *args):
    return subprocess.check_output(["git", "--no-replace-objects", "-C", str(repo), *args])


def published(repo):
    try:
        return (git(repo, "remote", "get-url", "origin").decode().strip(),
                git(repo, "rev-parse", "--verify", "refs/remotes/origin/main").decode().strip())
    except subprocess.CalledProcessError:
        return "", ""


def revision(repo, local=False):
    if Path(git(repo, "rev-parse", "--show-toplevel").decode().strip()).resolve() != repo.resolve():
        raise ValueError("Select the release repository root")
    commit = git(repo, "rev-parse", "--verify", "HEAD").decode().strip()
    if not local:
        origin, main = published(repo)
        if not ORIGIN.fullmatch(origin):
            raise ValueError(f"An official build requires {REPOSITORY}. Use --local-build for your own copy.")
        if commit != main:
            raise ValueError("Sync the release checkout to its fetched origin/main, or use --local-build")
    if git(repo, "status", "--porcelain", "--untracked-files=all"):
        raise ValueError("Commit or remove every change in the checkout first")
    return commit


def archived(repo, commit):
    files = {}
    with zipfile.ZipFile(io.BytesIO(git(repo, "archive", "--format=zip", commit))) as archive:
        for entry in archive.infolist():
            if entry.is_dir():
                continue
            name = entry.filename
            if name in files or stat.S_ISLNK(entry.external_attr >> 16) or ".git" in name.casefold().split("/"):
                raise ValueError(f"Invalid release path: {name}")
            files[name] = archive.read(entry)
    return files


def tree_hashes(repo, commit):
    hashes = {name: hashlib.sha256(blob).hexdigest() for name, blob in archived(repo, commit).items()}
    if INDEX not in hashes:
        raise ValueError(f"The commit has no {INDEX}")
    return checked_paths(((k, v) for k, v in hashes.items() if k != INDEX), hashes[INDEX])[0]


def inventory(repo, commit, local=False):
    """Return the release index and the expected hash of every file of the commit.

    A local commit can change a file without touching the index, so its own tree is the reference."""
    if revision(repo, local) != commit:
        raise ValueError("Release revision changed during the build")
    index = git(repo, "show", f"{commit}:{INDEX}")
    state = json.loads(index)
    files = tree_hashes(repo, commit) if local else indexed_paths(index)[0]
    if not re.fullmatch("[0-9a-f]{40}", state["source_commit"]) or not REQUIRED <= files.keys():
        raise ValueError("Incomplete release index. Sync the reviewed build tools first.")
    return index, files


def modified(index, files):
    """Name every file that a local commit added, changed or removed since the release index."""
    released = indexed_paths(index)[0]
    return sorted(name for name in released.keys() | files.keys() if released.get(name) != files.get(name))


def prepare(repo, root, local=False):
    commit = revision(repo, local)
    _, files = inventory(repo, commit, local)
    entries = archived(repo, commit)
    if entries.keys() != files.keys():
        raise ValueError("Release tree differs from its index")
    root.mkdir()
    for name, blob in entries.items():
        if hashlib.sha256(blob).hexdigest() != files[name]:
            raise ValueError(f"Release digest mismatch: {name}")
        dest = root / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        with dest.open("xb") as stream:
            stream.write(blob)
    return commit


def verify(root, repo, commit, *, pristine, local=False):
    index, files = inventory(repo, commit, local)
    if pristine and {p.relative_to(root).as_posix() for p in root.rglob("*") if p.is_file()} != files.keys():
        raise ValueError("Use a fresh copy of the release tree")
    for name, digest in files.items():
        path = root / name
        if not path.resolve().is_relative_to(root.resolve()) or hashlib.sha256(path.read_bytes()).hexdigest() != digest:
            raise ValueError(f"Release input changed: {name}")
    return index, files


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("repo", type=Path)
    parser.add_argument("root", type=Path)
    parser.add_argument("--local-build", action="store_true", help="accept any origin and branch")
    args = parser.parse_args()
    print(prepare(args.repo, args.root, args.local_build))
