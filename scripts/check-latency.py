#!/usr/bin/env python3
"""Measure CLI latency against an already-running test simulator, including process startup."""

import argparse
import concurrent.futures
import json
import math
import subprocess
import time


def measure(command):
    start = time.monotonic_ns()
    result = subprocess.run(command, capture_output=True, timeout=15, check=True)
    elapsed = (time.monotonic_ns() - start) / 1e6
    body = json.loads(result.stdout)
    if command[1] == "status" and body.get("state") == "shutdown":
        raise SystemExit("Choose a running test simulator.")
    return elapsed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sim", help="Test simulator name or UDID")
    parser.add_argument("--binary", default="simrex")
    parser.add_argument("--clients", type=int, choices=range(1, 9), default=1)
    args = parser.parse_args()
    failed = False
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.clients) as pool:
        for command in ([args.binary, "list", "--json"], [args.binary, "status", args.sim, "--json"]):
            measure(command)
            samples = sorted(pool.map(measure, [command] * 20))
            p95 = samples[math.ceil(0.95 * len(samples)) - 1]
            print(f"{command[1]}: p95 {p95:.1f} ms, max {samples[-1]:.1f} ms, {args.clients} client(s)")
            failed |= p95 >= 100
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
