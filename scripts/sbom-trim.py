#!/usr/bin/python3
"""Reduce an SPDX 2.3 JSON SBOM to package level and add embedded apps to it.

Removes `files` and every relationship that references a file, and marks
packages as not file-analyzed, so the document stays valid SPDX while fitting
the 16 MB limit of GitHub attestations. The packages of each app SBOM are
added the same way, as contained in the package the first SBOM describes.

Usage: sbom-trim.py <in.spdx.json> <out.spdx.json> [<app.spdx.json>...]
"""

import json
import sys

DOCUMENT = "SPDXRef-DOCUMENT"


def trim(doc):
    """Drop file entries from doc in place; return how many."""
    file_ids = {f["SPDXID"] for f in doc.pop("files", [])}
    doc["relationships"] = [
        r for r in doc.get("relationships", [])
        if r.get("spdxElementId") not in file_ids and r.get("relatedSpdxElement") not in file_ids
    ]
    for pkg in doc.setdefault("packages", []):
        pkg["filesAnalyzed"] = False
        pkg.pop("packageVerificationCode", None)
        pkg.pop("hasFiles", None)
    return len(file_ids)


def described(doc):
    """SPDX ID of the one package the document describes."""
    roots = [
        r["relatedSpdxElement"] for r in doc["relationships"]
        if r["spdxElementId"] == DOCUMENT and r["relationshipType"] == "DESCRIBES"
    ]
    if len(roots) != 1:
        raise SystemExit(f"{doc.get('name')}: expected one described package, found {len(roots)}")
    return roots[0]


def add_app(doc, app, prefix):
    """Add the (trimmed) app document's packages to doc."""
    root, app_root = described(doc), described(app)
    # IDs are only unique within a document.
    ids = {p["SPDXID"]: prefix + p["SPDXID"].removeprefix("SPDXRef-") for p in app["packages"]}
    for pkg in app["packages"]:
        doc["packages"].append({**pkg, "SPDXID": ids[pkg["SPDXID"]]})
    for r in app["relationships"]:
        if r["spdxElementId"] == DOCUMENT:
            continue
        doc["relationships"].append({
            **r,
            "spdxElementId": ids.get(r["spdxElementId"], r["spdxElementId"]),
            "relatedSpdxElement": ids.get(r["relatedSpdxElement"], r["relatedSpdxElement"]),
        })
    doc["relationships"].append({
        "spdxElementId": root,
        "relatedSpdxElement": ids[app_root],
        "relationshipType": "CONTAINS",
    })
    # Syft derives a LicenseRef from the license itself: same ID, same license.
    known = {lic["licenseId"] for lic in doc.get("hasExtractedLicensingInfos", [])}
    for lic in app.get("hasExtractedLicensingInfos", []):
        if lic["licenseId"] not in known:
            doc.setdefault("hasExtractedLicensingInfos", []).append(lic)


def load(path):
    with open(path) as fh:
        return json.load(fh)


def main(src, dst, *apps):
    doc = load(src)
    removed = trim(doc)
    for n, path in enumerate(apps, 1):
        app = load(path)
        removed += trim(app)
        add_app(doc, app, f"SPDXRef-App{n}-")
    with open(dst, "w") as fh:
        json.dump(doc, fh, separators=(",", ":"))
    print(f"{dst}: {len(doc['packages'])} packages, {len(doc['relationships'])} relationships, "
          f"{len(apps)} apps added, {removed} file entries removed")


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
