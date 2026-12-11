#!/usr/bin/env python3
"""Compares sync dumps (docs/cloud-sync-e2e-test-plan.md section 3, checks 1, 2 and 6).

    python3 -I scripts/sync-e2e/compare.py results/<A>/dump.json results/<B>/dump.json [results/<A>/cloud-dump.json]

PASS when every device is idle with 0 dirty fields and no error, and all files hold the same rows
(table, id, values, clocks). Prints the first difference otherwise. Exit code 0 = PASS.
"""
import json
import sys


def rows(path):
    with open(path) as handle:
        data = json.load(handle)
    return data, {(r["t"], r["id"]): (r["v"], r["c"]) for r in data["rows"]}


def main(paths):
    if len(paths) < 2:
        print(__doc__)
        return 2
    loaded = [(p,) + rows(p) for p in paths]
    for path, data, _ in loaded:
        if "status" in data and (data["status"] != "idle" or data["dirtyFields"] != 0 or data["lastError"]):
            print(f"FAIL {path}: status {data['status']}, dirty {data['dirtyFields']}, error {data['lastError']}")
            return 1
    base_path, _, base = loaded[0]
    for path, _, other in loaded[1:]:
        for key in sorted(set(base) | set(other)):
            if base.get(key) != other.get(key):
                print(f"FAIL {key[0]} {key[1]}:\n  {base_path}: {base.get(key)}\n  {path}: {other.get(key)}")
                return 1
    print(f"PASS {len(base)} rows the same in {len(loaded)} files")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
