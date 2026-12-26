"""Tests for `scripts/plan.sh changed` (run by scripts/lint.sh)."""

import json
import pathlib
import subprocess
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent


def changed(*files):
    out = subprocess.run(
        [str(ROOT / "scripts" / "plan.sh"), "changed", *files],
        cwd=ROOT, check=True, capture_output=True, text=True,
    ).stdout
    return json.loads(out)


NOTHING = {"base": False, "roles": []}


class Changed(unittest.TestCase):
    def test_image_scripts_rebuild_everything(self):
        for f in ("scripts/build.sh", "scripts/lib.sh", "scripts/scan.sh",
                  "scripts/vm-checks/base.sh", "scripts/plan.sh", "scripts/brand-new.sh"):
            with self.subTest(f=f):
                got = changed(f)
                self.assertTrue(got["base"])
                self.assertIn("prometheus", got["roles"])

    def test_tooling_scripts_build_nothing(self):
        for f in ("scripts/lint.sh", "scripts/new-role.sh", "scripts/vm-exec.sh",
                  "scripts/setup-wizard.sh", "scripts/policy-guard.py",
                  "scripts/disk-image.sh", "scripts/disk-test.sh",
                  "scripts/vm-checks/installed.sh"):
            with self.subTest(f=f):
                self.assertEqual(changed(f), NOTHING)

    def test_tooling_script_with_a_role_builds_only_that_role(self):
        got = changed("scripts/lint.sh",
                      "images/roles/prometheus/rootfs/usr/share/containers/systemd/prometheus.container")
        self.assertEqual(got, {"base": False, "roles": ["prometheus"]})

    def test_docs_and_tests_build_nothing(self):
        self.assertEqual(changed("docs/operations.md", "tests/test_plan.py"), NOTHING)


if __name__ == "__main__":
    unittest.main()
