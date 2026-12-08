#!/usr/bin/env python3
"""Sample and diff macOS scrollbar pixels without third-party packages."""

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
    stride = ((width * bpp + 31) // 32) * 4
    return data, offset, width, height, stride, bpp, top_down


def rgb_at(image, x, y):
    data, offset, width, height, stride, bpp, top_down = image
    if x < 0 or y < 0 or x >= width or y >= height:
        raise SystemExit(f"pixel outside image: {x},{y}")
    row = y if top_down else height - 1 - y
    at = offset + row * stride + x * (bpp // 8)
    blue = data[at]
    green = data[at + 1]
    red = data[at + 2]
    return red, green, blue


def main():
    if len(sys.argv) < 2:
        raise SystemExit(
            f"usage: {sys.argv[0]} <sample|colors|diff|diff-region> ..."
        )
    command = sys.argv[1]
    if command == "sample":
        if len(sys.argv) != 5:
            raise SystemExit(f"usage: {sys.argv[0]} sample <bmp> <x> <y>")
        image = load_bmp(sys.argv[2])
        red, green, blue = rgb_at(image, int(sys.argv[3]), int(sys.argv[4]))
        print(f"{red},{green},{blue}")
        return
    if command == "colors":
        if len(sys.argv) != 7:
            raise SystemExit(
                f"usage: {sys.argv[0]} colors <bmp> <x> <y> <w> <h>"
            )
        image = load_bmp(sys.argv[2])
        x0 = int(sys.argv[3])
        y0 = int(sys.argv[4])
        width = int(sys.argv[5])
        height = int(sys.argv[6])
        seen = set()
        for y in range(y0, y0 + height):
            for x in range(x0, x0 + width):
                seen.add(rgb_at(image, x, y))
        print(len(seen))
        return
    if command == "diff":
        if len(sys.argv) != 4:
            raise SystemExit(f"usage: {sys.argv[0]} diff <bmp-a> <bmp-b>")
        first = load_bmp(sys.argv[2])
        second = load_bmp(sys.argv[3])
        if first[2:4] != second[2:4]:
            raise SystemExit("images have different dimensions")
        width = first[2]
        height = first[3]
        x0 = width
        y0 = height
        x1 = -1
        y1 = -1
        count = 0
        for y in range(height):
            for x in range(width):
                if rgb_at(first, x, y) != rgb_at(second, x, y):
                    count += 1
                    x0 = min(x0, x)
                    y0 = min(y0, y)
                    x1 = max(x1, x)
                    y1 = max(y1, y)
        print(f"{x0} {y0} {x1} {y1} {count}")
        return
    if command == "diff-region":
        if len(sys.argv) != 8:
            raise SystemExit(
                f"usage: {sys.argv[0]} diff-region <bmp-a> <bmp-b> <x> <y> <w> <h>"
            )
        first = load_bmp(sys.argv[2])
        second = load_bmp(sys.argv[3])
        if first[2:4] != second[2:4]:
            raise SystemExit("images have different dimensions")
        width = first[2]
        height = first[3]
        x0 = int(sys.argv[4])
        y0 = int(sys.argv[5])
        region_w = int(sys.argv[6])
        region_h = int(sys.argv[7])
        x1 = x0 + region_w
        y1 = y0 + region_h
        if x0 < 0 or y0 < 0 or x1 > width or y1 > height:
            raise SystemExit(
                f"region outside image: {x0},{y0} {region_w}x{region_h}"
            )
        count = 0
        for y in range(y0, y1):
            for x in range(x0, x1):
                if rgb_at(first, x, y) != rgb_at(second, x, y):
                    count += 1
        print(count)
        return
    raise SystemExit(f"unknown command {command!r}")


if __name__ == "__main__":
    main()
