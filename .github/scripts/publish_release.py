#!/usr/bin/env python3
"""Create a GitHub release and upload the ipa, no gh cli needed."""
import argparse
import json
import os
import pathlib
import urllib.request

parser = argparse.ArgumentParser()
parser.add_argument("--repo", required=True)
parser.add_argument("--tag", required=True)
parser.add_argument("--title", required=True)
parser.add_argument("--file", required=True, action="append", dest="files")
args = parser.parse_args()

token = os.environ["GH_TOKEN"]
headers = {
    "Authorization": f"Bearer {token}",
    "Accept": "application/vnd.github+json",
    "X-GitHub-Api-Version": "2022-11-28",
}


def call(url, data=None, content_type="application/json"):
    req = urllib.request.Request(url, data=data, headers={**headers, "Content-Type": content_type})
    with urllib.request.urlopen(req) as resp:
        return json.loads(resp.read())


body = json.dumps({
    "tag_name": args.tag,
    "name": args.title,
    "body": "Aidoku with a built-in Sumidoku source. Sideload the ipa or add https://github.com/jsugijoto/Aidoku/releases/latest/download/apps.json as a source in BariStore/AltStore.",
}).encode()
release = call(f"https://api.github.com/repos/{args.repo}/releases", body)

asset = None
for name in args.files:
    path = pathlib.Path(name)
    upload_url = release["upload_url"].split("{")[0] + f"?name={path.name}"
    uploaded = call(upload_url, path.read_bytes(), "application/octet-stream")
    if asset is None:
        asset = uploaded

print(f"::notice::released {args.tag} {asset['browser_download_url']} {asset['size']} bytes")
out = os.environ.get("GITHUB_OUTPUT")
if out:
    with open(out, "a") as f:
        f.write(f"url={asset['browser_download_url']}\n")
        f.write(f"size={asset['size']}\n")
