#!/usr/bin/env python3
"""Inspect a 24/32-bit BMP produced by `sips` from a real window screenshot.

Uses only the Python standard library so the smoke test does not depend on
Pillow.  It reports image size, sampled colors, a content hash, and the visible
primary-button/input-field centers used by the click driver.
"""

import hashlib
import struct
import sys


def load_bmp(path):
    data = open(path, "rb").read()
    if data[:2] != b"BM" or len(data) < 54:
        raise SystemExit(f"{path}: not a BMP")
    offset = struct.unpack_from("<I", data, 10)[0]
    width = struct.unpack_from("<i", data, 18)[0]
    raw_height = struct.unpack_from("<i", data, 22)[0]
    bpp = struct.unpack_from("<H", data, 28)[0]
    compression = struct.unpack_from("<I", data, 30)[0]
    if width <= 0 or raw_height == 0:
        raise SystemExit(f"{path}: invalid dimensions {width}x{raw_height}")
    if bpp not in (24, 32) or compression not in (0, 3):
        raise SystemExit(
            f"{path}: unsupported BMP bpp={bpp} compression={compression}"
        )
    height = abs(raw_height)
    top_down = raw_height < 0
    bytes_per_pixel = bpp // 8
    stride = ((width * bpp + 31) // 32) * 4
    if offset + stride * height > len(data):
        raise SystemExit(f"{path}: truncated BMP")
    return data, offset, width, height, stride, bytes_per_pixel, top_down


def rgb_at(image, x, y):
    data, offset, width, height, stride, bpp, top_down = image
    row = y if top_down else height - 1 - y
    at = offset + row * stride + x * bpp
    blue = data[at]
    green = data[at + 1]
    red = data[at + 2]
    return red, green, blue


def sampled_colors(image):
    _, _, width, height, _, _, _ = image
    step_x = max(1, width // 320)
    step_y = max(1, height // 240)
    seen = set()
    for y in range(0, height, step_y):
        for x in range(0, width, step_x):
            seen.add(rgb_at(image, x, y))
    return len(seen)


def color_components(image, selector):
    _, _, width, height, _, _, _ = image
    parent = []
    bbox = []
    area = []

    def make():
        idx = len(parent)
        parent.append(idx)
        bbox.append([width, height, -1, -1])
        area.append(0)
        return idx

    def find(idx):
        while parent[idx] != idx:
            parent[idx] = parent[parent[idx]]
            idx = parent[idx]
        return idx

    def union(a, b):
        ra = find(a)
        rb = find(b)
        if ra != rb:
            parent[rb] = ra

    previous = []
    for y in range(height):
        current = []
        x = 0
        while x < width:
            if not selector(*rgb_at(image, x, y)):
                x += 1
                continue
            start = x
            while x < width and selector(*rgb_at(image, x, y)):
                x += 1
            end = x
            idx = make()
            area[idx] = end - start
            box = bbox[idx]
            box[0] = min(box[0], start)
            box[1] = min(box[1], y)
            box[2] = max(box[2], end)
            box[3] = max(box[3], y + 1)
            for other, other_start, other_end in previous:
                if other_end > start and other_start < end:
                    union(idx, other)
            current.append((idx, start, end))
        previous = current

    merged = {}
    for idx in range(len(parent)):
        root = find(idx)
        item = merged.setdefault(
            root, {"area": 0, "x0": width, "y0": height, "x1": -1, "y1": -1}
        )
        item["area"] += area[idx]
        box = bbox[idx]
        item["x0"] = min(item["x0"], box[0])
        item["y0"] = min(item["y0"], box[1])
        item["x1"] = max(item["x1"], box[2])
        item["y1"] = max(item["y1"], box[3])
    return list(merged.values())


def count_color(image, target):
    data, offset, width, height, stride, bpp, top_down = image
    red, green, blue = target
    total = 0
    for row in range(height):
        base = offset + row * stride
        for x in range(width):
            at = base + x * bpp
            if data[at + 2] == red and data[at + 1] == green and data[at] == blue:
                total += 1
    return total


def main():
    if len(sys.argv) not in (2, 3):
        raise SystemExit(
            f"usage: {sys.argv[0]} <bmp> [--regions] [--theme-colors]"
        )
    path = sys.argv[1]
    image = load_bmp(path)
    data, _, width, height, _, _, _ = image
    print(f"width={width}")
    print(f"height={height}")
    print(f"colors={sampled_colors(image)}")
    print(f"sha256={hashlib.sha256(data).hexdigest()}")

    if len(sys.argv) == 3 and sys.argv[2] == "--theme-colors":
        # Only valid for headless CoreGraphics snapshots, which are written
        # without a display color profile. Window screenshots go through
        # WindowServer and sips shifts channels, so exact colors do not hold.
        # text_primary matches astryx_dark_tokens().text_primary; pure_black
        # catches text that fell back to CoreText's default black fill.
        print(f"text_primary={count_color(image, (223, 226, 229))}")
        print(f"pure_black={count_color(image, (0, 0, 0))}")
        return

    if len(sys.argv) == 3 and sys.argv[2] == "--regions":
        # WindowServer applies the display color profile when screencapture
        # writes the PNG; sips' BMP conversion shifts the blue channel, so use
        # a hue/shape classifier instead of the exact CoreGraphics color.
        blue_parts = [
            part
            for part in color_components(
                image,
                lambda red, green, blue: blue >= 180
                and blue - red >= 100
                and blue - green >= 60,
            )
            if part["area"] > max(800, width * height // 2000)
            and part["area"]
            / ((part["x1"] - part["x0"]) * (part["y1"] - part["y0"]))
            > 0.5
        ]
        if not blue_parts:
            raise SystemExit("no visible blue primary button found")
        blue = max(blue_parts, key=lambda part: part["area"])
        blue_cx = (blue["x0"] + blue["x1"]) // 2
        blue_cy = (blue["y0"] + blue["y1"]) // 2
        print(
            f"blue={blue_cx},{blue_cy},"
            f"{blue['x0']},{blue['y0']},{blue['x1']},{blue['y1']},"
            f"{blue['area']}"
        )

        white_parts = [
            part
            for part in color_components(
                image, lambda red, green, blue: (red, green, blue) == (255, 255, 255)
            )
            if part["x1"] - part["x0"] > width * 0.35
            and part["y1"] - part["y0"] < height * 0.2
            and part["y0"] > blue["y1"] + 20
        ]
        if not white_parts:
            raise SystemExit("no single-line input field found")
        field = min(white_parts, key=lambda part: part["y0"])
        field_cx = (field["x0"] + field["x1"]) // 2
        field_cy = (field["y0"] + field["y1"]) // 2
        print(
            f"input={field_cx},{field_cy},"
            f"{field['x0']},{field['y0']},{field['x1']},{field['y1']},"
            f"{field['area']}"
        )


if __name__ == "__main__":
    main()
