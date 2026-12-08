#!/usr/bin/env python3
"""Report the focused AT-SPI node and optionally wait for an expected control."""

import argparse
import sys
import time

import pyatspi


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


def is_focused(node):
    try:
        return node.getState().contains(pyatspi.STATE_FOCUSED)
    except Exception:
        return False


def state_flags(node):
    names = [
        ("checked", pyatspi.STATE_CHECKED),
        ("selected", pyatspi.STATE_SELECTED),
        ("expanded", pyatspi.STATE_EXPANDED),
        ("enabled", pyatspi.STATE_ENABLED),
    ]
    flags = []
    try:
        state = node.getState()
    except Exception:
        return flags
    for name, value in names:
        try:
            if state.contains(value):
                flags.append(name)
        except Exception:
            pass
    return flags


def text_of(node):
    try:
        text = node.queryText()
        if text is not None:
            return text.getText(0, -1)
    except Exception:
        pass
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
        app, frame = find_frame(title)
        if frame is not None:
            return app, frame
        time.sleep(0.25)
    raise RuntimeError(f"AT-SPI frame {title!r} did not appear")


def focused_nodes(frame):
    return [node for node in descendants(frame) if is_focused(node)]


def describe(node):
    parts = [f"role={role_name(node)!r}", f"name={node_name(node)!r}"]
    if is_focused(node):
        flags = state_flags(node)
        if flags:
            parts.append(f"flags={flags!r}")
        text = text_of(node)
        if text:
            parts.append(f"text={text!r}")
    return " ".join(parts)


def dump_tree(frame):
    def visit(node, depth):
        marker = "*" if is_focused(node) else " "
        print(f"atspi-focus-tree: {marker} {'  ' * depth}{describe(node)}")
        for child in children(node):
            visit(child, depth + 1)

    visit(frame, 0)


def main():
    parser = argparse.ArgumentParser(
        description="Report the focused AT-SPI node under a named frame."
    )
    parser.add_argument("title")
    parser.add_argument("expected", nargs="?")
    parser.add_argument(
        "--focused-only",
        action="store_true",
        help="do not print the full accessibility tree",
    )
    args = parser.parse_args()
    title = args.title
    expected = args.expected
    app, frame = wait_for_frame(title)
    print(f"atspi-focus: app={node_name(app)!r} frame={node_name(frame)!r}")
    if not args.focused_only:
        dump_tree(frame)

    deadline = time.monotonic() + 5.0
    found = []
    while time.monotonic() < deadline:
        found = focused_nodes(frame)
        if not expected or (len(found) == 1 and node_name(found[0]) == expected):
            break
        time.sleep(0.1)

    names = [node_name(node) for node in found]
    print(f"atspi-focus: focused_count={len(found)} names={names!r}")
    if expected is not None:
        if len(found) != 1:
            raise RuntimeError(f"expected one focused node, found {len(found)}")
        if node_name(found[0]) != expected:
            raise RuntimeError(
                f"expected focused name {expected!r}, found {node_name(found[0])!r}"
            )
    print("atspi-focus: PASS")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"atspi-focus: FAIL: {exc}", file=sys.stderr)
        sys.exit(1)
