#!/usr/bin/env python3
"""Fail when a compiled function grows past the arm64 conditional-branch range.

Nax emits arm64 conditional branches (b.cond/cbz/cbnz) with a 19-bit immediate
that only reaches +-1 MiB, and it masks the displacement instead of reporting
an out-of-range target. A function larger than 1 MiB therefore produces
conditional branches that wrap by 2 MiB and land inside an unrelated function's
body, which corrupts execution in ways that depend on link order.

Keeping every generated function below 1 MiB keeps those branches in range.
This check runs in CI so the constraint cannot silently regress.
"""

import os
import subprocess
import sys

LIMIT = 1024 * 1024


class InputError(Exception):
    """Raised when a requested binary cannot be inspected."""


def is_arm64_macho(path):
    out = subprocess.run(["file", path], capture_output=True, text=True).stdout
    return "Mach-O 64-bit executable arm64" in out


def symbol_sizes(path):
    out = subprocess.run(["nm", "-n", path], capture_output=True, text=True).stdout
    symbols = []
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 3 or parts[1] not in ("T", "t"):
            continue
        try:
            symbols.append((int(parts[0], 16), parts[2]))
        except ValueError:
            continue
    symbols.sort()
    return [(symbols[i][1], symbols[i + 1][0] - symbols[i][0])
            for i in range(len(symbols) - 1)]


def check(path):
    if not os.path.isfile(path):
        raise InputError(f"{path}: missing executable; build it before running "
                         "the arm64 conditional-branch guard")
    if not is_arm64_macho(path):
        raise InputError(f"{path}: not an arm64 Mach-O executable; refusing to "
                         "report a pass")
    return [(name, size) for name, size in symbol_sizes(path) if size >= LIMIT]


def main(paths):
    if not paths:
        print("usage: check-function-size.py <binary> [<binary>...]")
        return 2
    failures = 0
    for path in paths:
        try:
            oversized = check(path)
        except InputError as error:
            print(error)
            return 1
        for name, size in oversized:
            failures += 1
            print(f"{path}: {name} is {size} bytes of code, at or above the "
                  f"{LIMIT} byte arm64 conditional-branch limit")
    if failures:
        print("Split the function so every arm64 conditional branch stays in "
              "reach; see native/native.n handle_window_event for context.")
        return 1
    print(f"all functions under the {LIMIT} byte arm64 branch limit")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
