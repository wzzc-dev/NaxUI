#!/usr/bin/env python3
"""Classify colors inside named crops of a real NaxUI emoji screenshot."""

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
    if x < 0 or y < 0 or x >= width or y >= height:
        raise SystemExit(f"crop pixel outside image: {x},{y}")
    row = y if top_down else height - 1 - y
    at = offset + row * stride + x * bpp
    blue = data[at]
    green = data[at + 1]
    red = data[at + 2]
    return red, green, blue


def classify_crop(image, name, x0, y0, x1, y1):
    if x1 <= x0 or y1 <= y0:
        raise SystemExit(f"{name}: empty crop {x0},{y0},{x1},{y1}")
    counts = {
        "pixels": 0,
        "saturated": 0,
        "yellow": 0,
        "blue": 0,
        "red": 0,
        "green": 0,
    }
    for y in range(y0, y1):
        for x in range(x0, x1):
            red, green, blue = rgb_at(image, x, y)
            high = max(red, green, blue)
            low = min(red, green, blue)
            counts["pixels"] += 1
            if high - low > 35 and high > 80:
                counts["saturated"] += 1
            if (
                red > 140
                and green > 90
                and blue < 120
                and red - blue > 45
                and green - blue > 25
            ):
                counts["yellow"] += 1
            if blue > 90 and blue - red > 35 and blue - green > 15:
                counts["blue"] += 1
            if (
                red > 120
                and green > 80
                and blue < 110
                and red - blue > 30
                and green - blue > 15
            ):
                counts["red"] += 1
            if green > 120 and green - red > 25 and green - blue > 25:
                counts["green"] += 1
    print(
        f"crop={name} pixels={counts['pixels']} "
        f"saturated={counts['saturated']} yellow={counts['yellow']} "
        f"blue={counts['blue']} red={counts['red']} green={counts['green']}"
    )


def parse_crop(value):
    fields = value.split(",")
    if len(fields) != 4:
        raise SystemExit(f"invalid crop {value!r}; expected x0,y0,x1,y1")
    try:
        return tuple(int(field) for field in fields)
    except ValueError as error:
        raise SystemExit(f"invalid crop {value!r}: {error}") from error


def main():
    if len(sys.argv) < 4 or len(sys.argv) % 2 != 0:
        raise SystemExit(
            f"usage: {sys.argv[0]} <bmp> <name> <x0,y0,x1,y1> "
            "[<name> <x0,y0,x1,y1> ...]"
        )
    image = load_bmp(sys.argv[1])
    for index in range(2, len(sys.argv), 2):
        name = sys.argv[index]
        x0, y0, x1, y1 = parse_crop(sys.argv[index + 1])
        classify_crop(image, name, x0, y0, x1, y1)


if __name__ == "__main__":
    main()
