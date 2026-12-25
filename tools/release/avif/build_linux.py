# SPDX-License-Identifier: GPL-2.0-or-later
"""Build the static Linux x86-64 HD menu decoder from pinned public downloads.

On Windows this uses a temporary WSL2 distribution and removes it afterwards.
On Linux it needs Ubuntu 24.04 with the exact PACKAGES; --install-packages sets up a fresh system.
"""
import argparse
import os
from pathlib import Path
import posixpath
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import Pin, add_options, deliver, extract_sources, fetch, new_folder, report

SNAPSHOT = "20261221T000000Z"
ROOT = Pin("ubuntu-base-24.04.5-base-amd64.tar.gz", 30028293,
           "e77b6f10c2590cef872b33ee9f635a0e3fd1f57fb074c0e52b5c7f56147a0c86",
           "https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release/ubuntu-base-24.04.5-base-amd64.tar.gz")
PACKAGES = {
    "binutils": "2.42-4ubuntu2.12",
    "cmake": "3.28.3-1build7",
    "gcc": "4:13.2.0-7ubuntu1",
    "gcc-13": "13.3.0-6ubuntu2~24.04.2",
    "libc6-dev": "2.39-0ubuntu8.13",
    "libgcc-13-dev": "13.3.0-6ubuntu2~24.04.2",
    "linux-libc-dev": "6.8.0-155.155",
    "meson": "1.3.2-1ubuntu1",
    "nasm": "2.16.01-1build1",
    "ninja-build": "1.11.1-2",
    "pkg-config": "1.8.1-2build1",
}
GLIBC_LICENSES = ("/usr/share/common-licenses/LGPL-2.1", "/usr/share/doc/libc6-dev/copyright")
# The base system has no CA certificates. apt checks the Ubuntu archive signature either way.
INSTALL = f"""set -eu
export DEBIAN_FRONTEND=noninteractive
sources=$(mktemp --suffix=.list)
for suite in noble noble-updates noble-security; do
  echo "deb https://snapshot.ubuntu.com/ubuntu/{SNAPSHOT} $suite main universe"
done > "$sources"
chmod 644 "$sources"
get() {{
  apt-get -q -y -o Dir::Etc::sourcelist="$sources" -o Dir::Etc::sourceparts=/dev/null -o Acquire::Retries=3 \\
    -o Dpkg::Use-Pty=0 "$@" < /dev/null
}}
get -o Acquire::https::Verify-Peer=false update
get -o Acquire::https::Verify-Peer=false install --no-install-recommends ca-certificates
get update
get install --no-install-recommends --allow-downgrades python3 {" ".join(f"{k}={v}" for k, v in PACKAGES.items())}
rm "$sources"
"""


def check_packages(allow_other):
    query = subprocess.run(["dpkg-query", "-W", "-f", "${Package}=${Version}\n", *PACKAGES],
                           capture_output=True, text=True)
    found = dict(line.split("=", 1) for line in query.stdout.splitlines())
    wrong = [f"{name} {found.get(name) or 'missing'} (needs {version})"
             for name, version in PACKAGES.items() if found.get(name) != version]
    if wrong:
        print("Other packages than the accepted build used:\n  " + "\n  ".join(wrong), flush=True)
        if not allow_other:
            raise ValueError("Use a fresh Ubuntu 24.04 with --install-packages, or pass "
                             "--allow-other-packages for a build with other hashes.")


def read_licenses(paths=GLIBC_LICENSES):
    texts = {path: Path(path).read_text(encoding="utf-8") if Path(path).is_file() else "" for path in paths}
    missing = [path for path, text in texts.items() if not text.strip()]
    if missing:
        raise ValueError(f"Missing licence text: {', '.join(missing)}")
    return texts


def system_parts(link_map):
    """Names of the linked files below /usr/lib, split into the GCC runtime and the rest."""
    paths = re.findall(r"^(/\S+\.a)\(|^LOAD (/\S+\.o)$", link_map, re.MULTILINE)
    paths = {posixpath.normpath(archive or start) for archive, start in paths}
    gcc = {path for path in paths if path.startswith("/usr/lib/gcc/")}
    other = {path for path in paths - gcc if path.startswith("/usr/lib/")}
    return [sorted(map(posixpath.basename, group)) for group in (gcc, other)]


def source_package(package):
    query = subprocess.run(["dpkg-query", "-W", "-f", "${source:Package} ${source:Version}", package],
                           capture_output=True, text=True, check=True)
    return query.stdout.split()


def glibc_notice(licenses, glibc, gcc, gcc_parts):
    name, version = glibc
    text = f"""MenuAVIF statically contains the GNU C Library (glibc).

It comes from the Ubuntu source package {name}, version {version}:
https://launchpad.net/ubuntu/+source/{name}/{version}

decoder.c, build_linux.py and common.py in tools/release/avif of the game's source
let anyone build MenuAVIF again and link it with another glibc.
"""
    if gcc_parts:
        name, version = gcc
        text += f"""
MenuAVIF also contains parts of the GCC runtime: {", ".join(gcc_parts)}.
They come from the Ubuntu source package {name}, version {version}:
https://launchpad.net/ubuntu/+source/{name}/{version}
Their licence is the GNU GPL version 3 or later with the GCC Runtime Library Exception 3.1:
https://www.gnu.org/licenses/gcc-exception-3.1.html
"""
    text += "\nThe glibc licence texts of the Ubuntu system that built MenuAVIF follow.\n"
    for path, content in licenses.items():
        text += f"\n{'=' * 78}\n{path}\n{'=' * 78}\n\n{content.rstrip()}\n"
    return text


