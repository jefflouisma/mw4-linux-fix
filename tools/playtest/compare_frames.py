#!/usr/bin/env python3
"""Require a visible, changing full-resolution picture after scripted input."""

from pathlib import Path
import sys


def ppm(path: Path) -> tuple[int, int, bytes]:
    with path.open("rb") as source:
        if source.readline().strip() != b"P6":
            raise ValueError(f"{path} is not a binary PPM")
        dimensions = source.readline().split()
        if len(dimensions) != 2 or source.readline().strip() != b"255":
            raise ValueError(f"{path} has an unsupported PPM header")
        width, height = map(int, dimensions)
        pixels = source.read()
    if len(pixels) != width * height * 3:
        raise ValueError(f"{path} is truncated")
    return width, height, pixels


def main() -> None:
    if len(sys.argv) != 3:
        raise SystemExit(f"usage: {Path(sys.argv[0]).name} BEFORE.ppm AFTER.ppm")
    before = ppm(Path(sys.argv[1]))
    after = ppm(Path(sys.argv[2]))
    if before[:2] != after[:2]:
        raise SystemExit("captured frame dimensions changed")
    first, second = before[2], after[2]
    pixels = len(first) // 3
    pixel_stride = max(1, pixels // 1_000_000)
    indexes = range(0, pixels, pixel_stride)
    samples = 0
    changed = 0
    brightness = 0
    for pixel in indexes:
        index = pixel * 3
        samples += 1
        brightness += sum(second[index : index + 3]) / 3
        if max(abs(first[index + channel] - second[index + channel]) for channel in range(3)) > 12:
            changed += 1
    fraction = changed / samples
    mean = brightness / samples
    print(f"frame_change={fraction:.4f} mean_channel={mean:.2f}")
    if mean < 2:
        raise SystemExit("post-input frame is effectively black")
    if fraction < 0.01:
        raise SystemExit("post-input frame did not visibly change")


if __name__ == "__main__":
    main()
