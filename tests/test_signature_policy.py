"""Checks on the base image's container signature policy (run by scripts/lint.sh)."""

import json
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
CONTAINERS = ROOT / "images/base/rootfs/etc/containers"
KEY_DIR = "/etc/pki/containers/bootc-factory/"  # images/base/Containerfile copies keys/*.pub here


class SignaturePolicy(unittest.TestCase):
    def setUp(self):
        self.policy = json.loads((CONTAINERS / "policy.json").read_text())
        self.registries = self.policy["transports"]["docker"]

    def test_everything_else_is_rejected(self):
        self.assertEqual(self.policy["default"], [{"type": "reject"}])
        # Local-only transports: content already on the machine, needed by
        # podman build, rechunking and osbuild. They take local root to use.
        accepted = {t for t, scopes in self.policy["transports"].items()
                    if any(r["type"] == "insecureAcceptAnything" for reqs in scopes.values() for r in reqs)}
        self.assertEqual(accepted, {"containers-storage", "oci", "oci-archive"})

    def test_registries_need_our_signature(self):
        self.assertTrue(self.registries)
        for scope, reqs in self.registries.items():
            self.assertTrue(scope, "the empty scope would cover every registry")
            self.assertEqual([r["type"] for r in reqs], ["sigstoreSigned"], scope)
            self.assertEqual(reqs[0]["signedIdentity"], {"type": "matchRepository"}, scope)

    def test_trusted_keys_are_the_ones_in_keys(self):
        # Also catches a rotation that adds a key without trusting it.
        shipped = {KEY_DIR + p.name for p in (ROOT / "keys").glob("*.pub")}
        for scope, (req,) in self.registries.items():
            trusted = set(req.get("keyPaths", [])) | ({req["keyPath"]} if "keyPath" in req else set())
            self.assertEqual(trusted, shipped, scope)

    def test_signatures_are_looked_up_for_every_scope(self):
        lines = (CONTAINERS / "registries.d/bootc-factory.yaml").read_text().splitlines()
        config = [line for line in lines if not line.startswith("#")]
        expected = ["docker:"]
        for scope in self.registries:
            expected += [f"  {scope}:", "    use-sigstore-attachments: true"]
        self.assertEqual(config, expected)


if __name__ == "__main__":
    unittest.main()
