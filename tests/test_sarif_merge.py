"""Unit tests for scripts/sarif-merge.py (run by scripts/lint.sh)."""

import importlib.util
import json
import pathlib
import tempfile
import unittest

_path = pathlib.Path(__file__).resolve().parent.parent / "scripts" / "sarif-merge.py"
_spec = importlib.util.spec_from_file_location("sarif_merge", _path)
sm = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(sm)


def report(scores, *findings):
    """A report with {CVE: score} as rules and (CVE, path) pairs as findings."""
    ids = list(scores)
    return {"version": "2.1.0", "runs": [{
        "tool": {"driver": {"name": "Trivy", "rules": [
            {"id": i, "properties": {"security-severity": s}} for i, s in scores.items()
        ]}},
        "results": [{
            "ruleId": cve,
            "ruleIndex": ids.index(cve),
            "message": {"text": f"{cve} in {path}"},
            "locations": [{"physicalLocation": {
                "artifactLocation": {"uri": path, "uriBaseId": "ROOTPATH"}}}],
        } for cve, path in findings],
    }]}


class Merge(unittest.TestCase):
    def merge(self, os_report, **apps):
        with tempfile.TemporaryDirectory() as d:
            def write(name, content):
                path = pathlib.Path(d, f"{name}.sarif")
                path.write_text(json.dumps(content))
                return str(path)

            out = pathlib.Path(d, "out.sarif")
            sm.main(str(out), write("os", os_report),
                    *(f"{name}={write(name, content)}" for name, content in apps.items()))
            doc = json.loads(out.read_text())
        self.assertEqual(len(doc["runs"]), 1)
        run = doc["runs"][0]
        rules = run["tool"]["driver"]["rules"]
        self.assertEqual(len({r["id"] for r in rules}), len(rules))
        found = []
        for r in run["results"]:
            self.assertEqual(rules[r["ruleIndex"]]["id"], r["ruleId"])
            found.append((r["ruleId"], r["locations"][0]["physicalLocation"]["artifactLocation"]["uri"]))
        return {r["id"]: r["properties"]["security-severity"] for r in rules}, found

    def test_every_finding_is_kept_and_points_to_its_cve(self):
        rules, found = self.merge(
            report({"CVE-1": "5.5"}, ("CVE-1", "usr/bin/x")),
            # The same CVE twice in one file: one per vulnerable library.
            one=report({"CVE-2": "8.0", "CVE-1": "5.5"},
                       ("CVE-1", "bin/one"), ("CVE-2", "bin/one"), ("CVE-2", "bin/one")),
            two=report({"CVE-3": "2.0", "CVE-2": "8.0"}, ("CVE-2", "bin/two"), ("CVE-3", "bin/two")),
        )
        self.assertEqual(list(rules), ["CVE-1", "CVE-2", "CVE-3"])
        self.assertEqual(found, [
            ("CVE-1", "usr/bin/x"),
            ("CVE-1", "one/bin/one"), ("CVE-2", "one/bin/one"), ("CVE-2", "one/bin/one"),
            ("CVE-2", "two/bin/two"), ("CVE-3", "two/bin/two"),
        ])

    def test_highest_severity_of_a_cve_wins(self):
        low, high = report({"CVE-1": "5.5"}, ("CVE-1", "a")), report({"CVE-1": "8.0"}, ("CVE-1", "b"))
        self.assertEqual(self.merge(low, app=high)[0], {"CVE-1": "8.0"})
        self.assertEqual(self.merge(high, app=low)[0], {"CVE-1": "8.0"})

    def test_without_apps_or_findings(self):
        self.assertEqual(self.merge(report({})), ({}, []))
        self.assertEqual(self.merge(report({}), app=report({})), ({}, []))


if __name__ == "__main__":
    unittest.main()
