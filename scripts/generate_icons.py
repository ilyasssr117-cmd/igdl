#!/usr/bin/env python3
"""Generate every PNG icon/launch image from code.

The repository is pushed as text only, so CI runs this before
building. Locally the generated PNGs are already in the tree.
Requires Pillow (pip install pillow).
"""
import os

from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def make_icon(size=1024):
    img = Image.new("RGB", (size, size), (11, 11, 13))
    glow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    s = size / 1024
    gd.ellipse([-200 * s, 520 * s, 1224 * s, 1400 * s], fill=(255, 30, 60, 90))
    img = Image.alpha_composite(
        img.convert("RGBA"), glow.filter(ImageFilter.GaussianBlur(120 * s))
    )
    d = ImageDraw.Draw(img, "RGBA")
    d.rounded_rectangle(
        [212 * s, 212 * s, 812 * s, 812 * s],
        radius=190 * s,
        fill=(255, 255, 255, 18),
        outline=(255, 255, 255, 70),
        width=max(1, int(4 * s)),
    )
    d.rounded_rectangle(
        [212 * s, 212 * s, 812 * s, 520 * s],
        radius=190 * s,
        fill=(255, 255, 255, 14),
    )
    cx = 512 * s
    d.rounded_rectangle(
        [cx - 52 * s, 330 * s, cx + 52 * s, 590 * s],
        radius=40 * s,
        fill=(255, 30, 60, 255),
    )
    d.polygon(
        [(cx - 150 * s, 520 * s), (cx + 150 * s, 520 * s), (cx, 700 * s)],
        fill=(255, 30, 60, 255),
    )
    d.rounded_rectangle(
        [332 * s, 740 * s, 692 * s, 788 * s],
        radius=24 * s,
        fill=(255, 255, 255, 235),
    )
    return img.convert("RGB")


def save(img, rel, size):
    path = os.path.join(ROOT, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.resize((size, size), Image.LANCZOS).save(path)


def main():
    icon = make_icon()
    save(icon, "assets/icon/igdl_icon.png", 1024)
    ios = "ios/Runner/Assets.xcassets/AppIcon.appiconset"
    for name, size in [
        ("Icon-App-20x20@1x.png", 20),
        ("Icon-App-20x20@2x.png", 40),
        ("Icon-App-20x20@3x.png", 60),
        ("Icon-App-29x29@1x.png", 29),
        ("Icon-App-29x29@2x.png", 58),
        ("Icon-App-29x29@3x.png", 87),
        ("Icon-App-40x40@1x.png", 40),
        ("Icon-App-40x40@2x.png", 80),
        ("Icon-App-40x40@3x.png", 120),
        ("Icon-App-60x60@2x.png", 120),
        ("Icon-App-60x60@3x.png", 180),
        ("Icon-App-76x76@1x.png", 76),
        ("Icon-App-76x76@2x.png", 152),
        ("Icon-App-83.5x83.5@2x.png", 167),
        ("Icon-App-1024x1024@1x.png", 1024),
    ]:
        save(icon, f"{ios}/{name}", size)
    launch = Image.new("RGB", (1, 1), (11, 11, 13))
    for name in ["LaunchImage.png", "LaunchImage@2x.png", "LaunchImage@3x.png"]:
        save(launch, f"ios/Runner/Assets.xcassets/LaunchImage.imageset/{name}", 1)
    for name, size in [
        ("mdpi", 48),
        ("hdpi", 72),
        ("xhdpi", 96),
        ("xxhdpi", 144),
        ("xxxhdpi", 192),
    ]:
        save(icon, f"android/app/src/main/res/mipmap-{name}/ic_launcher.png", size)
    print("icons generated")


if __name__ == "__main__":
    main()
