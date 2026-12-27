#!/usr/bin/python3
"""Merge Trivy's reports on embedded app images into the one on the OS image.

GitHub keeps one report per upload category, so the findings of an image and
of the apps inside it go into a single SARIF run: when an app is updated or
removed, its alerts close by themselves. Paths in an app get the app's name
in front (node-exporter/bin/node_exporter).

Usage: sarif-merge.py <out.sarif> <os.sarif> [<app>=<app.sarif>...]
"""

import json
import sys


def load(path):
    """Return a report and its only run."""
    with open(path) as fh:
        doc = json.load(fh)
    if len(doc["runs"]) != 1:
        raise SystemExit(f"{path}: expected one run, found {len(doc['runs'])}")
    return doc, doc["runs"][0]


def score(rule):
    return float(rule.get("properties", {}).get("security-severity", 0))


def add_app(run, app_run, name):
    """Add the app's findings, and the rules (CVEs) they refer to, to run."""
    rules = run["tool"]["driver"]["rules"]
    index = {rule["id"]: n for n, rule in enumerate(rules)}
    for rule in app_run["tool"]["driver"]["rules"]:
        if rule["id"] not in index:
            index[rule["id"]] = len(rules)
            rules.append(rule)
        # GitHub shows one severity per CVE, and AlmaLinux may rate it lower
        # than it is for the app: keep the highest.
        elif score(rule) > score(rules[index[rule["id"]]]):
            rules[index[rule["id"]]] = rule
    for result in app_run["results"]:
        result["ruleIndex"] = index[result["ruleId"]]
        for location in result["locations"]:
            artifact = location["physicalLocation"]["artifactLocation"]
            artifact["uri"] = f"{name}/{artifact['uri']}"
            # The base is the OS image's root, where the app's files aren't.
            artifact.pop("uriBaseId", None)
        run["results"].append(result)


def main(dst, src, *apps):
    doc, run = load(src)
    for app in apps:
        name, path = app.split("=", 1)
        add_app(run, load(path)[1], name)
    with open(dst, "w") as fh:
        json.dump(doc, fh)
    print(f"{dst}: {len(run['results'])} findings, {len(run['tool']['driver']['rules'])} CVEs, "
          f"{len(apps)} apps added")


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
