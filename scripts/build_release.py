"""Builds the two files of a WoW Forever release for WowUp. Python 3.10+, standard library only.

  python3 scripts/build_release.py --out dist/v1.18.0 [--previous-version 1.17.0]
  python3 scripts/build_release.py --check dist/v1.18.0

Writes, and never overwrites:
  AuctionVendorBridge-v<version>-forever.zip   the addon folder and nothing else
  release.json                                 release metadata naming that ZIP

The version is the one in the TOC, which must match ns.VERSION in Core.lua. The ZIP holds exactly the TOC and the
files it lists, byte for byte. Anything unexpected in the addon folder is refused, and then nothing is written.
--check compares existing release files with the source in this folder.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import re
import stat
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
NAME = "AuctionVendorBridge"
TITLE = "Auction Vendor Bridge"
FLAVOR = "forever"
INTERFACE = "16001"
STAMP = (2026, 12, 29, 0, 0, 0)  # fixed, so the same source always gives the same ZIP
VERSION = re.compile(r"(0|[1-9]\d{0,3})\.(0|[1-9]\d{0,3})\.(0|[1-9]\d{0,3})")
SOURCE = re.compile(r"src/[A-Za-z][A-Za-z0-9]*\.lua")


class ReleaseError(Exception):
    """A refusal, with the reason."""


def numbers(version: str) -> tuple[int, ...]:
    if not VERSION.fullmatch(version):
        raise ReleaseError(f"not a version like 1.18.0: {version!r}")
    return tuple(int(part) for part in version.split("."))


def field(toc: str, name: str) -> str:
    values = re.findall(rf"^## {re.escape(name)}: (.+)$", toc, re.MULTILINE)
    if len(values) != 1:
        raise ReleaseError(f"the TOC must have exactly one '## {name}:' line")
    return values[0]


def read_addon(root: Path) -> tuple[str, list[tuple[str, bytes]]]:
    """The version, and (path in the addon folder, content) of the TOC and each file it lists, in its order."""
    folder = root / NAME
    found = {}
    if folder.is_symlink() or not folder.is_dir():
        raise ReleaseError(f"no {NAME} folder")
    for path in sorted(folder.rglob("*")):
        name = path.relative_to(folder).as_posix()
        mode = path.lstat().st_mode
        if stat.S_ISDIR(mode):
            if name != "src":
                raise ReleaseError(f"unexpected folder: {name}")
        elif stat.S_ISREG(mode):
            found[name] = path.read_bytes()
        else:
            raise ReleaseError(f"not a plain file: {name}")
    toc_name = f"{NAME}.toc"  # must match the folder name exactly, or the game does not see the addon
    if toc_name not in found:
        raise ReleaseError(f"no {toc_name}")
    toc = found[toc_name].decode("utf-8")
    if "\r" in toc:
        raise ReleaseError("the TOC has Windows line endings; the released files use LF")
    if field(toc, "Interface") != INTERFACE:
        raise ReleaseError(f"the TOC is not for Interface {INTERFACE}")
    if field(toc, "Title") != TITLE:
        raise ReleaseError("the TOC has another title")
    field(toc, "Author")
    version = field(toc, "Version")
    numbers(version)
    listed = [line.strip().replace("\\", "/") for line in toc.splitlines() if line.strip() and not line.startswith("#")]
    for name in listed:
        if not SOURCE.fullmatch(name):
            raise ReleaseError(f"the TOC lists an unexpected path: {name}")
    if not listed or len({name.lower() for name in listed}) != len(listed):
        raise ReleaseError("the TOC lists no file, or one file twice")
    missing, extra = set(listed) - set(found), set(found) - set(listed) - {toc_name}
    if missing or extra:
        raise ReleaseError("the TOC and the folder differ (upper and lower case count): "
                           + ", ".join(sorted(missing | extra)))
    if f'ns.VERSION = "{version}"'.encode() not in found.get("src/Core.lua", b""):
        raise ReleaseError("ns.VERSION in src/Core.lua is not the TOC's version")
    return version, [(name, found[name]) for name in [toc_name, *listed]]


def zip_name(version: str) -> str:
    return f"{NAME}-v{version}-{FLAVOR}.zip"


def build_zip(files: list[tuple[str, bytes]]) -> bytes:
    entries: list[tuple[str, bytes | None]] = [(f"{NAME}/", None), (f"{NAME}/{files[0][0]}", files[0][1]),
                                               (f"{NAME}/src/", None)]
    entries += [(f"{NAME}/{name}", data) for name, data in files[1:]]
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, data in entries:
            info = zipfile.ZipInfo(name, STAMP)
            info.create_system = 0  # the same on every system
            if data is None:
                info.external_attr = (0o40755 << 16) | 0x10
                archive.writestr(info, b"")
            else:
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = (0o100644 << 16) | 0x20
                archive.writestr(info, data, compresslevel=9)
    return buffer.getvalue()


def release_json(version: str) -> bytes:
    document = {"releases": [{"name": TITLE, "version": f"v{version}", "filename": zip_name(version), "nolib": False,
                              "metadata": [{"flavor": FLAVOR, "interface": int(INTERFACE)}]}]}
    return (json.dumps(document, indent=2) + "\n").encode("utf-8")


def check_zip(data: bytes, files: list[tuple[str, bytes]]) -> None:
    """The ZIP holds exactly these files under one AuctionVendorBridge folder, and no link."""
    expected = {f"{NAME}/": b"", f"{NAME}/src/": b"", **{f"{NAME}/{name}": content for name, content in files}}
    try:
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            infos = archive.infolist()
            names = [info.filename for info in infos]
            if len(names) != len(set(names)) or set(names) != set(expected) or archive.comment:
                raise ReleaseError("the ZIP does not hold exactly the addon's files")
            for info in infos:
                kind = stat.S_IFMT(info.external_attr >> 16)
                if kind != (stat.S_IFDIR if info.is_dir() else stat.S_IFREG) or info.extra or info.comment:
                    raise ReleaseError(f"the ZIP has a link or extra data: {info.filename}")
                if archive.read(info) != expected[info.filename]:
                    raise ReleaseError(f"the ZIP differs from the source: {info.filename}")
    except zipfile.BadZipFile:
        raise ReleaseError("the ZIP is damaged") from None


def check(root: Path, folder: Path) -> tuple[str, bytes]:
    version, files = read_addon(root)
    wanted = {zip_name(version), "release.json"}
    if not folder.is_dir() or {path.name for path in folder.iterdir()} != wanted:
        raise ReleaseError("the release folder must hold exactly " + " and ".join(sorted(wanted)))
    data = (folder / zip_name(version)).read_bytes()
    check_zip(data, files)
    if (folder / "release.json").read_bytes() != release_json(version):
        raise ReleaseError("release.json does not describe this version")
    return version, data


def make(root: Path, out: Path, previous: str | None = None) -> None:
    version, files = read_addon(root)
    if previous is not None and numbers(version) <= numbers(previous.removeprefix("v")):
        raise ReleaseError("the version must be higher than the previous release")
    data = build_zip(files)
    check_zip(data, files)
    if out.exists():
        raise ReleaseError("the output folder already exists; choose a new one")
    out.mkdir(parents=True)
    (out / zip_name(version)).write_bytes(data)
    (out / "release.json").write_bytes(release_json(version))


def main(argv: list[str] | None = None, root: Path = ROOT) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--out", type=Path, help="new folder for the two release files")
    mode.add_argument("--check", type=Path, help="folder with the two release files to compare with the source")
    parser.add_argument("--previous-version", help="last published version; the new one must be higher")
    args = parser.parse_args(argv)
    try:
        if args.out:
            make(root, args.out, args.previous_version)
        version, data = check(root, args.out or args.check)
    except (ReleaseError, OSError, UnicodeDecodeError) as error:
        print(f"Refused: {error}", file=sys.stderr)
        return 1
    print(f"Release v{version}: the files match the source")
    print(f"{hashlib.sha256(data).hexdigest()}  {zip_name(version)}")
    print(f"{hashlib.sha256(release_json(version)).hexdigest()}  release.json")
    return 0


if __name__ == "__main__":
    sys.exit(main())
