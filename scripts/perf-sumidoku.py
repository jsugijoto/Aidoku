#!/usr/bin/env python3
"""Benchmark Sumidoku endpoints Aidoku+ hits. Usage: perf-sumidoku.py [base_url]"""
import json, os, statistics, sys, time, urllib.request

BASE = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("SUMIDOKU_URL", "http://100.71.216.76:3000")
RUNS = 3

def call(method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(BASE + path, data=data, method=method,
                                 headers={"Content-Type": "application/json"})
    t0 = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=65) as r:
            raw = r.read()
        return time.perf_counter() - t0, len(raw), json.loads(raw) if raw else None
    except Exception as e:
        return time.perf_counter() - t0, 0, {"error": str(e)}

def bench(name, method, path, body=None):
    times, size, last = [], 0, None
    for _ in range(RUNS):
        dt, size, last = call(method, path, body)
        times.append(dt)
    print(f"{name:38s} cold {times[0]:6.2f}s  median {statistics.median(times):6.2f}s  {size/1024:7.1f}KB")
    return last

print(f"base {BASE}, {RUNS} runs each\n")
sources = bench("GET /sources", "GET", "/api/v1/sources")
bench("GET /settings", "GET", "/api/v1/settings")
bench("GET /library", "GET", "/api/v1/library")
bench("GET /downloads", "GET", "/api/v1/downloads")
enabled = [s for s in (sources or []) if s.get("enabled")] if isinstance(sources, list) else []
for s in enabled:
    bench(f"source {s['id']} {s.get('name','?')[:22]} listings-meta", "GET", f"/api/v1/sources/{s['id']}/listings")
    bench(f"source {s['id']} {s.get('name','?')[:22]} filters", "GET", f"/api/v1/sources/{s['id']}/filters")
bench("global search 'solo leveling'", "POST", "/api/v1/search",
      {"query": "solo leveling", "page": 1, "sourceIds": [s["id"] for s in enabled]})
for s in enabled[:4]:
    bench(f"source {s['id']} search 'one piece'", "POST", f"/api/v1/sources/{s['id']}/search", {"query": "one piece"})
lib = call("GET", "/api/v1/library")[2]
entries = lib if isinstance(lib, list) else (lib or {}).get("entries") or (lib or {}).get("manga") or []
if entries:
    mid = entries[0]["id"]
    bench(f"manga {mid} details", "GET", f"/api/v1/manga/{mid}")
    bench(f"manga {mid} chapters", "GET", f"/api/v1/manga/{mid}/chapters")
