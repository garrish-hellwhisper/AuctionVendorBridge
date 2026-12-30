"""Tests of scripts/build_release.py: python3 -m unittest discover -s tests"""

import contextlib
import importlib.util
import io
import json
import os
import re
import shutil
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("build_release", ROOT / "scripts/build_release.py")
br = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(br)
NAME = "AuctionVendorBridge"


class Release(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name) / "copy"
        shutil.copytree(ROOT / NAME, self.root / NAME)
        self.addon, self.out = self.root / NAME, self.root / "out"
        self.toc = self.addon / f"{NAME}.toc"

    def run_tool(self, *args):
        output = io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            code = br.main([str(arg) for arg in args], self.root)
        return code, output.getvalue()

    def refused(self, reason, *args):
        code, output = self.run_tool(*(args or ("--out", self.out)))
        self.assertEqual(code, 1, output)
        self.assertIn(reason, output)
        if not args:
            self.assertFalse(self.out.exists(), "nothing is written")

    def edit(self, path, old, new):
        text = path.read_text(encoding="utf-8")
        self.assertIn(old, text)
        path.write_text(text.replace(old, new, 1), encoding="utf-8", newline="")

    def test_release_files(self):
        code, output = self.run_tool("--out", self.out)
        self.assertEqual(code, 0, output)
        version = re.search(r"^## Version: (.+)$", self.toc.read_text(), re.MULTILINE).group(1)
        filename = f"{NAME}-v{version}-forever.zip"
        self.assertEqual({p.name for p in self.out.iterdir()}, {filename, "release.json"})
        self.assertEqual(json.loads((self.out / "release.json").read_text()), {"releases": [{
            "name": "Auction Vendor Bridge", "version": f"v{version}", "filename": filename, "nolib": False,
            "metadata": [{"flavor": "forever", "interface": 16001}]}]})
        with zipfile.ZipFile(self.out / filename) as archive:
            self.assertIsNone(archive.testzip())
            files = {i.filename: archive.read(i) for i in archive.infolist() if not i.is_dir()}
        source = {f"{NAME}/{p.relative_to(self.addon).as_posix()}": p.read_bytes()
                  for p in self.addon.rglob("*") if p.is_file()}
        self.assertEqual(files, source, "every file of the addon, byte for byte")
        self.assertIn(b"\n## Author: garrish-hellwhisper\n", files[f"{NAME}/{NAME}.toc"])
        self.assertEqual(self.run_tool("--check", self.out)[0], 0)

    def test_repeatable(self):
        self.run_tool("--out", self.out)
        for path in self.addon.rglob("*"):
            os.utime(path, (1, 1))
        other = self.root / "again"
        self.run_tool("--out", other)
        for path in self.out.iterdir():
            self.assertEqual(path.read_bytes(), (other / path.name).read_bytes())
        with zipfile.ZipFile(next(self.out.glob("*.zip"))) as archive:
            self.assertEqual({info.date_time for info in archive.infolist()}, {br.STAMP}, "not the build time")

    def test_never_overwrites(self):
        self.out.mkdir()
        self.refused("already exists", "--out", self.out)
        self.assertEqual(list(self.out.iterdir()), [])

    def test_versions(self):
        self.refused("higher than the previous", "--out", self.out, "--previous-version", "v9999.0.0")
        self.refused("higher than the previous", "--out", self.out, "--previous-version", br.read_addon(self.root)[0])
        self.refused("not a version", "--out", self.out, "--previous-version", "latest")
        self.assertFalse(self.out.exists())
        self.assertEqual(self.run_tool("--out", self.out, "--previous-version", "0.9.9")[0], 0)

    def test_refuses_a_wrong_toc(self):
        original = self.toc.read_bytes()
        for old, new, reason in (
                ("## Interface: 16001", "## Interface: 11508", "Interface 16001"),
                ("## Version: ", "## Version: 9.", "not a version"),
                ("## Version: 1.", "## Version: 7.", "ns.VERSION"),
                ("## Author: ", "## Writer: ", "Author"),
                ("## Title: Auction", "## Title: Another", "another title"),
                ("src\\Core.lua", "src\\core.lua", "upper and lower case"),
                ("src\\Core.lua", "..\\Core.lua", "unexpected path"),
                ("src\\Api.lua\n", "", "src/Api.lua"),
                ("src\\Api.lua\n", "src\\Api.lua\nsrc\\Api.lua\n", "twice"),
                ("\n", "\r\n", "line endings")):
            with self.subTest(new=new):
                self.edit(self.toc, old, new)
                self.refused(reason)
                self.toc.write_bytes(original)

    def test_refuses_anything_extra_or_missing(self):
        for name in ("notes.txt", "src/Old.lua", "AuctionVendorBridge.lua.bak"):
            with self.subTest(name=name):
                (self.addon / name).write_text("x")
                self.refused(name)
                (self.addon / name).unlink()
        (self.addon / "Libs").mkdir()
        self.refused("unexpected folder")
        (self.addon / "Libs").rmdir()
        (self.addon / "src/Ui.lua").unlink()
        self.refused("src/Ui.lua")
        os.symlink(self.addon / "src/Api.lua", self.addon / "src/Ui.lua")
        self.refused("not a plain file")

    def test_check_notices_any_difference(self):
        self.run_tool("--out", self.out)
        archive, metadata = next(self.out.glob("*.zip")), self.out / "release.json"
        good, described = archive.read_bytes(), metadata.read_bytes()
        metadata.write_bytes(described.replace(b"forever.zip", b"other.zip"))
        self.refused("release.json", "--check", self.out)
        metadata.write_bytes(described)
        archive.write_bytes(good[:-30])
        self.refused("damaged", "--check", self.out)
        archive.write_bytes(good)
        with zipfile.ZipFile(archive, "a") as extra:
            extra.writestr("README.md", "x")
        self.refused("exactly the addon's files", "--check", self.out)
        archive.write_bytes(good)
        (self.out / "source.zip").write_text("x")
        self.refused("must hold exactly", "--check", self.out)
        (self.out / "source.zip").unlink()
        self.edit(self.addon / "src/Ui.lua", "--", "---")
        self.refused("differs from the source: AuctionVendorBridge/src/Ui.lua", "--check", self.out)

    def test_check_refuses_a_link_in_the_zip(self):
        _, files = br.read_addon(self.root)
        data = io.BytesIO(br.build_zip(files))
        rebuilt = io.BytesIO()
        with zipfile.ZipFile(data) as old, zipfile.ZipFile(rebuilt, "w") as new:
            for info in old.infolist():
                content = old.read(info)
                if info.filename.endswith("Ui.lua"):
                    info.external_attr = 0o120777 << 16
                new.writestr(info, content)
        with self.assertRaisesRegex(br.ReleaseError, "link"):
            br.check_zip(rebuilt.getvalue(), files)


