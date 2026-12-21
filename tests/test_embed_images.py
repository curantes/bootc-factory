"""Unit tests for lib/factory/embed-images (run by scripts/lint.sh)."""

import hashlib
import importlib.machinery
import importlib.util
import json
import pathlib
import tempfile
import unittest
from unittest import mock

_path = pathlib.Path(__file__).resolve().parent.parent / "lib" / "factory" / "embed-images"
_loader = importlib.machinery.SourceFileLoader("embed_images", str(_path))
_spec = importlib.util.spec_from_loader("embed_images", _loader)
ei = importlib.util.module_from_spec(_spec)
_loader.exec_module(ei)

INDEX = "sha256:" + "1" * 64
AMD64, ARM64 = "sha256:" + "a" * 64, "sha256:" + "b" * 64
NAME = "quay.io/prometheus/prometheus"


def entry(digest, arch, os="linux"):
    return {"digest": digest, "platform": {"os": os, "architecture": arch}}


def fetcher(manifest):
    def fetch(name, digest):
        return manifest
    return fetch


INDEX_MANIFEST = {"manifests": [
    entry(AMD64, "amd64"),
    entry(ARM64, "arm64"),
    entry("sha256:" + "c" * 64, "unknown", os="unknown"),  # attestation
]}


class ArchDigest(unittest.TestCase):
    def test_index_resolves_to_arch_keeping_tag(self):
        ref = f"{NAME}:v3.16.0@{INDEX}"
        self.assertEqual(ei.arch_digest(ref, "amd64", fetcher(INDEX_MANIFEST)), f"{NAME}:v3.16.0@{AMD64}")
        self.assertEqual(ei.arch_digest(ref, "arm64", fetcher(INDEX_MANIFEST)), f"{NAME}:v3.16.0@{ARM64}")

    def test_without_tag(self):
        self.assertEqual(ei.arch_digest(f"{NAME}@{INDEX}", "amd64", fetcher(INDEX_MANIFEST)), f"{NAME}@{AMD64}")

    def test_single_manifest_is_kept(self):
        ref = f"{NAME}:v3.16.0@{AMD64}"
        self.assertEqual(ei.arch_digest(ref, "amd64", fetcher({"config": {}, "layers": []})), ref)

    def test_missing_arch_fails(self):
        with self.assertRaises(SystemExit):
            ei.arch_digest(f"{NAME}:v1@{INDEX}", "s390x", fetcher(INDEX_MANIFEST))

    def test_unpinned_fails(self):
        for ref in (f"{NAME}:v3.16.0", f"{NAME}:latest@sha256:abc"):
            with self.assertRaises(SystemExit):
                ei.arch_digest(ref, "amd64", fetcher(INDEX_MANIFEST))


class PinQuadlet(unittest.TestCase):
    def test_rewrites_only_the_image_line(self):
        with tempfile.TemporaryDirectory() as d:
            q = pathlib.Path(d, "app.container")
            q.write_text(f"[Container]\nImage={NAME}:v3.16.0@{INDEX}\nPull=never\n")
            with mock.patch.object(ei, "fetch_raw", fetcher(INDEX_MANIFEST)):
                new = ei.pin_quadlet("app.container", str(q), "amd64")
            self.assertEqual(new, f"{NAME}:v3.16.0@{AMD64}")
            self.assertEqual(q.read_text(), f"[Container]\nImage={new}\nPull=never\n")

    def test_needs_exactly_one_image_line(self):
        with tempfile.TemporaryDirectory() as d:
            q = pathlib.Path(d, "app.container")
            q.write_text("[Container]\n")
            with self.assertRaises(SystemExit):
                ei.pin_quadlet("app.container", str(q), "amd64")


class Embed(unittest.TestCase):
    def skopeo(self, arch):
        """A subprocess.run that writes the OCI layout skopeo would."""
        def run(cmd, check):
            layout = pathlib.Path(cmd[-1].removeprefix("oci:"))
            blobs = layout / "blobs" / "sha256"
            blobs.mkdir(parents=True)
            (blobs / "conf").write_text(json.dumps({"os": "linux", "architecture": arch}))
            (blobs / "man").write_text(json.dumps({"config": {"digest": "sha256:conf"}}))
            (layout / "index.json").write_text(json.dumps({"manifests": [{"digest": "sha256:man"}]}))
        return run

    def embed(self, store, arch):
        with mock.patch.object(ei.subprocess, "run", self.skopeo(arch)), \
                mock.patch.object(ei.os, "setxattr"):
            ei.embed("app.container", f"{NAME}:v1@{AMD64}", store, "arm64")

    def test_right_architecture(self):
        with tempfile.TemporaryDirectory() as d:
            self.embed(d, "arm64")
            self.assertEqual(pathlib.Path(d, "app.ref").read_text(), f"{NAME}:v1@{AMD64}\n")

    def test_wrong_architecture_fails(self):
        with tempfile.TemporaryDirectory() as d:
            with self.assertRaises(SystemExit):
                self.embed(d, "amd64")
            self.assertFalse(pathlib.Path(d, "app.ref").exists())


class Verified(unittest.TestCase):
    def test_matching_digest(self):
        raw = json.dumps(INDEX_MANIFEST).encode()
        digest = "sha256:" + hashlib.sha256(raw).hexdigest()
        self.assertEqual(ei.verified(raw, NAME, digest), INDEX_MANIFEST)

    def test_mismatch_fails(self):
        with self.assertRaises(SystemExit):
            ei.verified(b"{}", NAME, INDEX)


if __name__ == "__main__":
    unittest.main()
