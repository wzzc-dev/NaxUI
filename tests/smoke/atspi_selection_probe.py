#!/usr/bin/env python3
"""Query the live NaxUI AtkText caret/selection through AT-SPI."""

import sys
import time

import pyatspi
from gi.repository import GLib

TEXT = "你好🙂B"
caret_events = []
selection_events = []


def pump_events():
    GLib.MainContext.default().iteration(False)


def event_listener(event):
    if event.type == "object:text-caret-moved":
        if node_name(event.source) == "文本":
            caret_events.append(int(event.detail1))
    elif event.type == "object:text-selection-changed":
        if node_name(event.source) == "文本":
            selection_events.append(True)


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


def role_name(node):
    try:
        return node.getRoleName()
    except Exception:
        return "invalid"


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


def wait_for_state(text, expected, label, timeout=12.0):
    deadline = time.monotonic() + timeout
    last = None
    while time.monotonic() < deadline:
        pump_events()
        last = read_state(text)
        if last == expected:
            return last
        time.sleep(0.05)
    raise RuntimeError(f"{label}: expected {expected!r}, got {last!r}")


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: atspi_selection_probe.py <title>")
    title = sys.argv[1]
    app, frame = wait_for_frame(title)
    print(f"atspi-selection: app={node_name(app)!r} frame={node_name(frame)!r}")
    entry = find_entry(frame, "文本")
    if entry is None:
        raise RuntimeError("no textbox/entry named '文本' found")
    text = entry.queryText()
    if text is None:
        raise RuntimeError("entry does not expose the AT-SPI Text interface")
    pyatspi.Registry.registerEventListener(
        event_listener,
        "object:text-caret-moved",
        "object:text-selection-changed",
    )
    full = text.getText(0, -1)
    print(f"atspi-selection: role={role_name(entry)!r} name={node_name(entry)!r} "
          f"text={full!r} chars={len(full)} utf8-bytes={len(full.encode('utf-8'))}")
    if full != TEXT:
        raise RuntimeError(f"text mismatch: {full!r}")

    reverse = wait_for_state(text, (1, 1, 1, 4, "好🙂B"), "reverse selection")
    print(f"atspi-selection: reverse caret={reverse[0]} "
          f"n_selections={reverse[1]} start={reverse[2]} end={reverse[3]} "
          f"selected={reverse[4]!r}")

    empty = wait_for_state(text, (4, 0, 0, 0, ""), "clamped empty")
    print(f"atspi-selection: clamped-empty caret={empty[0]} "
          f"n_selections={empty[1]} start={empty[2]} end={empty[3]} "
          f"selected={empty[4]!r}")

    full_selection = wait_for_state(text, (4, 1, 0, 4, TEXT), "clamped full")
    print(f"atspi-selection: clamped-full caret={full_selection[0]} "
          f"n_selections={full_selection[1]} start={full_selection[2]} "
          f"end={full_selection[3]} selected={full_selection[4]!r}")

    inactive = wait_for_state(text, (4, 0, 0, 0, ""), "inactive fallback")
    print(f"atspi-selection: inactive caret={inactive[0]} "
          f"n_selections={inactive[1]} start={inactive[2]} end={inactive[3]} "
          f"selected={inactive[4]!r}")

    deadline = time.monotonic() + 5.0
    while time.monotonic() < deadline and (not caret_events or not selection_events):
        pump_events()
        time.sleep(0.05)
    if not caret_events:
        raise RuntimeError("no object:text-caret-moved event was received")
    if 4 not in caret_events:
        raise RuntimeError(f"caret events did not include offset 4: {caret_events!r}")
    if not selection_events:
        raise RuntimeError("no object:text-selection-changed event was received")
    print(f"atspi-selection: signals caret-moved={caret_events!r} "
          f"selection-changed={len(selection_events)}")
    print("atspi-selection: PASS")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"atspi-selection: FAIL: {exc}", file=sys.stderr)
        sys.exit(1)
