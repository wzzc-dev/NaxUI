#!/usr/bin/env python3
"""Read the live NaxUI AT-SPI tree, verify its value/actions, and invoke a control."""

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


def find_all(root, role, name=None):
    found = []
    for node in descendants(root):
        if node.getRole() != role:
            continue
        if name is None or node_name(node) == name:
            found.append(node)
    return found


def text_of(node):
    try:
        text = node.queryText()
        if text is not None:
            return text.getText(0, -1)
    except Exception:
        pass
    return ""


def dump_tree(frame):
    def visit(node, depth):
        parts = [f"{'  ' * depth}{role_name(node)} name={node_name(node)!r}"]
        text = text_of(node)
        if text:
            parts.append(f"text={text!r}")
        try:
            action = node.queryAction()
            if action is not None and action.nActions:
                parts.append(f"actions={[action.getName(i) for i in range(action.nActions)]}")
        except Exception:
            pass
        try:
            value = node.queryValue()
            if value is not None:
                parts.append(f"value={value.currentValue!r}")
        except Exception:
            pass
        print("atspi-tree: " + " ".join(parts))
        for child in children(node):
            visit(child, depth + 1)

    visit(frame, 0)


def wait_for_text(frame, expected, timeout=10.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if any(expected in text_of(node) or expected == node_name(node)
               for node in descendants(frame)):
            return True
        time.sleep(0.25)
    return False


def main():
    if len(sys.argv) != 4:
        raise SystemExit("usage: atspi_a11y_probe.py <title> <before> <after>")
    title, before, after = sys.argv[1:]
    app, frame = wait_for_frame(title)
    print(f"atspi: app={node_name(app)!r} frame={node_name(frame)!r}")
    dump_tree(frame)

    entries = find_all(frame, pyatspi.ROLE_ENTRY)
    buttons = find_all(frame, pyatspi.ROLE_PUSH_BUTTON)
    if not entries:
        raise RuntimeError("no textbox/entry found in AT-SPI tree")
    if not buttons:
        raise RuntimeError("no push button found in AT-SPI tree")

    entry = next((node for node in entries if node_name(node) == "名字"), entries[0])
    button = next((node for node in buttons if node_name(node) == "提交"), buttons[0])
    entry_name = node_name(entry)
    entry_value = text_of(entry)
    print(f"atspi: textbox role={role_name(entry)!r} name={entry_name!r} value={entry_value!r}")
    if entry_name != "名字":
        raise RuntimeError(f"textbox name mismatch: {entry_name!r}")
    if entry_value != "你好 42":
        raise RuntimeError(f"textbox value mismatch: {entry_value!r}")

    action = button.queryAction()
    action_names = [action.getName(i) for i in range(action.nActions)]
    print(f"atspi: button role={role_name(button)!r} name={node_name(button)!r} actions={action_names}")
    if not action_names or "click" not in action_names:
        raise RuntimeError("button does not expose the ATK click action")
    if not wait_for_text(frame, before, timeout=2.0):
        raise RuntimeError(f"status text {before!r} was not initially visible")

    invoked = bool(action.doAction(action_names.index("click")))
    print(f"atspi: invoke name={node_name(button)!r} returned={invoked}")
    if not invoked:
        raise RuntimeError("ATK action invocation returned false")
    if not wait_for_text(frame, after):
        dump_tree(frame)
        raise RuntimeError(f"status text did not change to {after!r} after invoke")

    print(f"atspi: action-result before={before!r} after={after!r}")
    print("atspi: PASS")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"atspi: FAIL: {exc}", file=sys.stderr)
        sys.exit(1)
