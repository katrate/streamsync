"""Regenerates every StreamSync icon from the transparent logo source.

Usage (from the repo root, Pillow installed):
    python tool/generate_branding.py image-Photoroom.png

Sources: a transparent PNG of the mark. Outputs: the Flutter asset, the
landing-page logo/favicon, the committed web build's icons, Android mipmaps,
the iOS and macOS AppIcon sets, and the Windows .ico (also the installer icon).
"""

import os
import sys

from PIL import Image, ImageDraw

try:
    import numpy as np
except ImportError:  # pragma: no cover - Pillow is enough for the icons
    np = None


def load_mark(path):
    image = Image.open(path).convert("RGBA")
    # The source carries faint alpha noise (alpha 2) in the "transparent"
    # background, which would defeat getbbox() and leave the mark off-centre.
    alpha = image.getchannel("A").point(lambda a: 0 if a < 16 else a)
    image.putalpha(alpha)
    box = alpha.getbbox()
    if box is None:
        raise SystemExit("logo source is fully transparent")
    left, top, right, bottom = box
    pad = 6
    box = (
        max(0, left - pad),
        max(0, top - pad),
        min(image.width, right + pad),
        min(image.height, bottom + pad),
    )
    return image.crop(box)


def render(mark, size, pad_ratio=0.14, background=None, radius_ratio=0.0):
    """Mark centred on a square canvas, fitted inside the padding."""
    if background is None:
        canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    else:
        canvas = Image.new("RGBA", (size, size), background)

    box = max(1, int(size * (1 - 2 * pad_ratio)))
    scale = min(box / mark.width, box / mark.height)
    width = max(1, int(mark.width * scale))
    height = max(1, int(mark.height * scale))
    resized = mark.resize((width, height), Image.LANCZOS)
    canvas.alpha_composite(resized, ((size - width) // 2, (size - height) // 2))

    if radius_ratio > 0:
        mask = Image.new("L", (size, size), 0)
        ImageDraw.Draw(mask).rounded_rectangle(
            [0, 0, size - 1, size - 1], radius=int(size * radius_ratio), fill=255
        )
        canvas.putalpha(Image.composite(canvas.getchannel("A"), Image.new("L", (size, size), 0), mask))
    return canvas


def save(image, path, opaque=False):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    if opaque:
        image = image.convert("RGB")
    image.save(path, "PNG", optimize=True)
    print(f"  {path} ({image.width}x{image.height})")


def macos_tile(mark, size, inset=0.08, radius=0.22, pad=0.16):
    """Big Sur-style rounded tile inset on a transparent canvas."""
    inner = max(1, int(size * (1 - 2 * inset)))
    tile = render(mark, inner, pad_ratio=pad, background=(255, 255, 255, 255))
    mask = Image.new("L", (inner, inner), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        [0, 0, inner - 1, inner - 1], radius=int(inner * radius), fill=255
    )
    tile.putalpha(Image.composite(tile.getchannel("A"), Image.new("L", (inner, inner), 0), mask))
    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    offset = (size - inner) // 2
    canvas.alpha_composite(tile, (offset, offset))
    return canvas


IOS = {
    "Icon-App-20x20@1x.png": 20,
    "Icon-App-20x20@2x.png": 40,
    "Icon-App-20x20@3x.png": 60,
    "Icon-App-29x29@1x.png": 29,
    "Icon-App-29x29@2x.png": 58,
    "Icon-App-29x29@3x.png": 87,
    "Icon-App-40x40@1x.png": 40,
    "Icon-App-40x40@2x.png": 80,
    "Icon-App-40x40@3x.png": 120,
    "Icon-App-60x60@2x.png": 120,
    "Icon-App-60x60@3x.png": 180,
    "Icon-App-76x76@1x.png": 76,
    "Icon-App-76x76@2x.png": 152,
    "Icon-App-83.5x83.5@2x.png": 167,
    "Icon-App-1024x1024@1x.png": 1024,
}

MACOS = {
    "app_icon_16.png": 16,
    "app_icon_32.png": 32,
    "app_icon_64.png": 64,
    "app_icon_128.png": 128,
    "app_icon_256.png": 256,
    "app_icon_512.png": 512,
    "app_icon_1024.png": 1024,
}

ANDROID = {
    ("mipmap-mdpi", "ic_launcher.png"): 48,
    ("mipmap-hdpi", "ic_launcher.png"): 72,
    ("mipmap-xhdpi", "ic_launcher.png"): 96,
    ("mipmap-xxhdpi", "ic_launcher.png"): 144,
    ("mipmap-xxxhdpi", "ic_launcher.png"): 192,
}


def main(source):
    mark = load_mark(source)
    print(f"source mark: {mark.width}x{mark.height}")

    app = "app"
    print("in-app asset")
    save(render(mark, 1024, pad_ratio=0.10), f"{app}/assets/branding/logo.png")

    print("android")
    for (folder, name), size in ANDROID.items():
        save(
            render(mark, size, pad_ratio=0.18, background=(255, 255, 255, 255)),
            f"{app}/android/app/src/main/res/{folder}/{name}",
            opaque=True,
        )

    print("ios")
    for name, size in IOS.items():
        save(
            render(mark, size, pad_ratio=0.14, background=(255, 255, 255, 255)),
            f"{app}/ios/Runner/Assets.xcassets/AppIcon.appiconset/{name}",
            opaque=True,
        )

    print("macos")
    for name, size in MACOS.items():
        save(
            macos_tile(mark, size),
            f"{app}/macos/Runner/Assets.xcassets/AppIcon.appiconset/{name}",
        )

    print("windows")
    ico_sizes = [16, 24, 32, 48, 64, 128, 256]
    ico = macos_tile(mark, 256, inset=0.04, radius=0.18, pad=0.14)
    ico_dir = f"{app}/windows/runner/resources"
    os.makedirs(ico_dir, exist_ok=True)
    ico.save(
        f"{ico_dir}/app_icon.ico",
        format="ICO",
        sizes=[(size, size) for size in ico_sizes],
    )
    print(f"  {ico_dir}/app_icon.ico ({', '.join(str(s) for s in ico_sizes)})")

    print("web")
    save(render(mark, 64, pad_ratio=0.08), "public/favicon.png")
    save(render(mark, 512, pad_ratio=0.10), "public/logo.png")
    save(
        render(mark, 180, pad_ratio=0.16, background=(255, 255, 255, 255)),
        "public/apple-touch-icon.png",
        opaque=True,
    )
    save(render(mark, 64, pad_ratio=0.08), f"{app}/build/web/favicon.png")
    for size in (192, 512):
        save(
            render(mark, size, pad_ratio=0.14, background=(255, 255, 255, 255)),
            f"{app}/build/web/icons/Icon-{size}.png",
            opaque=True,
        )
        save(
            render(mark, size, pad_ratio=0.24, background=(255, 255, 255, 255)),
            f"{app}/build/web/icons/Icon-maskable-{size}.png",
            opaque=True,
        )

    print("done")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "image-Photoroom.png")
