"""Write a small multi-size .ico (16, 32, 48, 256 px) for the WSL shortcut: a blue box with a
light lid. Standard library only. Usage: python3 -I make-icon.py <out.ico>"""
import struct
import sys
import zlib


def pixel(x, y, n):
    """RGBA of pixel (x, y) in an n x n icon (y = 0 is the top row)."""
    u, v = (x + 0.5) / n, (y + 0.5) / n
    m = 0.08
    if not (m <= u <= 1 - m and m <= v <= 1 - m):
        return (0, 0, 0, 0)
    if v < 0.36:  # lid
        return (0xE8, 0xF1, 0xFA, 255) if abs(u - 0.5) > 0.06 else (0x2B, 0x6C, 0xB0, 255)
    if 0.36 <= v < 0.42:
        return (0x1B, 0x4F, 0x86, 255)
    # body with a ">_" prompt
    if abs(v - 0.62) < 0.13 and abs(u - (0.24 + 0.13 - abs(v - 0.62))) < 0.05:
        return (255, 255, 255, 255)
    if 0.46 < u < 0.70 and 0.74 < v < 0.80:
        return (255, 255, 255, 255)
    return (0x2B, 0x6C, 0xB0, 255)


def png(n):
    raw = b""
    for y in range(n):
        raw += b"\x00" + b"".join(bytes(pixel(x, y, n)) for x in range(n))

    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", n, n, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def main(out):
    sizes = [16, 32, 48, 256]
    images = [png(n) for n in sizes]
    header = struct.pack("<HHH", 0, 1, len(sizes))
    offset = 6 + 16 * len(sizes)
    entries = b""
    for n, img in zip(sizes, images):
        entries += struct.pack("<BBBBHHII", n % 256, n % 256, 0, 0, 1, 32, len(img), offset)
        offset += len(img)
    with open(out, "wb") as f:
        f.write(header + entries + b"".join(images))


if __name__ == "__main__":
    main(sys.argv[1])
