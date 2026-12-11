import json
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).parent
DATA = HERE / "testdata"


class CraftBOM(unittest.TestCase):
    def run_merge(self, shipped: bool) -> dict:
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp, "install.db")
            con = sqlite3.connect(db)
            con.executescript((DATA / "craft-install.sql").read_text())
            con.close()
            bom = Path(tmp, "bom.cdx.json")
            bom.write_text((DATA / "trivy.cdx.json").read_text())
            args = [sys.executable, str(HERE / "craft_bom.py"), "--db", str(db), "--name", "drive-desktop",
                    "--version", "v7.1.1-aity-3", "--upstream-tag", "v7.1.1", str(bom)]
            if shipped:
                args[4:4] = ["--shipped", str(DATA / "appimage-files.txt")]
            subprocess.run(args, check=True, capture_output=True)
            return json.loads(bom.read_text())

    def by_name(self, bom: dict) -> dict:
        return {c["name"]: c for c in bom["components"]}

    def test_shipped_packages_only(self) -> None:
        names = set(self.by_name(self.run_merge(shipped=True)))
        self.assertEqual(names, {
            "test/gui/requirements.txt", "pytest-playwright", "pywin32", "sqlite", "client",
            "zlib", "openssl", "libbzip2", "nlohmann-json", "qtbase", "qtsvg", "libcrashreporter-qt",
        })

    def test_without_file_list_keeps_build_only_libraries(self) -> None:
        names = set(self.by_name(self.run_merge(shipped=False)))
        self.assertTrue({"python", "syntax-highlighting"} <= names)
        self.assertFalse({"cmake-base", "craft-core", "base", "meson", "owncloud-client"} & names)

    def test_purl_cpe_and_craft_properties(self) -> None:
        c = self.by_name(self.run_merge(shipped=True))
        self.assertEqual(c["openssl"]["purl"], "pkg:generic/openssl@3.4.5")
        self.assertEqual(c["openssl"]["cpe"], "cpe:2.3:a:openssl:openssl:3.4.5:*:*:*:*:*:*:*")
        self.assertEqual(c["qtbase"]["cpe"], "cpe:2.3:a:qt:qt:6.8.3:*:*:*:*:*:*:*")
        self.assertNotIn("cpe", c["qtsvg"])
        self.assertEqual(c["libbzip2"]["version"], "1.0.8")
        self.assertIn({"name": "aity:craft:version", "value": "1.0.8-1"}, c["libbzip2"]["properties"])
        self.assertNotIn("cpe", c["libcrashreporter-qt"])
        self.assertIn({"name": "aity:craft:package", "value": "owncloud/libcrashreporter-qt"},
                      c["libcrashreporter-qt"]["properties"])
        self.assertEqual(c["client"]["purl"], "pkg:github/owncloud/client@v7.1.1")
        self.assertEqual(c["sqlite"]["cpe"], f"cpe:2.3:a:sqlite:sqlite:{c['sqlite']['version']}:*:*:*:*:*:*:*")
        self.assertIn({"name": "aity:craft:package", "value": "libs/sqlite"}, c["sqlite"]["properties"])

    def test_no_duplicates_and_a_connected_graph(self) -> None:
        bom = self.run_merge(shipped=True)
        purls = [c["purl"] for c in bom["components"] if c.get("purl")]
        self.assertEqual(len(purls), len(set(purls)))
        root = bom["metadata"]["component"]
        self.assertEqual((root["name"], root["version"]), ("drive-desktop", "v7.1.1-aity-3"))
        top = next(d for d in bom["dependencies"] if d["ref"] == root["bom-ref"])
        self.assertIn("pkg:generic/openssl@3.4.5", top["dependsOn"])
        refs = {d["ref"] for d in bom["dependencies"]}
        self.assertTrue({c["bom-ref"] for c in bom["components"]} <= refs)


if __name__ == "__main__":
    unittest.main()