class Documents(unittest.TestCase):
    def test_links_and_version(self):
        version = br.read_addon(ROOT)[0]
        documents = [ROOT / "README.md", ROOT / "CHANGELOG.md", *sorted((ROOT / "docs").glob("*.md"))]
        for document in documents:
            text = document.read_text(encoding="utf-8")
            for target in re.findall(r"\]\(([^)\s]+)\)", text):
                if target.startswith("https://"):
                    continue
                name, _, anchor = target.partition("#")
                linked = (document.parent / name).resolve() if name else document
                self.assertTrue(linked.is_file(), f"{document.name}: {target}")
                if anchor:
                    titles = re.findall(r"^#+ (.+)$", linked.read_text(encoding="utf-8"), re.MULTILINE)
                    anchors = {re.sub(r"[^\w\- ]", "", t.lower()).replace(" ", "-") for t in titles}
                    self.assertIn(anchor, anchors, f"{document.name}: {target}")
        self.assertIn(f"## [{version}]", (ROOT / "CHANGELOG.md").read_text(encoding="utf-8"))
        readme = (ROOT / "README.md").read_text(encoding="utf-8")
        self.assertIn(br.zip_name(version), readme)
        self.assertEqual(set(re.findall(r"AuctionVendorBridge-v([\d.]+)-", readme)), {version})


if __name__ == "__main__":
    unittest.main()
