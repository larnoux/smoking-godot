# SPDX-License-Identifier: GPL-2.0-or-later
"""Build the Windows x64 HD menu decoder from pinned public downloads."""
import argparse
import os
from pathlib import Path
import re
from shutil import which
import subprocess
import sys
import tempfile
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import Pin, add_options, deliver, extract_sources, fetch, new_folder, report

COMPILER = "19.50.35729"
TOOLSET = "14.50.35717"
SDK = "10.0.26100.0"
MESON = Pin("meson-1.12.1-py3-none-any.whl", 1108668,
            "930bc7542cbd9f57009e182fd014eba48cf1a0180a7b9006d2d32d8f168d8b02",
            "https://files.pythonhosted.org/packages/57/99/"
            "36cd25f9598eef70db97577440a70a360af505f6f01c2338a18d1556079c/meson-1.12.1-py3-none-any.whl")
NASM = Pin("nasm-2.16.03-win64.zip", 513543,
           "3ee4782247bcb874378d02f7eab4e294a84d3d15f3f6ee2de2f47a46aa7226e6",
           "https://www.nasm.us/pub/nasm/releasebuilds/2.16.03/win64/nasm-2.16.03-win64.zip")
NINJA = Pin("ninja-win.zip", 275425,
            "f550fec705b6d6ff58f2db3c374c2277a37691678d6aba463adcbb129108467a",
            "https://github.com/ninja-build/ninja/releases/download/v1.12.1/ninja-win.zip")
CMAKE = Pin("cmake-4.2.3-windows-x86_64.zip", 50391842,
            "eb4ebf5155dbb05436d675706b2a08189430df58904257ae5e91bcba4c86933c",
            "https://github.com/Kitware/CMake/releases/download/v4.2.3/cmake-4.2.3-windows-x86_64.zip")
KEEP = ("SystemRoot", "SystemDrive", "windir", "ComSpec", "PATHEXT", "ProgramFiles", "ProgramFiles(x86)",
        "ProgramW6432", "ProgramData", "CommonProgramFiles", "NUMBER_OF_PROCESSORS", "PROCESSOR_ARCHITECTURE")


def check_compiler(banner, allow_other):
    found = re.search(r"\b\d+\.\d+\.\d{4,}\b", banner)
    version = found[0] if found else "unknown"
    print(f"MSVC compiler {version}", flush=True)
    if version != COMPILER and not allow_other:
        raise ValueError(f"The accepted decoder needs MSVC compiler {COMPILER} (toolset {TOOLSET}), found {version}. "
                         "--allow-other-toolset builds anyway, with other hashes.")


def toolset_environment(allow_other, tools, work):
    vswhere = Path(os.environ["ProgramFiles(x86)"]) / "Microsoft Visual Studio/Installer/vswhere.exe"
    if not vswhere.is_file():
        raise ValueError("Install Visual Studio Build Tools with the C++ workload first")
    query = [vswhere, "-products", "*", "-utf8", "-property", "installationPath"]
    folders = subprocess.run([*query, "-requires", "Microsoft.VisualStudio.Component.VC.Tools.x86.x64"],
                             capture_output=True, encoding="utf-8", check=True).stdout.splitlines()
    exact = [folder for folder in folders if Path(folder, "VC/Tools/MSVC", TOOLSET).is_dir()]
    if not folders or not (exact or allow_other):
        raise ValueError(f"No Visual Studio installation has the MSVC toolset {TOOLSET}. "
                         "--allow-other-toolset takes another one, with other hashes.")
    env = {name: os.environ[name] for name in KEEP if name in os.environ}
    system = Path(os.environ["SystemRoot"]) / "System32"
    env.update(PATH=os.pathsep.join(map(str, (*tools, system, system.parent))), TEMP=str(work), TMP=str(work),
               VSCMD_SKIP_SENDTELEMETRY="1")
    script = Path((exact or folders)[0], "VC/Auxiliary/Build/vcvars64.bat")
    choice = f"{SDK} -vcvars_ver={TOOLSET}" if exact else ""
    # A list would escape these quotes for a C program; cmd.exe reads them literally.
    result = subprocess.run(f'"{env["ComSpec"]}" /d /u /s /c ""{script}" {choice} >nul && set"',
                            env=env, capture_output=True)
    if result.returncode:
        raise ValueError(f"vcvars64.bat failed. Is the Windows SDK {SDK} installed?")
    return dict(line.split("=", 1) for line in result.stdout.decode("utf-16-le").splitlines()
                if "=" in line and not line.startswith("="))


