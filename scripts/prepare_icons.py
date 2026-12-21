#!/usr/bin/env python3
"""Generate AppIcon.appiconset from assets/icon.png (with optional amber '7' badge for Legacy)."""

from __future__ import annotations

import argparse
import json
import math
from pathlib import Path
from typing import Any, Dict, List

from PIL import Image, ImageDraw, ImageFont

# Matches standard Xcode / renios Media.xcassets/AppIcon.appiconset/Contents.json
ICON_SPECS: List[Dict[str, Any]] = [
    {"idiom": "iphone", "size": "20x20", "scale": "2x", "px": 40, "filename": "icon-20@2.png"},
    {"idiom": "iphone", "size": "20x20", "scale": "3x", "px": 60, "filename": "icon-20@3.png"},
    {"idiom": "iphone", "size": "29x29", "scale": "2x", "px": 58, "filename": "icon-29@2.png"},
    {"idiom": "iphone", "size": "29x29", "scale": "3x", "px": 87, "filename": "icon-29@3.png"},
    {"idiom": "iphone", "size": "40x40", "scale": "2x", "px": 80, "filename": "icon-40@2.png"},
    {"idiom": "iphone", "size": "40x40", "scale": "3x", "px": 120, "filename": "icon-40@3.png"},
    {"idiom": "iphone", "size": "60x60", "scale": "2x", "px": 120, "filename": "icon-60@2.png"},
    {"idiom": "iphone", "size": "60x60", "scale": "3x", "px": 180, "filename": "icon-60@3.png"},
    {"idiom": "ipad", "size": "20x20", "scale": "1x", "px": 20, "filename": "icon-20@1.png"},
    {"idiom": "ipad", "size": "20x20", "scale": "2x", "px": 40, "filename": "icon-20@2-1.png"},
    {"idiom": "ipad", "size": "29x29", "scale": "1x", "px": 29, "filename": "icon-29@1.png"},
    {"idiom": "ipad", "size": "29x29", "scale": "2x", "px": 58, "filename": "icon-29@2-1.png"},
    {"idiom": "ipad", "size": "40x40", "scale": "1x", "px": 40, "filename": "icon-40@1.png"},
    {"idiom": "ipad", "size": "40x40", "scale": "2x", "px": 80, "filename": "icon-40@2-1.png"},
    {"idiom": "ipad", "size": "76x76", "scale": "1x", "px": 76, "filename": "icon-76@1.png"},
    {"idiom": "ipad", "size": "76x76", "scale": "2x", "px": 152, "filename": "icon-76@2.png"},
    {"idiom": "ipad", "size": "83.5x83.5", "scale": "2x", "px": 167, "filename": "ios-icon-167.png"},
    {"idiom": "ios-marketing", "size": "1024x1024", "scale": "1x", "px": 1024, "filename": "ios-icon-1024.png"},
]


def _load_bold_font(size: int) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    candidates = [
        "/System/Library/Fonts/SFNS.ttf",
        "/System/Library/Fonts/Supplemental/Arial Bold.ttf",
        "/System/Library/Fonts/Helvetica.ttc",
        "/Library/Fonts/Arial Bold.ttf",
    ]
    for path in candidates:
        if Path(path).exists():
            try:
                return ImageFont.truetype(path, size=size)
            except OSError:
                continue
    return ImageFont.load_default()


def add_legacy_badge(base_rgb: Image.Image) -> Image.Image:
    """Draw a circular amber '7' badge with white border inside the squircle safe zone."""
    img = base_rgb.convert("RGBA")
    w, h = img.size
    overlay = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(overlay)

    # Stay well inside iOS squircle corner mask (22.5% corner radius; safe inset ~12%)
    radius = int(w * 0.145)
    cx = int(w * 0.77)
    cy = int(h * 0.77)
    border = max(4, int(w * 0.020))

    # Subtle drop shadow
    draw.ellipse(
        (cx - radius - border, cy - radius - border + int(w * 0.01), cx + radius + border, cy + radius + border + int(w * 0.01)),
        fill=(0, 0, 0, 110),
    )
    # White outer ring
    draw.ellipse(
        (cx - radius - border, cy - radius - border, cx + radius + border, cy + radius + border),
        fill=(255, 255, 255, 255),
    )
    # Amber core (#F59E0B)
    draw.ellipse(
        (cx - radius, cy - radius, cx + radius, cy + radius),
        fill=(245, 158, 11, 255),
    )

    # Crisp vector '7' glyph centered in badge (works cleanly at all resolutions without font issues)
    s = radius * 0.56
    stroke = max(3, int(radius * 0.25))
    top_y = cy - s * 0.80
    bot_y = cy + s * 0.88
    left_x = cx - s * 0.58
    right_x = cx + s * 0.60
    mid_x = cx - s * 0.12
    draw.line([(left_x, top_y), (right_x, top_y)], fill=(255, 255, 255, 255), width=stroke)
    draw.line([(right_x, top_y), (mid_x, bot_y)], fill=(255, 255, 255, 255), width=stroke)
    # Round caps at ends
    cap_r = stroke // 2
    for px, py in ((left_x, top_y), (right_x, top_y), (mid_x, bot_y)):
        draw.ellipse((px - cap_r, py - cap_r, px + cap_r, py + cap_r), fill=(255, 255, 255, 255))

    combined = Image.alpha_composite(img, overlay)
    return combined.convert("RGB")


