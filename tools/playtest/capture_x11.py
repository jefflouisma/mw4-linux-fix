"""Emit a full-resolution PPM of the active streamed X11 window to stdout."""

import ctypes as c
import os
import re
import subprocess
import sys


class XImage(c.Structure):
    _fields_ = [
        ("width", c.c_int), ("height", c.c_int), ("xoffset", c.c_int),
        ("format", c.c_int), ("data", c.c_void_p), ("byte_order", c.c_int),
        ("bitmap_unit", c.c_int), ("bitmap_bit_order", c.c_int), ("bitmap_pad", c.c_int),
        ("depth", c.c_int), ("bytes_per_line", c.c_int), ("bits_per_pixel", c.c_int),
        ("red_mask", c.c_ulong), ("green_mask", c.c_ulong), ("blue_mask", c.c_ulong),
    ]


x11 = c.CDLL("libX11.so.6")
x11.XOpenDisplay.argtypes = [c.c_char_p]
x11.XOpenDisplay.restype = c.c_void_p
x11.XGetImage.argtypes = [
    c.c_void_p, c.c_ulong, c.c_int, c.c_int, c.c_uint, c.c_uint, c.c_ulong, c.c_int
]
x11.XGetImage.restype = c.POINTER(XImage)
x11.XDestroyImage.argtypes = [c.POINTER(XImage)]

if len(sys.argv) > 2:
    raise SystemExit(f"usage: {os.path.basename(sys.argv[0])} [DISPLAY]")
display_name = sys.argv[1] if len(sys.argv) == 2 else os.environ.get("DISPLAY", ":0")
active = subprocess.check_output(
    ["xprop", "-display", display_name, "-root", "_NET_ACTIVE_WINDOW"], text=True, timeout=5
)
match = re.search(r"0x[\da-f]+", active)
if not match or match.group(0) == "0x0":
    raise SystemExit("no active X11 window")
window = int(match.group(0), 16)
info = subprocess.check_output(
    ["xwininfo", "-display", display_name, "-id", hex(window)], text=True, timeout=5
)
width, height = [int(re.search(rf"{name}:\s+(\d+)", info)[1]) for name in ("Width", "Height")]
display = x11.XOpenDisplay(display_name.encode())
if not display:
    raise SystemExit("could not open X11 display")
image = x11.XGetImage(display, window, 0, 0, width, height, c.c_ulong(-1).value, 2)
if not image:
    raise SystemExit("could not capture active X11 window")
fmt = image.contents
if [fmt.red_mask, fmt.green_mask, fmt.blue_mask, fmt.bits_per_pixel, fmt.byte_order] != [
    0xFF0000, 0xFF00, 0xFF, 32, 0
]:
    raise SystemExit("unsupported X11 pixel format")
print(f"source_size={fmt.width}x{fmt.height}", file=sys.stderr)
raw = c.string_at(fmt.data, fmt.bytes_per_line * fmt.height)
rgb = bytearray(fmt.width * fmt.height * 3)
for out_y in range(fmt.height):
    row = raw[out_y * fmt.bytes_per_line : out_y * fmt.bytes_per_line + fmt.width * 4]
    start = out_y * fmt.width * 3
    target = memoryview(rgb)[start : start + fmt.width * 3]
    target[0::3] = row[2::4]
    target[1::3] = row[1::4]
    target[2::3] = row[0::4]
sys.stdout.buffer.write(f"P6\n{fmt.width} {fmt.height}\n255\n".encode())
sys.stdout.buffer.write(rgb)
x11.XDestroyImage(image)
