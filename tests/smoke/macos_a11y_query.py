#!/usr/bin/env python3
"""Query the live NSAccessibility JSON emitted by a NaxUI macOS smoke run."""

import json
import sys


def nodes(value):
    yield value
    for child in value.get("children", []):
        yield from nodes(child)


def main():
    if len(sys.argv) < 2:
        raise SystemExit(
            f"usage: {sys.argv[0]} <bounds|path|field|value|node-field|attr|focused> "
            "<role|node-path|state-key> [label|key] [key]"
        )
    document = json.load(sys.stdin)
    command = sys.argv[1]

    if command == "bounds":
        role = sys.argv[2]
        label = sys.argv[3]
        for node in nodes(document):
            if node.get("role") == role and node.get("label") == label:
                print(
                    node.get("x", 0),
                    node.get("y", 0),
                    node.get("w", 0),
                    node.get("h", 0),
                )
                return
        raise SystemExit(f"no {role} node labelled {label!r}")

    if command == "path":
        path = sys.argv[2]
        for node in nodes(document):
            if node.get("path") == path:
                print(
                    node.get("x", 0),
                    node.get("y", 0),
                    node.get("w", 0),
                    node.get("h", 0),
                )
                return
        raise SystemExit(f"no node at path {path!r}")

    if command == "field":
        key = sys.argv[2]
        for node in nodes(document):
            label = node.get("label", "")
            if not label.startswith("state "):
                continue
            for token in label.split()[1:]:
                name, separator, value = token.partition("=")
                if separator and name == key:
                    print(value)
                    return
        raise SystemExit(f"no state field {key!r}")

    if command == "value":
        role = sys.argv[2]
        label = sys.argv[3]
        for node in nodes(document):
            if node.get("role") == role and node.get("label") == label:
                print(node.get("value", ""))
                return
        raise SystemExit(f"no {role} node labelled {label!r}")

    if command == "node-field":
        role = sys.argv[2]
        label = sys.argv[3]
        key = sys.argv[4]
        for node in nodes(document):
            if node.get("role") == role and node.get("label") == label:
                print(node.get(key, ""))
                return
        raise SystemExit(f"no {role} node labelled {label!r}")

    if command == "attr":
        if len(sys.argv) < 4:
            raise SystemExit("attr requires <label> <key>")
        label = sys.argv[2]
        key = sys.argv[3]
        for node in nodes(document):
            if node.get("label") != label:
                continue
            value = node.get(key)
            if isinstance(value, bool):
                print("true" if value else "false")
            elif value is None:
                raise SystemExit(f"node {label!r} has no attribute {key!r}")
            else:
                print(value)
            return
        raise SystemExit(f"no node labelled {label!r}")

    if command == "focused":
        for node in nodes(document):
            if node.get("focused"):
                print(node.get("path", ""))
                return
        print("")
        return

    raise SystemExit(f"unknown command {command!r}")


if __name__ == "__main__":
    main()
