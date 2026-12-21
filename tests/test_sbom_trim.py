"""Unit tests for scripts/sbom-trim.py (run by scripts/lint.sh)."""

import importlib.util
import json
import pathlib
import tempfile
import unittest

_path = pathlib.Path(__file__).resolve().parent.parent / "scripts" / "sbom-trim.py"
_spec = importlib.util.spec_from_file_location("sbom_trim", _path)
st = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(st)


def rel(a, kind, b):
    return {"spdxElementId": a, "relationshipType": kind, "relatedSpdxElement": b}


def doc(name, license_id):
    """A document whose IDs are the same for every name."""
    return {
        "name": name,
        "files": [{"SPDXID": "SPDXRef-File-1"}],
        "packages": [
            {"SPDXID": "SPDXRef-Root", "name": name},
            {"SPDXID": "SPDXRef-Package-1", "name": f"{name}-lib", "hasFiles": ["SPDXRef-File-1"]},
        ],
        "hasExtractedLicensingInfos": [{"licenseId": "LicenseRef-shared"}, {"licenseId": license_id}],
        "relationships": [
            rel("SPDXRef-DOCUMENT", "DESCRIBES", "SPDXRef-Root"),
            rel("SPDXRef-Root", "CONTAINS", "SPDXRef-Package-1"),
            rel("SPDXRef-Package-1", "OTHER", "SPDXRef-File-1"),
        ],
    }


class Trim(unittest.TestCase):
    def run_main(self, *docs):
        with tempfile.TemporaryDirectory() as d:
            paths = []
            for n, content in enumerate(docs):
                paths.append(pathlib.Path(d, f"{n}.json"))
                paths[-1].write_text(json.dumps(content))
            out = pathlib.Path(d, "out.json")
            st.main(str(paths[0]), str(out), *map(str, paths[1:]))
            return json.loads(out.read_text())

    def test_files_are_removed(self):
        out = self.run_main(doc("os", "LicenseRef-os"))
        self.assertNotIn("files", out)
        self.assertNotIn("SPDXRef-File-1", json.dumps(out))

    def test_apps_are_contained_in_the_image(self):
        out = self.run_main(doc("os", "LicenseRef-os"), doc("a", "LicenseRef-a"), doc("b", "LicenseRef-b"))
        names = {p["SPDXID"]: p["name"] for p in out["packages"]}
        self.assertEqual(len(names), len(out["packages"]))  # IDs stay unique
        self.assertEqual(sorted(names.values()), ["a", "a-lib", "b", "b-lib", "os", "os-lib"])
        edges = {(names.get(r["spdxElementId"], r["spdxElementId"]), r["relationshipType"],
                  names[r["relatedSpdxElement"]]) for r in out["relationships"]}
        self.assertEqual(edges, {
            ("SPDXRef-DOCUMENT", "DESCRIBES", "os"), ("os", "CONTAINS", "os-lib"),
            ("os", "CONTAINS", "a"), ("a", "CONTAINS", "a-lib"),
            ("os", "CONTAINS", "b"), ("b", "CONTAINS", "b-lib"),
        })
        self.assertEqual([lic["licenseId"] for lic in out["hasExtractedLicensingInfos"]],
                         ["LicenseRef-shared", "LicenseRef-os", "LicenseRef-a", "LicenseRef-b"])


if __name__ == "__main__":
    unittest.main()