def build(work, downloads, allow_other):
    tools = work / "tools"
    for pin, folder in ((MESON, "meson"), (NASM, "."), (NINJA, "ninja"), (CMAKE, ".")):
        with zipfile.ZipFile(fetch(pin, downloads)) as archive:
            archive.extractall(tools / folder)
    extract_sources(downloads, work)
    env = toolset_environment(allow_other, (tools / "nasm-2.16.03", tools / "ninja",
                                            tools / "cmake-4.2.3-windows-x86_64/bin"), work)
    env.update(PYTHONPATH=str(tools / "meson"), PYTHONDONTWRITEBYTECODE="1", CC="cl")
    path = next(value for name, value in env.items() if name.upper() == "PATH")

    # CreateProcess looks up a bare name on this process's PATH, not on env's.
    def run(program, *args, **options):
        found = program if Path(program).is_absolute() else which(program, path=path)
        if not found:
            raise ValueError(f"{program} is missing from the toolset")
        return subprocess.run([found, *args], cwd=work, env=env, check=True, **options)

    check_compiler(run("cl", capture_output=True, text=True, errors="replace").stderr, allow_other)
    run(sys.executable, "-m", "mesonbuild.mesonmain", "setup", "dav-build", "dav1d-1.5.5", "--buildtype=release",
        "-Ddefault_library=shared", "-Db_vscrt=mt", "-Denable_tools=false", "-Denable_tests=false",
        "-Dc_link_args=/Brepro", "--prefix", work / "local")
    run("ninja", "-C", "dav-build", "install")
    run("cmake", "-S", "libavif-1.4.2", "-B", "avif-build", "-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release",
        "-DBUILD_SHARED_LIBS=OFF", "-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded", "-DAVIF_CODEC_DAV1D=SYSTEM",
        "-DAVIF_LIBYUV=OFF", "-DCMAKE_DISABLE_FIND_PACKAGE_PkgConfig=ON", f"-DCMAKE_PREFIX_PATH={work / 'local'}")
    run("ninja", "-C", "avif-build", "avif")
    run("cl", "/nologo", "/O2", "/W4", "/WX", "/std:c17", "/MT", "/Ilibavif-1.4.2/include", "/Fe:MenuAVIF.exe",
        Path(__file__).resolve().with_name("decoder.c"), "avif-build/avif_internal.lib", "local/lib/dav1d.lib",
        "/link", "/OPT:REF", "/OPT:ICF", "/Brepro")
    return [work / "MenuAVIF.exe", work / "local/bin/dav1d.dll"]


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    add_options(parser)
    parser.add_argument("--work", type=Path, help="new or empty build folder to keep; default: a temporary one")
    parser.add_argument("--allow-other-toolset", action="store_true", help="accept another MSVC version")
    args = parser.parse_args(argv)
    output = new_folder(args.output)
    with tempfile.TemporaryDirectory(prefix="menu-avif-") as temporary:
        work = new_folder(args.work or Path(temporary))
        downloads = (args.downloads or work / "downloads").resolve()
        deliver(build(work, downloads, args.allow_other_toolset), work, output)
    return report(output, ("MenuAVIF.exe", "dav1d.dll"), args.print_constants)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"error: {error}")