def ensure_rgb_square(img: Image.Image) -> Image.Image:
    """Flatten transparency onto dark background and center-crop to square RGB."""
    if img.mode in ("RGBA", "LA") or (img.mode == "P" and "transparency" in img.info):
        rgba = img.convert("RGBA")
        bg = Image.new("RGBA", rgba.size, (18, 18, 24, 255))
        bg.paste(rgba, mask=rgba.split()[3])
        rgb = bg.convert("RGB")
    else:
        rgb = img.convert("RGB")

    w, h = rgb.size
    if w != h:
        side = min(w, h)
        left = (w - side) // 2
        top = (h - side) // 2
        rgb = rgb.crop((left, top, left + side, top + side))
    return rgb


def generate_appiconset(source_path: Path, dest_dir: Path, *, legacy: bool = False) -> None:
    """Generate full AppIcon.appiconset PNGs + Contents.json."""
    dest_dir.mkdir(parents=True, exist_ok=True)
    with Image.open(source_path) as raw:
        master = ensure_rgb_square(raw)

    if master.size != (1024, 1024):
        master = master.resize((1024, 1024), Image.Resampling.LANCZOS)

    if legacy:
        master = add_legacy_badge(master)

    contents_images = []
    for spec in ICON_SPECS:
        px = spec["px"]
        out_file = dest_dir / spec["filename"]
        resized = master if px == 1024 else master.resize((px, px), Image.Resampling.LANCZOS)
        resized.convert("RGB").save(out_file, format="PNG")
        contents_images.append(
            {
                "idiom": spec["idiom"],
                "size": spec["size"],
                "scale": spec["scale"],
                "filename": spec["filename"],
            }
        )

    contents = {
        "images": contents_images,
        "info": {"version": 1, "author": "xcode"},
    }
    (dest_dir / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n", encoding="utf-8")


def generate_default_master_icon(out_path: Path) -> None:
    """Create a clean 1024x1024 RGB square icon without white borders."""
    out_path.parent.mkdir(parents=True, exist_ok=True)
    size = 1024
    img = Image.new("RGB", (size, size), (15, 20, 34))
    draw = ImageDraw.Draw(img)

    # Rich dark indigo-to-slate vertical gradient
    for y in range(size):
        t = y / (size - 1)
        r = int(17 + t * 18)
        g = int(24 + t * 16)
        b = int(46 + t * 34)
        draw.line([(0, y), (size, y)], fill=(r, g, b))

    # Subtle diagonal glow circle
    glow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    gdraw = ImageDraw.Draw(glow)
    for step in range(40, 0, -1):
        rad = int(430 * (step / 40))
        alpha = int(10 * (1 - step / 40))
        gdraw.ellipse((512 - rad, 470 - rad, 512 + rad, 470 + rad), fill=(99, 102, 241, alpha))

    img = Image.alpha_composite(img.convert("RGBA"), glow).convert("RGB")
    draw = ImageDraw.Draw(img)

    # Stylized rounded play card in center
    card_margin = 220
    draw.rounded_rectangle(
        (card_margin, card_margin, size - card_margin, size - card_margin),
        radius=130,
        fill=(30, 41, 72),
        outline=(129, 140, 248),
        width=18,
    )

    # Play triangle inside card
    tri = [(425, 360), (425, 664), (685, 512)]
    draw.polygon(tri, fill=(248, 250, 252))
    img.save(out_path, format="PNG")


def main(argv: List[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Prepare AppIcon.appiconset for Ren2iOS.")
    parser.add_argument("--source", default="assets/icon.png", help="Source 1024x1024 icon path")
    parser.add_argument("--dest", required=True, help="Output AppIcon.appiconset directory")
    parser.add_argument("--legacy", action="store_true", help="Add amber '7' badge for Legacy")
    parser.add_argument(
        "--create-default",
        action="store_true",
        help="Generate assets/icon.png if missing",
    )
    args = parser.parse_args(argv)

    src = Path(args.source)
    if not src.exists() and args.create_default:
        generate_default_master_icon(src)

    generate_appiconset(src, Path(args.dest), legacy=args.legacy)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
