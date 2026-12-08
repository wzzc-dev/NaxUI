#!/usr/bin/env python3
"""Summarize focused nodes and state text in an _NAXUI_A11Y JSON snapshot."""

import argparse
import json


def walk(node):
    yield node
    for child in node.get("children", []):
        yield from walk(child)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("json_file")
    parser.add_argument("expected_focused", nargs="?")
    args = parser.parse_args()

    with open(args.json_file, encoding="utf-8") as handle:
        root = json.load(handle)
    focused = [node for node in walk(root) if node.get("focused")]
    names = [node.get("label", "") for node in focused]
    print("a11y-json: focused_count=%d names=%r" % (len(focused), names))
    for node in focused:
        print(
            "a11y-json: focused role=%r value=%r flags=checked:%s selected:%s expanded:%s"
            % (
                node.get("role", ""),
                node.get("value", ""),
                node.get("checked"),
                node.get("selected"),
                node.get("expanded"),
            )
        )
    for node in walk(root):
        label = str(node.get("label", ""))
        if node.get("role") == "status" and label.startswith("state "):
            print("a11y-json: status=%r" % label)
            break
    if args.expected_focused is not None and names != [args.expected_focused]:
        raise SystemExit(
            "a11y-json: expected focused node %r, found %r"
            % (args.expected_focused, names)
        )


if __name__ == "__main__":
    main()
