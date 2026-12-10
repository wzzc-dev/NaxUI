#!/usr/bin/env python3
"""Compare two PNG files pixel by pixel and print one JSON line.

Exit status:
  0  a comparison was produced
  3  Pillow is not installed (caller falls back to a byte comparison)
  4  an image could not be decoded
"""

import json
import sys


def main(argv):
    if len(argv) != 3:
        print(json.dumps({"status": "usage"}))
        return 0

    try:
        from PIL import Image
    except Exception:
        return 3

    try:
        left = Image.open(argv[1]).convert("RGB")
        right = Image.open(argv[2]).convert("RGB")
    except Exception:
        return 4

    if left.size != right.size:
        print(
            json.dumps(
                {
                    "status": "size-mismatch",
                    "leftWidth": left.size[0],
                    "leftHeight": left.size[1],
                    "rightWidth": right.size[0],
                    "rightHeight": right.size[1],
                }
            )
        )
        return 0

    left_data = left.tobytes()
    right_data = right.tobytes()
    diff = 0
    for offset in range(0, len(left_data), 3):
        if left_data[offset : offset + 3] != right_data[offset : offset + 3]:
            diff += 1
    print(
        json.dumps(
            {
                "status": "ok",
                "diffPixels": diff,
                "totalPixels": left.size[0] * left.size[1],
                "width": left.size[0],
                "height": left.size[1],
            }
        )
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
