#!/usr/bin/env python3
"""Draw the 步行导航 app icon: a white cane whose tip sends out sensing waves.

Run: python3 make_app_icon.py   (needs Pillow)
"""
import math
from pathlib import Path
from PIL import Image, ImageDraw

S = 4  # supersampling factor
N = 1024 * S
OUT = Path(__file__).parent / "NavigationCompanion/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"


def p(x, y):
    return (x * S, y * S)


def gradient(top, bottom):
    """Diagonal gradient, lighter in the top-left corner."""
    small = Image.new("RGB", (256, 256))
    px = small.load()
    for y in range(256):
        for x in range(256):
            t = (x + y) / 510
            px[x, y] = tuple(round(a + (b - a) * t) for a, b in zip(top, bottom))
    return small.resize((N, N), Image.BICUBIC)


def capsule(draw, a, b, width, fill):
    draw.line([p(*a), p(*b)], fill=fill, width=width * S)
    for x, y in (a, b):
        r = width / 2
        draw.ellipse([p(x - r, y - r), p(x + r, y + r)], fill=fill)


def band(draw, a, b, width, fill):
    """A flat-ended stripe across the cane."""
    draw.line([p(*a), p(*b)], fill=fill, width=width * S)


def wave(image, centre, radius, start, end, width, colour, alpha):
    layer = Image.new("RGBA", image.size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer)
    cx, cy = centre
    fill = colour + (alpha,)
    outer = radius + width / 2
    draw.arc([p(cx - outer, cy - outer), p(cx + outer, cy + outer)], start, end, fill=fill, width=width * S)
    for angle in (start, end):
        x = cx + radius * math.cos(math.radians(angle))
        y = cy + radius * math.sin(math.radians(angle))
        draw.ellipse([p(x - width / 2, y - width / 2), p(x + width / 2, y + width / 2)], fill=fill)
    image.alpha_composite(layer)


def lerp(a, b, t):
    return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)


def main():
    image = gradient((33, 138, 163), (17, 38, 58)).convert("RGBA")
    handle, tip = (250, 184), (418, 770)
    for radius, alpha in ((150, 255), (262, 190), (374, 120)):
        wave(image, tip, radius, 292, 12, 46, (150, 226, 240), alpha)
    draw = ImageDraw.Draw(image)
    capsule(draw, handle, tip, 66, (255, 255, 255, 255))
    band(draw, lerp(handle, tip, 0.68), lerp(handle, tip, 0.86), 66, (226, 68, 60, 255))
    capsule(draw, handle, handle, 66, (22, 44, 62, 255))
    band(draw, handle, lerp(handle, tip, 0.22), 66, (22, 44, 62, 255))
    OUT.parent.mkdir(parents=True, exist_ok=True)
    image.convert("RGB").resize((1024, 1024), Image.LANCZOS).save(OUT)
    print(OUT)


if __name__ == "__main__":
    main()
