#!/usr/bin/env python3
"""Focus a live AT-SPI control through AtkComponent and verify its state."""

import sys
import time

import pyatspi
from gi.repository import GLib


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


def main():
    if len(sys.argv) != 4:
        raise SystemExit(
            "usage: atspi_focus_action_probe.py <title> <role> <name>"
        )
    title, wanted_role, wanted_name = sys.argv[1:]
    app, frame = wait_for_frame(title)
    target = None
    for node in descendants(frame):
        if role_name(node) == wanted_role and node_name(node) == wanted_name:
            target = node
            break
    if target is None:
        raise RuntimeError(
            f"no AT-SPI node role={wanted_role!r} name={wanted_name!r}"
        )

    component = target.queryComponent()
    if component is None:
        raise RuntimeError("target does not expose the AT-SPI Component interface")
    if not component.grabFocus():
        raise RuntimeError("AtkComponent.grabFocus returned false")

    deadline = time.monotonic() + 5.0
    while time.monotonic() < deadline:
        pump_events()
        if target.getState().contains(pyatspi.STATE_FOCUSED):
            print(
                f"atspi-focus-action: app={node_name(app)!r} "
                f"frame={node_name(frame)!r} role={wanted_role!r} "
                f"name={wanted_name!r}"
            )
            print("atspi-focus-action: PASS")
            return
        time.sleep(0.05)
    raise RuntimeError("grabFocus returned true but the node was not FOCUSED")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"atspi-focus-action: FAIL: {exc}", file=sys.stderr)
        sys.exit(1)
