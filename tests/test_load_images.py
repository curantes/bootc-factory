"""Tests for lib/factory/load-images with stub podman and skopeo, which keep
one file per image: storage/<digest> holds its name (run by scripts/lint.sh).
"""

import os
import pathlib
import subprocess
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parent.parent / "lib" / "factory" / "load-images"
A, B, OLD = ("sha256:" + c * 64 for c in "abc")
REPO = "quay.io/example/app"

PODMAN = r"""#!/usr/bin/env bash
case "$1 $2" in
"image exists") f=$STORAGE/${3#*@}; [[ -f $f && $(<"$f") == "${3%@*}" ]] ;;
"images --noheading")
	repo=${*: -1}; repo=${repo#reference=}
	for f in "$STORAGE"/*; do
		[[ -f $f && $(<"$f") == "$repo":* ]] && echo "${f##*/} ${f##*/}"
	done; true ;;
rmi*) [[ " $IN_USE " != *" $2 "* ]] && rm "$STORAGE/$2" ;;
*) echo "unexpected: podman $*" >&2; exit 99 ;;
esac
"""
# The layout directory holds the image's digest in a file. Naming an image
# takes the name away from the image that had it.
SKOPEO = r"""#!/usr/bin/env bash
src=${*: -2:1}; name=${*: -1}; name=${name#containers-storage:}
digest=$(<"${src#oci:}/digest")
[[ $digest != "$BROKEN" ]] || exit 1
for f in "$STORAGE"/*; do [[ -f $f && $(<"$f") == "$name" ]] && echo "<none>" >"$f"; done
echo "$name" >"$STORAGE/$digest"
"""


class LoadImages(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = pathlib.Path(tmp.name)
        self.bin, self.store, self.storage = root / "bin", root / "store", root / "storage"
        for d in (self.bin, self.store, self.storage):
            d.mkdir()
        for name, text in (("podman", PODMAN), ("skopeo", SKOPEO)):
            (self.bin / name).write_text(text)
            (self.bin / name).chmod(0o755)

    def ship(self, app, tag, digest):
        (self.store / app).mkdir()
        (self.store / app / "digest").write_text(digest)
        (self.store / f"{app}.ref").write_text(f"{REPO}:{tag}@{digest}\n")

    def run_loader(self, broken="", in_use=""):
        env = {**os.environ, "PATH": f"{self.bin}:{os.environ['PATH']}",
               "STORAGE": str(self.storage), "BROKEN": broken, "IN_USE": in_use}
        return subprocess.run(["bash", str(SCRIPT), str(self.store)], env=env,
                              capture_output=True, text=True)

    def stored(self):
        return {f.name: f.read_text().strip() for f in self.storage.iterdir()}

    def test_two_versions_of_one_repository(self):
        self.ship("a", "v1", A)
        self.ship("b", "v2", B)
        for _ in range(2):  # the second boot changes nothing
            self.assertEqual(self.run_loader().returncode, 0)
            self.assertEqual(self.stored(), {A: f"{REPO}:v1", B: f"{REPO}:v2"})

    def test_older_version_is_removed(self):
        for tag in ("v0", "v1"):  # another tag, and a new digest for the same one
            with self.subTest(tag=tag):
                (self.storage / OLD).write_text(f"{REPO}:{tag}")
                if not (self.store / "a").exists():
                    self.ship("a", "v1", A)
                (self.storage / A).unlink(missing_ok=True)
                self.assertEqual(self.run_loader().returncode, 0)
                self.assertEqual(self.stored(), {A: f"{REPO}:v1"})

    def test_image_in_use_is_kept(self):
        (self.storage / OLD).write_text(f"{REPO}:v0")
        self.ship("a", "v1", A)
        self.assertEqual(self.run_loader(in_use=OLD).returncode, 0)
        self.assertEqual(self.stored(), {A: f"{REPO}:v1", OLD: f"{REPO}:v0"})

    def test_failure_is_reported_after_loading_the_rest(self):
        self.ship("a", "v1", A)
        self.ship("b", "v2", B)
        result = self.run_loader(broken=A)
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"{A}: not loaded", result.stderr)
        self.assertEqual(self.stored(), {B: f"{REPO}:v2"})

    def test_nothing_embedded(self):
        self.assertEqual(self.run_loader().returncode, 0)


if __name__ == "__main__":
    unittest.main()
