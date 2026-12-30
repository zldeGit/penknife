#!/usr/bin/env python3
"""画应用图标 res/Toolbox.ico。只用 Python 自带的库，改了图案后重新运行一次即可。"""
import math, os, struct, zlib

def rounded(x, y, cx, cy, hw, hh, r):
    dx, dy = abs(x - cx) - hw + r, abs(y - cy) - hh + r
    return math.hypot(max(dx, 0), max(dy, 0)) + min(max(dx, dy), 0) - r

def color(x, y, small):
    """x、y 在 0～1 之间。返回 (红, 绿, 蓝, 不透明度)。"""
    if rounded(x, y, .5, .5, .47, .47, .21) > 0: return (0, 0, 0, 0)
    t = (x + y) / 2
    back = (0x3B + (0x0A - 0x3B) * t, 0x9C + (0x56 - 0x9C) * t, 0xF5 + (0xC8 - 0xF5) * t, 1)
    white = (255, 255, 255, 1)
    stroke = .075 if small else .06
    body = rounded(x, y, .5, .58, .31, .2, .06)
    handle = abs(rounded(x, y, .5, .36, .13, .1, .05)) - stroke / 2
    if body <= 0:
        gap = .035 if small else .025
        if abs(y - .56) < gap and rounded(x, y, .5, .56, .075, .07, .02) > 0: return back
        if rounded(x, y, .5, .56, .04, .035, .01) <= 0 and not small: return back
        return white
    if handle <= 0 and y < .42: return white
    return back

def png(size):
    n = 4 if size > 64 else 8
    rows = bytearray()
    for py in range(size):
        rows.append(0)
        for px in range(size):
            r = g = b = a = 0
            for sy in range(n):
                for sx in range(n):
                    c = color((px + (sx + .5) / n) / size, (py + (sy + .5) / n) / size, size <= 24)
                    r += c[0] * c[3]; g += c[1] * c[3]; b += c[2] * c[3]; a += c[3]
            rows += bytes((round(r / a), round(g / a), round(b / a), round(a * 255 / n / n))) if a else b'\0\0\0\0'
    def chunk(k, d): return struct.pack('>I', len(d)) + k + d + struct.pack('>I', zlib.crc32(k + d))
    return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', size, size, 8, 6, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(bytes(rows), 9)) + chunk(b'IEND', b'')

sizes = [16, 20, 24, 32, 40, 48, 64, 128, 256]
images = [png(s) for s in sizes]
offset = 6 + 16 * len(sizes)
head = struct.pack('<HHH', 0, 1, len(sizes))
for s, d in zip(sizes, images):
    head += struct.pack('<BBBBHHII', s % 256, s % 256, 0, 0, 1, 32, len(d), offset); offset += len(d)
root = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
with open(os.path.join(root, 'res', 'Toolbox.ico'), 'wb') as f: f.write(head + b''.join(images))
os.makedirs(os.path.join(root, 'build'), exist_ok=True)
with open(os.path.join(root, 'build', 'icon-256.png'), 'wb') as f: f.write(images[-1])
with open(os.path.join(root, 'build', 'icon-32.png'), 'wb') as f: f.write(images[3])
