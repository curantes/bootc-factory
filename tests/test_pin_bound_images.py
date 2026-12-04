"""Unit tests for lib/factory/pin-bound-images (run by scripts/lint.sh)."""

import hashlib
import importlib.machinery
import importlib.util
import json
import pathlib
import unittest

_path = pathlib.Path(__file__).resolve().parent.parent / "lib" / "factory" / "pin-bound-images"
_loader = importlib.machinery.SourceFileLoader("pin_bound_images", str(_path))
_spec = importlib.util.spec_from_loader("pin_bound_images", _loader)
pbi = importlib.util.module_from_spec(_spec)
_loader.exec_module(pbi)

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
        self.assertEqual(pbi.arch_digest(ref, "amd64", fetcher(INDEX_MANIFEST)), f"{NAME}:v3.16.0@{AMD64}")
        self.assertEqual(pbi.arch_digest(ref, "arm64", fetcher(INDEX_MANIFEST)), f"{NAME}:v3.16.0@{ARM64}")

    def test_without_tag(self):
        self.assertEqual(pbi.arch_digest(f"{NAME}@{INDEX}", "amd64", fetcher(INDEX_MANIFEST)), f"{NAME}@{AMD64}")

    def test_single_manifest_is_kept(self):
        ref = f"{NAME}:v3.16.0@{AMD64}"
        self.assertEqual(pbi.arch_digest(ref, "amd64", fetcher({"config": {}, "layers": []})), ref)

    def test_missing_arch_fails(self):
        with self.assertRaises(SystemExit):
            pbi.arch_digest(f"{NAME}:v1@{INDEX}", "s390x", fetcher(INDEX_MANIFEST))

    def test_unpinned_fails(self):
        for ref in (f"{NAME}:v3.16.0", f"{NAME}:latest@sha256:abc"):
            with self.assertRaises(SystemExit):
                pbi.arch_digest(ref, "amd64", fetcher(INDEX_MANIFEST))


class Verified(unittest.TestCase):
    def test_matching_digest(self):
        raw = json.dumps(INDEX_MANIFEST).encode()
        digest = "sha256:" + hashlib.sha256(raw).hexdigest()
        self.assertEqual(pbi.verified(raw, NAME, digest), INDEX_MANIFEST)

    def test_mismatch_fails(self):
        with self.assertRaises(SystemExit):
            pbi.verified(b"{}", NAME, INDEX)


if __name__ == "__main__":
    unittest.main()
