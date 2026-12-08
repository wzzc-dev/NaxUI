#!/usr/bin/env python3
"""Query a JSON dump produced by tests/smoke/macos_ax_dump.m."""

import json
import sys


def nodes(value):
    if not isinstance(value, dict):
        return
    yield value
    for child in value.get("children", []):
        yield from nodes(child)


def label_of(node):
    return node.get("description") or node.get("title") or ""


def window_document(document):
    return document.get("window", {})


def find_nodes(document, role, label=None):
    for node in nodes(window_document(document)):
        if node.get("role") != role:
            continue
        if label is not None and label_of(node) != label:
            continue
        yield node


def focused_node(document):
    node = document.get("focusedNode")
    return node if isinstance(node, dict) else {}


def boolish(value):
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return value != 0
    return str(value).strip().lower() in {"1", "true", "yes"}


def main():
    if len(sys.argv) < 3:
        raise SystemExit(
            "usage: macos_public_ax_query.py <dump.json> <command> [args]"
        )
    with open(sys.argv[1], encoding="utf-8") as stream:
        document = json.load(stream)
    command = sys.argv[2]
    args = sys.argv[3:]

    if command == "focused":
        print(json.dumps(focused_node(document), ensure_ascii=False))
        return
    if command == "focused-key":
        print(focused_node(document).get(args[0], ""))
        return
    if command == "find":
        role = args[0]
        label = args[1] if len(args) > 1 and args[1] != "-" else None
        matches = list(find_nodes(document, role, label))
        print(json.dumps(matches[0] if matches else {}, ensure_ascii=False))
        return
    if command == "count":
        role = args[0]
        label = args[1] if len(args) > 1 and args[1] != "-" else None
        print(len(list(find_nodes(document, role, label))))
        return
    if command == "state":
        role, label, key = args[:3]
        matches = list(find_nodes(document, role, label))
        print(matches[0].get(key, "") if matches else "")
        return
    if command == "descendants":
        print(
            "\n".join(
                sorted(
                    {
                        node.get("role", "")
                        for node in nodes(window_document(document))
                        if node.get("role")
                    }
                )
            )
        )
        return
    if command == "numeric-static":
        for node in nodes(window_document(document)):
            if node.get("role") != "AXStaticText":
                continue
            text = label_of(node)
            try:
                print(int(text))
                return
            except ValueError:
                continue
        return
    if command == "focused-assert":
        role = args[0]
        label = args[1] if len(args) > 1 and args[1] != "-" else None
        node = focused_node(document)
        if node.get("role") != role:
            raise SystemExit(
                f"focused role is {node.get('role')!r}, expected {role!r}"
            )
        if label is not None and label_of(node) != label:
            raise SystemExit(
                f"focused label is {label_of(node)!r}, expected {label!r}"
            )
        return
    if command == "role-assert":
        role = args[0]
        label = args[1] if len(args) > 1 and args[1] != "-" else None
        if not list(find_nodes(document, role, label)):
            suffix = f" labelled {label!r}" if label is not None else ""
            raise SystemExit(f"no public AX {role}{suffix}")
        return
    if command == "state-assert":
        role, label, key, expected = args[:4]
        matches = list(find_nodes(document, role, label))
        if not matches:
            raise SystemExit(f"no public AX {role} labelled {label!r}")
        actual = matches[0].get(key)
        if str(actual).lower() != expected.lower():
            raise SystemExit(
                f"{role} {label!r} {key}={actual!r}, expected {expected!r}"
            )
        return
    if command == "state-bool-assert":
        role, label, key, expected = args[:4]
        matches = list(find_nodes(document, role, label))
        if not matches:
            raise SystemExit(f"no public AX {role} labelled {label!r}")
        actual = matches[0].get(key)
        want = expected.strip().lower() in {"1", "true", "yes"}
        if boolish(actual) != want:
            raise SystemExit(
                f"{role} {label!r} {key}={actual!r}, expected "
                f"{'true' if want else 'false'}"
            )
        return
    if command == "value-contains":
        role, label, expected = args[:3]
        matches = list(find_nodes(document, role, label))
        if not matches:
            raise SystemExit(f"no public AX {role} labelled {label!r}")
        actual = str(matches[0].get("value", ""))
        if expected not in actual:
            raise SystemExit(
                f"{role} {label!r} value={actual!r}, missing {expected!r}"
            )
        return
    if command == "focused-value-contains":
        expected = args[0]
        actual = str(focused_node(document).get("value", ""))
        if expected not in actual:
            raise SystemExit(
                f"focused value={actual!r}, missing {expected!r}"
            )
        return
    if command == "count-min":
        role, expected = args[:2]
        actual = len(list(find_nodes(document, role)))
        if actual < int(expected):
            raise SystemExit(
                f"public AX {role} count={actual}, expected >= {expected}"
            )
        return
    if command == "focused-frame-assert":
        frame = focused_node(document).get("frame")
        if not isinstance(frame, dict) or frame.get("w", 0) <= 0 or frame.get("h", 0) <= 0:
            raise SystemExit(f"focused frame is not usable: {frame!r}")
        return
    if command == "focused-count":
        print(sum(1 for node in nodes(window_document(document))
                  if node.get("focused")))
        return
    if command == "focused-count-assert":
        expected = int(args[0])
        actual = sum(1 for node in nodes(window_document(document))
                     if node.get("focused"))
        if actual != expected:
            raise SystemExit(
                f"public AX focused node count={actual}, expected {expected}"
            )
        return
    raise SystemExit(f"unknown command: {command}")


if __name__ == "__main__":
    main()
