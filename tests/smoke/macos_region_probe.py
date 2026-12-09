#!/usr/bin/env python3
"""Probe pixels in a BMP crop produced by sips during macOS smoke tests."""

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
    if x < 0 or x >= width or y < 0 or y >= height:
        raise SystemExit(f"pixel {x},{y} outside {width}x{height}")
    row = y if top_down else height - 1 - y
    at = offset + row * stride + x * bpp
    blue = data[at]
    green = data[at + 1]
    red = data[at + 2]
    return red, green, blue


def ink_bounds(image):
    _, _, width, height, _, _, _ = image
    x0 = width
    y0 = height
    x1 = -1
    y1 = -1
    count = 0
    for y in range(height):
        for x in range(width):
            red, green, blue = rgb_at(image, x, y)
            if red + green + blue >= 450:
                continue
            count += 1
            x0 = min(x0, x)
            y0 = min(y0, y)
            x1 = max(x1, x + 1)
            y1 = max(y1, y + 1)
    if count == 0:
        print(f"{width} {height} {width} {height} 0")
        return
    print(f"{x0} {y0} {x1} {y1} {count}")


def main():
    if len(sys.argv) < 3:
        raise SystemExit(
            f"usage: {sys.argv[0]} <bmp> <ink|rgb> [x y]"
        )
    image = load_bmp(sys.argv[1])
    command = sys.argv[2]
    if command == "ink":
        ink_bounds(image)
        return
    if command == "rgb" and len(sys.argv) == 5:
        red, green, blue = rgb_at(image, int(sys.argv[3]), int(sys.argv[4]))
        print(f"{red} {green} {blue}")
        return
    raise SystemExit(f"unknown command {command!r}")


if __name__ == "__main__":
    main()