def build(work, downloads, allow_other):
    check_packages(allow_other)
    licenses = read_licenses()
    extract_sources(downloads, work)
    env = {"PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "HOME": str(work), "LC_ALL": "C.UTF-8"}

    def run(*args):
        subprocess.run(args, cwd=work, env=env, check=True)

    run("meson", "setup", "dav-build", "dav1d-1.5.5", "--buildtype=release", "-Ddefault_library=static",
        "-Denable_tools=false", "-Denable_tests=false", "--prefix", work / "local", "--libdir=lib")
    run("ninja", "-C", "dav-build", "install")
    run("cmake", "-S", "libavif-1.4.2", "-B", "avif-build", "-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release",
        "-DBUILD_SHARED_LIBS=OFF", "-DAVIF_CODEC_DAV1D=SYSTEM", "-DAVIF_LIBYUV=OFF",
        f"-DCMAKE_PREFIX_PATH={work}/local")
    run("ninja", "-C", "avif-build", "avif")
    run("cc", "-std=c17", "-O2", "-Wall", "-Wextra", "-Werror", "-static", "-s", "-Ilibavif-1.4.2/include",
        Path(__file__).resolve().with_name("decoder.c"), "avif-build/libavif_internal.a", "local/lib/libdav1d.a",
        "-lm", "-pthread", "-Wl,-Map=MenuAVIF.map", "-o", "MenuAVIF")
    gcc_parts, other_parts = system_parts((work / "MenuAVIF.map").read_text(encoding="utf-8"))
    print(f"Linked from GCC: {', '.join(gcc_parts)}\nLinked from the system: {', '.join(other_parts)}", flush=True)
    notice = work / "GLIBC-LICENSES.txt"
    notice.write_text(glibc_notice(licenses, source_package("libc6-dev"), source_package("libgcc-13-dev"), gcc_parts),
                      encoding="utf-8", newline="\n")
    return [work / "MenuAVIF", notice]


def build_in_wsl(args, output):
    env = os.environ | {"WSL_UTF8": "1"}

    def wsl(*command, **options):
        return subprocess.run(["wsl.exe", *command], env=env, **options)

    def inside(*command, **options):
        return wsl("--distribution", args.wsl_name, "--user", "root", "--cd", Path(__file__).resolve().parent,
                   "--exec", *command, **options)

    def linux_path(path):
        return inside("wslpath", "-a", path.as_posix(), check=True, capture_output=True,
                      encoding="utf-8").stdout.strip()

    names = wsl("--list", "--quiet", capture_output=True, encoding="utf-8").stdout.split()
    if args.wsl_name.lower() in map(str.lower, names):
        raise ValueError(f"A WSL distribution named {args.wsl_name} exists. Choose another --wsl-name.")
    with tempfile.TemporaryDirectory(prefix="menu-avif-", ignore_cleanup_errors=True) as temporary:
        downloads = (args.downloads or Path(temporary, "downloads")).resolve()
        root = fetch(ROOT, downloads)
        try:
            wsl("--import", args.wsl_name, args.wsl_folder or Path(temporary, "wsl"), root, "--version", "2",
                check=True)
            inside("sh", "-s", input=INSTALL.encode(), check=True)
            options = [name for name, on in (("--allow-other-packages", args.allow_other_packages),
                                             ("--print-constants", args.print_constants)) if on]
            return inside("python3", "-I", "build_linux.py", linux_path(output), "--downloads",
                          linux_path(downloads), *options).returncode
        finally:
            wsl("--unregister", args.wsl_name, stdout=subprocess.DEVNULL)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    add_options(parser)
    parser.add_argument("--allow-other-packages", action="store_true", help="accept other package versions")
    if os.name == "nt":
        parser.add_argument("--wsl-name", default="menu-avif-build", help="name of the temporary distribution")
        parser.add_argument("--wsl-folder", type=Path, help="folder for its disk image, about 1 GB")
    else:
        parser.add_argument("--install-packages", action="store_true",
                            help="as root on a fresh Ubuntu 24.04: install the exact packages first")
    args = parser.parse_args(argv)
    output = new_folder(args.output)
    if os.name == "nt":
        return build_in_wsl(args, output)
    if args.install_packages:
        subprocess.run(["sh", "-s"], input=INSTALL.encode(), check=True)
    with tempfile.TemporaryDirectory(prefix="menu-avif-") as temporary:
        work = Path(temporary)
        downloads = (args.downloads or work / "downloads").resolve()
        deliver(build(work, downloads, args.allow_other_packages), work, output)
        (output / "MenuAVIF").chmod(0o755)
    return report(output, ("MenuAVIF",), args.print_constants)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"error: {error}")
