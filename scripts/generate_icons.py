#!/usr/bin/env python3
"""Generate the IGDL app icon set (same design as the Flutter
version: black, red glow, glass rounded square, red download
arrow, white tray). Requires Pillow."""
import json
import os

from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "IGDL", "Assets.xcassets", "AppIcon.appiconset")


def make_icon(size=1024):
    img = Image.new("RGB", (size, size), (11, 11, 13))
    glow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    s = size / 1024
    gd.ellipse([-200 * s, 520 * s, 1224 * s, 1400 * s], fill=(255, 30, 60, 90))
    img = Image.alpha_composite(
        img.convert("RGBA"), glow.filter(ImageFilter.GaussianBlur(120 * s)))
    d = ImageDraw.Draw(img, "RGBA")
    d.rounded_rectangle([212 * s, 212 * s, 812 * s, 812 * s], radius=190 * s,
                        fill=(255, 255, 255, 18), outline=(255, 255, 255, 70),
                        width=max(1, int(4 * s)))
    d.rounded_rectangle([212 * s, 212 * s, 812 * s, 520 * s], radius=190 * s,
                        fill=(255, 255, 255, 14))
    cx = 512 * s
    d.rounded_rectangle([cx - 52 * s, 330 * s, cx + 52 * s, 590 * s],
                        radius=40 * s, fill=(255, 30, 60, 255))
    d.polygon([(cx - 150 * s, 520 * s), (cx + 150 * s, 520 * s), (cx, 700 * s)],
              fill=(255, 30, 60, 255))
    d.rounded_rectangle([332 * s, 740 * s, 692 * s, 788 * s], radius=24 * s,
                        fill=(255, 255, 255, 235))
    return img.convert("RGB")


SIZES = [
    ("20x20", "2x", 40), ("20x20", "3x", 60),
    ("29x29", "2x", 58), ("29x29", "3x", 87),
    ("40x40", "2x", 80), ("40x40", "3x", 120),
    ("60x60", "2x", 120), ("60x60", "3x", 180),
    ("1024x1024", "1x", 1024),
]


def main():
    os.makedirs(OUT, exist_ok=True)
    icon = make_icon()
    images = []
    for size, scale, px in SIZES:
        idiom = "ios-marketing" if px == 1024 else "iphone"
        name = f"Icon-{size}@{scale}.png"
        icon.resize((px, px), Image.LANCZOS).save(os.path.join(OUT, name))
        images.append({"filename": name, "idiom": idiom,
                       "scale": scale, "size": size})
    contents = {"images": images,
                "info": {"author": "xcode", "version": 1}}
    with open(os.path.join(OUT, "Contents.json"), "w") as f:
        json.dump(contents, f, indent=2)
    root_contents = {"info": {"author": "xcode", "version": 1}}
    with open(os.path.join(ROOT, "IGDL", "Assets.xcassets",
                           "Contents.json"), "w") as f:
        json.dump(root_contents, f, indent=2)
    print("icons generated")


if __name__ == "__main__":
    main()
