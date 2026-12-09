#!/usr/bin/env python3
"""Exercise native smoke binaries through their in-process test controls."""

import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import subprocess
import time


class Window:
    def __init__(self, process, directory):
        self.process = process
        self.control = directory / "controls.txt"
        self.log = directory / "app.log"
        self.offset = 0

    def send(self, command):
        with self.control.open("a", encoding="utf-8") as controls:
            controls.write(command + "\n")

    def wait(self, pattern):
        until = time.monotonic() + 8
        while time.monotonic() < until:
            content = self.log.read_text(errors="replace")
            match = re.search(pattern, content[self.offset:], re.MULTILINE)
            if match:
                self.offset += match.end()
                return match
            if self.process.poll() is not None:
                break
            time.sleep(0.05)
        raise RuntimeError(f"missing {pattern!r} in {self.log}")

    def a11y(self, label, window=None):
        if window is None:
            self.send(f"a11y {label}")
            pattern = f"^SMOKE a11y label={label} json=(.+)$"
        else:
            self.send(f"a11y-window {window} {label}")
            pattern = f"^SMOKE a11y label={label} window-id={window} json=(.+)$"
        return json.loads(self.wait(pattern).group(1))

    def state(self, label):
        self.send(f"state {label}")
        return self.wait(f"^SMOKE state label={label} (.+)$").group(1)


@contextmanager
def launch(binary, directory):
    directory.mkdir(parents=True, exist_ok=True)
    control = directory / "controls.txt"
    control.write_text("")
    env = dict(os.environ, NAXUI_MACOS_CONTROL_FILE=str(control))
    with (directory / "app.log").open("w") as log, subprocess.Popen(
        [str(binary.resolve())], cwd=directory, env=env, stdout=log, stderr=subprocess.STDOUT
    ) as process:
        window = Window(process, directory)
        try:
            window.wait("^RENDER backend=metal first-frame=1")
            yield window
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    process.kill()


def nodes(tree):
    yield tree
    for branch in tree.get("children", ()):
        yield from nodes(branch)


def find(tree, role, label):
    return next(
        node for node in nodes(tree) if node["role"] == role and node["label"] == label
    )


def center(node):
    assert node["w"] > 0 and node["h"] > 0, node
    return f'{node["x"] + node["w"] // 2} {node["y"] + node["h"] // 2}'


def framehash(state):
    return re.search(r"\bframehash=(\w+)", state).group(1)


def counter(window):
    time.sleep(0.4)
    before = window.state("idle")
    tree = window.a11y("initial")
    window.send("scroll 240 300 -480")
    assert framehash(window.state("scrolled")) != framehash(before)
    window.send("key home")
    assert framehash(window.state("top")) == framehash(before)
    window.send("click " + center(find(tree, "button", "+1")))
    after = window.a11y("clicked")
    find(after, "text", "13")
    window.send("a11y-native clicked")
    window.wait(r"^SMOKE a11y-native label=clicked .+root-role=AXGroup")
    window.send("click " + center(find(after, "textbox", "你的名字")))
    window.send("ime-mark にほん")
    window.wait(r"^SMOKE ime-state event=mark active=1 text=にほん")
    window.send("ime-commit 日本")
    window.wait(r"^SMOKE ime-state event=commit .+ committed=日本")
    window.send("type-exact Nax")
    text = find(window.a11y("typed"), "textbox", "你的名字")
    assert text["value"] == "日本Nax", text
    window.send("resize 620 420")
    assert "content=620x420" in window.state("resized")
    window.send("close")
    assert window.process.wait(timeout=8) == 0


def multiwindow(window):
    window.send("window-count")
    window.wait(r"^SMOKE window-count=2$")
    b = window.a11y("before", 1)
    window.send("close-window 0")
    window.send("window-count")
    window.wait(r"^SMOKE window-count=1$")
    window.send("click-window 1 " + center(find(b, "button", "B increment")))
    after = window.a11y("clicked", 1)
    assert any("count=11 " in node["label"] for node in nodes(after)), after
    window.send("close-window 1")
    assert window.process.wait(timeout=8) == 0


def tooltip(window):
    tree = window.a11y("initial")
    window.send("move " + center(find(tree, "button", "Hover for tooltip")))
    window.wait(r"\[NaxUI\] tooltip event=show")
    window.send("scroll 100 200 -40")
    window.wait(r"\[NaxUI\] tooltip event=hide")


def overlays(window):
    tree = window.a11y("initial")
    window.send("click " + center(find(tree, "button", "Open dialog")))
    opened = window.a11y("opened")
    assert find(opened, "dialog", "Overlay lab dialog")["expanded"]
    window.send("key escape")
    closed = window.a11y("closed")
    assert not any(
        node["role"] == "dialog" and node["label"] == "Overlay lab dialog"
        for node in nodes(closed)
    ), closed
    assert find(closed, "button", "Open dialog")["focused"]
    window.send("click " + center(find(closed, "button", "Show toast")))
    find(window.a11y("toast"), "status", "Draft saved")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--counter", required=True, type=Path)
    parser.add_argument("--multiwindow", required=True, type=Path)
    parser.add_argument("--tooltip", required=True, type=Path)
    parser.add_argument("--overlays", required=True, type=Path)
    args = parser.parse_args()
    failed = False
    for check in (counter, multiwindow, tooltip, overlays):
        name = check.__name__
        try:
            with launch(getattr(args, name), args.output.resolve() / name) as window:
                check(window)
        except (RuntimeError, StopIteration, AssertionError, subprocess.TimeoutExpired) as error:
            failed = True
            print(f"FAIL {name}: {error}", flush=True)
        else:
            print(f"PASS {name}", flush=True)
    raise SystemExit(int(failed))


if __name__ == "__main__":
    main()
