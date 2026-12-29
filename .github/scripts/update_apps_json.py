#!/usr/bin/env python3
"""Prepend a version entry to apps.json for the latest release build."""
import argparse
import datetime
import json
import pathlib

parser = argparse.ArgumentParser()
parser.add_argument("--version", required=True)
parser.add_argument("--build", required=True)
parser.add_argument("--url", required=True)
parser.add_argument("--size", required=True, type=int)
args = parser.parse_args()

path = pathlib.Path("apps.json")
data = json.loads(path.read_text())
app = data["apps"][0]
versions = [
    v for v in app.get("versions", [])
    if not (v.get("version") == args.version and v.get("buildVersion") == args.build)
]
versions.insert(0, {
    "version": args.version,
    "buildVersion": args.build,
    "date": datetime.date.today().isoformat(),
    "localizedDescription": "Aidoku with a built-in Sumidoku source.",
    "downloadURL": args.url,
    "size": args.size,
    "minOSVersion": "15.0",
})
app["versions"] = versions[:10]
path.write_text(json.dumps(data, indent=2) + "\n")
