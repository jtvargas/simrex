#!/usr/bin/env python3
"""Compare read-only SimRex and xcrun simctl CLI latency, not Device Hub GUI speed.

Use two booted, portrait iPhone 18 Pro simulators on iOS 27.2 showing the same app.
Set SIMREX_HOME to the private set's SimRex home. simctl uses the default set.
"""

import argparse
import json
import os
from pathlib import Path
import plistlib
from statistics import median
import subprocess
import tempfile
import time
from uuid import UUID


TRIALS = 5
WIDTH, HEIGHT = 1206, 2622  # iPhone 18 Pro integrated display, in pixels
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-27-2"
MODEL = "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"


def commands(args, png):
    binary, sim, hub = args.binary, args.simrex_udid, args.hub_udid
    return {
        "list_devices": {
            "simrex": [binary, "list", "--json"],
            "simctl": ["xcrun", "simctl", "list", "-j", "devices"],
        },
        "check_running": {
            "simrex": [binary, "status", sim, "--json"],
            "simctl": ["xcrun", "simctl", "list", "-j", "devices", hub],
        },
        "list_apps": {
            "simrex": [binary, "app", sim, "list", "--system", "--json"],
            "simctl": ["xcrun", "simctl", "listapps", hub],
        },
        "native_png": {
            "simrex": [binary, "ui", sim, "screenshot", "--format", "png", "--max-width", str(WIDTH),
                       "--out", png, "--json"],
            "simctl": ["xcrun", "simctl", "io", hub, "screenshot", "--type=png", "--mask=ignored", png],
        },
    }


def check_png(path):
    with path.open("rb") as image:
        if image.read(8) != b"\x89PNG\r\n\x1a\n":
            raise ValueError("not a PNG")
        image.seek(-12, os.SEEK_END)
        if image.read() != b"\0\0\0\0IEND\xaeB`\x82":
            raise ValueError("incomplete PNG")
    info = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", path],
                          capture_output=True, check=True, text=True)
    fields = {line.strip() for line in info.stdout.splitlines()}
    if not {f"pixelWidth: {WIDTH}", f"pixelHeight: {HEIGHT}"} <= fields:
        raise ValueError(f"expected a native {WIDTH}x{HEIGHT} PNG")
    path.unlink()  # Each capture must create a fresh file.


def validate(operation, tool, output, args, png):
    if operation == "native_png":
        return check_png(png)
    if operation == "list_apps":
        if tool == "simrex":
            apps = json.loads(output)["apps"]
            installed = any(app["bundle_id"] == args.bundle_id for app in apps)
        else:
            # listapps emits an OpenStep plist, unsupported by Python's plistlib.
            xml = subprocess.run(["plutil", "-convert", "xml1", "-o", "-", "-"],
                                 input=output, capture_output=True, check=True)
            apps = plistlib.loads(xml.stdout)
            installed = args.bundle_id in apps
        if not installed:
            raise ValueError("expected app missing from inventory")
        return len(apps)

    body = json.loads(output)
    if tool == "simctl":
        devices = body["devices"]
        booted = any(d["udid"] == args.hub_udid and d["state"] == "Booted" and d["deviceTypeIdentifier"] == MODEL
                     for d in devices.get(RUNTIME, []))
        count = sum(map(len, devices.values()))
    elif operation == "list_devices":
        booted = any(d["sim"] == args.simrex_udid and d["state"] == "booted" and
                     d["device"] == "iPhone 18 Pro" and d["os"] == "iOS 27.2" for d in body["sims"])
        count = len(body["sims"])
    else:
        booted = body["sim"] == args.simrex_udid and body["state"] == "running"
        count = 1
    if not booted:
        raise ValueError("expected a running iPhone 18 Pro on iOS 27.2")
    return count


def benchmark(args, png):
    workflows = commands(args, png)
    results = {name: {tool: {"raw_ms": []} for tool in pair} for name, pair in workflows.items()}
    for trial in range(TRIALS + 1):  # Round zero warms both sides of every workflow.
        for index, (name, pair) in enumerate(workflows.items()):
            for tool in reversed(pair) if (trial + index) % 2 else pair:
                row = results[name][tool]
                try:
                    start = time.perf_counter_ns()
                    run = subprocess.run(pair[tool], capture_output=True, timeout=15, check=True)
                    elapsed = time.perf_counter_ns() - start
                    count = validate(name, tool, run.stdout, args, png)
                except (OSError, subprocess.SubprocessError, KeyError, TypeError, ValueError) as error:
                    # Do not publish paths, device IDs, or command output in a report.
                    detail = str(error) if type(error) is ValueError else type(error).__name__
                    raise SystemExit(f"{name} / {tool}, round {trial}: {detail}") from None
                if trial:
                    row["raw_ms"].append(round(elapsed / 1e6, 3))
                elif name in ("list_devices", "list_apps"):
                    row["warmup_items"] = count
    for pair in results.values():
        for row in pair.values():
            row["median_ms"] = median(row["raw_ms"])
    return {
        "scope": "CLI wall time including process startup, excluding validation; not GUI latency",
        "simrex": "SimRex private set; status includes engines, app list includes running state",
        "simctl": "xcrun simctl default set (Device Hub); running check uses list devices filtered by UDID",
        "device": "iPhone 18 Pro / iOS 27.2",
        "png_pixels": [WIDTH, HEIGHT],
        "warmup_pairs": 1,
        "measured_pairs": TRIALS,
        "order": "Sequential pairs; first CLI alternates by round and workflow",
        "workflows": results,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("simrex_udid", type=UUID, help="UDID in SIMREX_HOME")
    parser.add_argument("hub_udid", type=UUID, help="UDID in the default device set")
    parser.add_argument("--binary", type=Path, required=True, help="Path to the release simrex executable")
    parser.add_argument("--bundle-id", default="com.simrex.Trail", help="App expected on both devices")
    args = parser.parse_args()
    if args.simrex_udid == args.hub_udid:
        parser.error("supply two distinct device UDIDs")
    if not os.environ.get("SIMREX_HOME") or not Path(os.environ["SIMREX_HOME"]).is_dir():
        parser.error("set SIMREX_HOME to the running simulator's existing SimRex home")
    args.binary = args.binary.absolute()
    if not args.binary.is_file() or not os.access(args.binary, os.X_OK):
        parser.error("--binary must point to an executable file")
    args.simrex_udid = str(args.simrex_udid).upper()
    args.hub_udid = str(args.hub_udid).upper()
    with tempfile.TemporaryDirectory() as folder:
        report = benchmark(args, Path(folder) / "capture.png")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
