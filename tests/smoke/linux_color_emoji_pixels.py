#!/usr/bin/env python3
"""Read an X11 PNG capture and count saturated and yellow emoji pixels."""

import struct
import sys
import zlib
from collections import deque


def paeth(a, b, c):
    p = a + b - c
    pa = abs(p - a)
    pb = abs(p - b)
    pc = abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    if pb <= pc:
        return b
    return c


def load_png(path):
    data = open(path, "rb").read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise SystemExit(f"{path}: not a PNG")
    pos = 8
    width = height = bit_depth = color_type = interlace = None
    compressed = bytearray()
    while pos + 12 <= len(data):
        length = struct.unpack_from(">I", data, pos)[0]
        chunk_type = data[pos + 4:pos + 8]
        chunk = data[pos + 8:pos + 8 + length]
        if len(chunk) != length:
            raise SystemExit(f"{path}: truncated {chunk_type!r} chunk")
        if chunk_type == b"IHDR":
            width, height, bit_depth, color_type, _, _, interlace = (
                struct.unpack_from(">IIBBBBB", chunk)
            )
        elif chunk_type == b"IDAT":
            compressed.extend(chunk)
        elif chunk_type == b"IEND":
            break
        pos += 12 + length
    if width is None or height is None or not compressed:
        raise SystemExit(f"{path}: missing IHDR/IDAT")
    if width <= 0 or height <= 0:
        raise SystemExit(f"{path}: invalid dimensions {width}x{height}")
    if bit_depth != 8 or color_type not in (2, 6) or interlace != 0:
        raise SystemExit(
            f"{path}: unsupported PNG bit_depth={bit_depth} "
            f"color_type={color_type} interlace={interlace}"
        )
    channels = 3 if color_type == 2 else 4
    raw = zlib.decompress(bytes(compressed))
    stride = width * channels
    rows = []
    previous = bytearray(stride)
    offset = 0
    for y in range(height):
        filter_type = raw[offset]
        offset += 1
        current = bytearray(raw[offset:offset + stride])
        if len(current) != stride:
            raise SystemExit(f"{path}: truncated row {y}")
        offset += stride
        for x in range(stride):
            left = current[x - channels] if x >= channels else 0
            above = previous[x]
            upper_left = previous[x - channels] if x >= channels else 0
            if filter_type == 1:
                current[x] = (current[x] + left) & 0xff
            elif filter_type == 2:
                current[x] = (current[x] + above) & 0xff
            elif filter_type == 3:
                current[x] = (current[x] + ((left + above) // 2)) & 0xff
            elif filter_type == 4:
                current[x] = (current[x] + paeth(left, above, upper_left)) & 0xff
            elif filter_type != 0:
                raise SystemExit(f"{path}: unsupported PNG filter {filter_type}")
        rows.append(current)
        previous = current
    return width, height, channels, rows


def is_yellow(red, green, blue):
    return (
        red > 140
        and green > 90
        and blue < 120
        and red - blue > 45
        and green - blue > 25
    )


def main():
    if len(sys.argv) != 2:
        raise SystemExit(f"usage: {sys.argv[0]} <capture.png>")
    path = sys.argv[1]
    width, height, channels, rows = load_png(path)
    saturated = 0
    yellow = 0
    mask = bytearray(width * height)
    for y, row in enumerate(rows):
        for x in range(width):
            offset = x * channels
            red = row[offset]
            green = row[offset + 1]
            blue = row[offset + 2]
            high = max(red, green, blue)
            low = min(red, green, blue)
            if high > 80 and high - low > 35:
                saturated += 1
            if is_yellow(red, green, blue):
                yellow += 1
                mask[y * width + x] = 1

    seen = bytearray(width * height)
    components = []
    for start, value in enumerate(mask):
        if not value or seen[start]:
            continue
        queue = deque([start])
        seen[start] = 1
        count = 0
        x0 = width
        y0 = height
        x1 = y1 = -1
        while queue:
            index = queue.popleft()
            count += 1
            y, x = divmod(index, width)
            x0 = min(x0, x)
            y0 = min(y0, y)
            x1 = max(x1, x)
            y1 = max(y1, y)
            for dy in (-1, 0, 1):
                for dx in (-1, 0, 1):
                    if dx == 0 and dy == 0:
                        continue
                    nx = x + dx
                    ny = y + dy
                    if nx < 0 or ny < 0 or nx >= width or ny >= height:
                        continue
                    neighbor = ny * width + nx
                    if mask[neighbor] and not seen[neighbor]:
                        seen[neighbor] = 1
                        queue.append(neighbor)
        components.append((count, x0, y0, x1, y1))
    components.sort(reverse=True)

    large = [component for component in components if component[0] >= 100]
    largest = components[0][0] if components else 0
    if large:
        bbox = f"{large[0][1]},{large[0][2]},{large[0][3]},{large[0][4]}"
    else:
        bbox = "none"
    print(
        f"png={path} width={width} height={height} "
        f"saturated={saturated} yellow={yellow} "
        f"yellow_components={len(components)} "
        f"yellow_large={len(large)} largest_yellow={largest} "
        f"largest_yellow_bbox={bbox}"
    )


if __name__ == "__main__":
    main()
