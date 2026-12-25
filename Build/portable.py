"""Build a portable release from verified upstream files, never from a used Tools directory.

Usage: python Build/portable.py --furmark FM.zip --info CDI.zip --mark CDM.zip --memtest memtest_vulkan-v0.5.0.exe
The four versioned upstream download pages are linked in THIRD-PARTY.md.
Only maintainers need Python. The distributed application runs with Windows PowerShell.
"""

import argparse
import hashlib
import io
import json
from pathlib import Path
import re
from tempfile import TemporaryDirectory
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo


ROOT = Path(__file__).resolve().parents[1]
TOP = "PC Diagnostic Toolkit/"
SHORTCUT = "PC Diaqnostika.lnk"
APPLICATION = [
    "Config/tools-manifest.json", "Diagnostic.cmd", "Diagnostic.ps1", SHORTCUT,
    "README.md", "THIRD-PARTY.md",
] + ["Lib/" + name for name in (
    "DirectCompute.cs", "Hardware.cs", "Launcher.ps1", "Launcher.xaml", "LoadReport.ps1",
    "LoadTests.ps1", "NvidiaTelemetry.cs", "Overview.ps1", "Prepare.xaml", "Programs.ps1",
    "Sensors.ps1", "StorageProbe.cs", "Telemetry.js", "ToolProcess.cs", "VulkanInventory.cs",
    "Workload.cs",
)]
ARCHIVES = {
    # Argument: (installed folder, archive prefix, reviewed file count, SHA-256)
    "furmark": ("FurMark2", "FurMark_win64/", 48, "668ee78ff358ca164c43c86df84796ab48dd34e694b5c9904cd68cb7697f412f"),
    "info": ("CrystalDiskInfo", "", 643, "1a4cb60b54f721acd878046fd248e911718662450ec843c717d2608a7b5ce4d7"),
    "mark": ("CrystalDiskMark", "", 242, "e0c1e76a8ca5df524ffb83b4553cc8f27e539feb3c2a692cc41189783c494b78"),
}


def checked(path, expected):
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != expected.lower():
        raise ValueError(f"Unexpected SHA-256: {path.name}")
    return data


def collect(args):
    # No glob, workspace snapshot, user-specific link, SMART history or test results.
    files = {name: (ROOT / name).read_bytes() for name in APPLICATION}
    files[SHORTCUT] = checked(ROOT / SHORTCUT, "67310dd9a540678c902dd8fe557a063730d3a0a4d096a7b09097702051c48b48")
    for name, data in files.items():
        if name.endswith(".ps1") and not data.startswith(b"\xef\xbb\xbf"):
            raise ValueError(f"PowerShell 5.1 requires a UTF-8 BOM: {name}")
        if name in ("Diagnostic.cmd", "Diagnostic.ps1"):
            files[name] = data.replace(b"\r\n", b"\n").replace(b"\n", b"\r\n")

    manifest = json.loads(files["Config/tools-manifest.json"].decode("utf-8-sig"))
    version = manifest["ManifestVersion"]
    if not re.fullmatch(r"\d+\.\d+\.\d+", version) or (
        f"$script:ToolkitVer   = '{version}'".encode() not in files["Diagnostic.ps1"]
        or f"/download/v{version}/".encode() not in files["README.md"]
    ):
        raise ValueError("Release versions do not match")

    for key, (folder, prefix, count, digest) in ARCHIVES.items():
        with ZipFile(io.BytesIO(checked(getattr(args, key), digest))) as source:
            members = [i for i in source.infolist() if not i.is_dir()]
            if len(members) != count:
                raise ValueError(f"Unexpected file count: {folder}")
            for item in members:
                relative = item.filename[len(prefix):]
                target = f"Tools/{folder}/{relative}"
                if (not item.filename.startswith(prefix) or "\\" in relative or ":" in relative
                        or set(relative.split("/")) & {"", ".", ".."} or target in files):
                    raise ValueError(f"Unexpected vendor path: {item.filename}")
                files[target] = source.read(item)

    files["Tools/memtest_vulkan/memtest_vulkan.exe"] = checked(
        args.memtest, "09e67704210762ae8d8ad70fe6d71275eefbe815cc2c0658cd5afc8e231d0df6")
    for entry in manifest["TestTools"]:
        if entry["Key"] not in ("FurMark2", "MemtestVulkan"):
            continue
        for name, expected in entry["Files"].items():
            path = (entry["Folder"] + "\\" + name).replace("\\", "/")
            if hashlib.sha256(files[path]).hexdigest() != expected.lower():
                raise ValueError(f"Runtime manifest mismatch: {path}")
    if len({p.casefold() for p in files}) != len(files):
        raise ValueError("Duplicate Windows file name")
    return version, files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for key in (*ARCHIVES, "memtest"):
        parser.add_argument("--" + key, type=Path, required=True)
    parser.add_argument("--out", type=Path, default=ROOT / "Dist")
    args = parser.parse_args()
    version, files = collect(args)
    args.out.mkdir(parents=True, exist_ok=True)
    package = args.out / f"PC-Diagnostic-Toolkit-{version}-Portable.zip"
    checksum = package.with_suffix(".zip.sha256")
    if package.exists() or checksum.exists():
        raise FileExistsError("Use an empty output directory to avoid replacing an existing release")
    with TemporaryDirectory(dir=args.out) as temp:
        staged = Path(temp) / package.name
        with ZipFile(staged, "x") as out:
            for name in sorted(files):
                info = ZipInfo(TOP + name, (2026, 12, 26, 0, 0, 0))
                info.create_system = 0
                info.external_attr = 0x21 if name == SHORTCUT else 0x20
                out.writestr(info, files[name], compress_type=ZIP_DEFLATED, compresslevel=9)
        with ZipFile(staged) as archive:
            if archive.namelist() != [TOP + p for p in sorted(files)]:
                raise ValueError("Incorrect package contents")
            for name, data in files.items():
                if archive.read(TOP + name) != data:
                    raise ValueError(f"ZIP verification failed: {name}")
        digest = hashlib.sha256(staged.read_bytes()).hexdigest()
        signature = Path(temp) / checksum.name
        signature.write_bytes(f"{digest}  {package.name}\n".encode("ascii"))
        staged.rename(package)
        signature.rename(checksum)
    print(f"{len(files)} files, {package.stat().st_size} bytes\n{digest}  {package.name}")


if __name__ == "__main__":
    main()
