#!/usr/bin/env python3
"""Write caret and selection through the live AtkText interface, then read back."""

import sys
import time

import pyatspi
from gi.repository import GLib

TEXT = "你好 42"


def pump_events():
    GLib.MainContext.default().iteration(False)


def children(node):
    try:
        count = node.childCount
    except Exception:
        return
    for index in range(count):
        try:
            child = node.getChildAtIndex(index)
        except Exception:
            continue
        if child is not None:
            yield child


def descendants(node):
    yield node
    for child in children(node):
        yield from descendants(child)


def node_name(node):
    try:
        return node.name or ""
    except Exception:
        return ""


def find_frame(title):
    desktop = pyatspi.Registry.getDesktop(0)
    for app_index in range(desktop.childCount):
        try:
            app = desktop.getChildAtIndex(app_index)
        except Exception:
            continue
        if app is None:
            continue
        for node in descendants(app):
            if node.getRole() == pyatspi.ROLE_FRAME and title in node_name(node):
                return app, node
    return None, None


def wait_for_frame(title, timeout=30.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        pump_events()
        app, frame = find_frame(title)
        if frame is not None:
            return app, frame
        time.sleep(0.25)
    raise RuntimeError(f"AT-SPI frame {title!r} did not appear")


def find_entry(frame, name):
    for node in descendants(frame):
        if node.getRole() == pyatspi.ROLE_ENTRY and node_name(node) == name:
            return node
    return None


def read_state(text):
    caret = int(text.get_caretOffset())
    count = int(text.getNSelections())
    selection = text.getSelection(0) if count > 0 else (0, 0)
    start = int(selection[0])
    end = int(selection[1])
    selected = text.getText(start, end) if count > 0 else ""
    return caret, count, start, end, selected


def wait_for_state(text, expected, label, timeout=8.0):
    deadline = time.monotonic() + timeout
    last = None
    while time.monotonic() < deadline:
        pump_events()
        last = read_state(text)
        if last == expected:
            return last
        time.sleep(0.05)
    raise RuntimeError(f"{label}: expected {expected!r}, got {last!r}")


def read_ranges(text):
    count = int(text.getNSelections())
    ranges = []
    for index in range(count):
        selection = text.getSelection(index)
        ranges.append((int(selection[0]), int(selection[1])))
    return count, ranges


def wait_for_ranges(text, expected, label, timeout=8.0):
    deadline = time.monotonic() + timeout
    last = None
    while time.monotonic() < deadline:
        pump_events()
        last = read_ranges(text)
        if last == expected:
            return last
        time.sleep(0.05)
    raise RuntimeError(f"{label}: expected {expected!r}, got {last!r}")


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: atspi_text_write_probe.py <title>")
    _, frame = wait_for_frame(sys.argv[1])
    entry = find_entry(frame, "名字")
    if entry is None:
        raise RuntimeError("no textbox/entry named '名字' found")
    text = entry.queryText()
    if text is None:
        raise RuntimeError("entry does not expose the AT-SPI Text interface")
    full = text.getText(0, -1)
    print(f"atspi-write: role={entry.getRoleName()!r} name={node_name(entry)!r} "
          f"text={full!r} chars={len(full)}")
    if full != TEXT:
        raise RuntimeError(f"text mismatch: {full!r}")

    if not text.setCaretOffset(2):
        raise RuntimeError("AtkText.setCaretOffset(2) returned false")
    caret = wait_for_state(text, (2, 0, 0, 0, ""), "caret set")
    print(f"atspi-write: setCaretOffset caret={caret[0]}")

    if not text.setSelection(0, 1, 3):
        raise RuntimeError("AtkText.setSelection(1, 3) returned false")
    selected = wait_for_state(text, (3, 1, 1, 3, "好 "), "forward selection")
    print(f"atspi-write: setSelection caret={selected[0]} "
          f"n_selections={selected[1]} start={selected[2]} end={selected[3]} "
          f"selected={selected[4]!r}")

    if not text.setSelection(0, 3, 1):
        raise RuntimeError("AtkText.setSelection(3, 1) returned false")
    reverse = wait_for_state(text, (1, 1, 1, 3, "好 "), "reverse selection")
    print(f"atspi-write: reverse caret={reverse[0]} n_selections={reverse[1]} "
          f"start={reverse[2]} end={reverse[3]} selected={reverse[4]!r}")

    if not text.setSelection(0, 0, 1):
        raise RuntimeError("AtkText.setSelection(0, 0, 1) returned false")
    seeded = wait_for_ranges(text, (1, [(0, 1)]), "multi-selection seed")
    print(f"atspi-write: multi-seed n_selections={seeded[0]} "
          f"ranges={seeded[1]!r}")

    if not text.addSelection(2, 3):
        raise RuntimeError("AtkText.addSelection(2, 3) returned false")
    added = wait_for_ranges(text, (2, [(0, 1), (2, 3)]),
                            "add adjacent selection")
    added_text = [text.getText(start, end) for start, end in added[1]]
    print(f"atspi-write: addSelection n_selections={added[0]} "
          f"ranges={added[1]!r} selected={added_text!r}")

    if not text.addSelection(0, 3):
        raise RuntimeError("AtkText.addSelection(0, 3) returned false")
    merged = wait_for_ranges(text, (1, [(0, 3)]), "merge overlapping selection")
    merged_text = [text.getText(start, end) for start, end in merged[1]]
    print(f"atspi-write: addSelection-overlap n_selections={merged[0]} "
          f"ranges={merged[1]!r} selected={merged_text!r}")

    if not text.setSelection(0, 0, 1):
        raise RuntimeError("AtkText.setSelection(0, 0, 1) reset returned false")
    if not text.addSelection(2, 3):
        raise RuntimeError("AtkText.addSelection(2, 3) reset returned false")
    wait_for_ranges(text, (2, [(0, 1), (2, 3)]), "multi-selection reset")

    if not text.removeSelection(0):
        raise RuntimeError("AtkText.removeSelection(0) returned false")
    removed = wait_for_ranges(text, (1, [(2, 3)]), "remove first selection")
    removed_text = [text.getText(start, end) for start, end in removed[1]]
    print(f"atspi-write: removeSelection n_selections={removed[0]} "
          f"ranges={removed[1]!r} selected={removed_text!r}")

    if text.addSelection(3, 3):
        raise RuntimeError("AtkText.addSelection(3, 3) accepted an empty range")
    empty = read_ranges(text)
    if empty != (1, [(2, 3)]):
        raise RuntimeError(
            f"empty addSelection changed ranges: expected (1, [(2, 3)]), "
            f"got {empty!r}")
    print(f"atspi-write: addSelection-empty n_selections={empty[0]} "
          f"ranges={empty[1]!r}")

    if not text.setCaretOffset(99):
        raise RuntimeError("AtkText.setCaretOffset(99) returned false")
    clamped = wait_for_state(text, (len(TEXT), 0, 0, 0, ""), "caret clamp")
    print(f"atspi-write: clamped caret={clamped[0]} n_selections={clamped[1]}")
    print("atspi-write: PASS")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"atspi-write: FAIL: {exc}", file=sys.stderr)
        sys.exit(1)
