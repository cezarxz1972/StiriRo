#!/usr/bin/env python3
"""Renders every app icon from assets/icon/mark.svg (needs Python Pillow and Node Playwright).

  python3 scripts/make-icons.py                          # assets/icon/AppIcon.icns + preview.png
  python3 scripts/make-icons.py --windows ../NewsRO-Windows  # also the Windows icons

The results are committed, so packaging needs none of these tools.
"""
import argparse
import io
import pathlib
import struct
import subprocess

from PIL import Image, ImageChops, ImageDraw, ImageFilter

ROOT = pathlib.Path(__file__).resolve().parent.parent
ICONS = ROOT / "assets/icon"
RENDER = """
const { chromium } = require('playwright');
(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1024, height: 1024 } });
  const svg = require('fs').readFileSync(process.argv[1], 'utf8');
  await page.setContent('<style>*{margin:0}svg{display:block;width:1024px;height:1024px}</style>' + svg);
  process.stdout.write(await page.screenshot());
  await browser.close();
})();
"""


def square():
    png = subprocess.run(["node", "-e", RENDER, str(ICONS / "mark.svg")], check=True, capture_output=True).stdout
    return Image.open(io.BytesIO(png)).convert("RGBA")


def rounded(art, side, radius):
    """The artwork at `side` px with rounded corners (mask drawn at 4x for smooth edges)."""
    mask = Image.new("L", (side * 4, side * 4), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, side * 4 - 1, side * 4 - 1), radius * 4, fill=255)
    tile = art.resize((side, side), Image.LANCZOS)
    tile.putalpha(ImageChops.multiply(tile.getchannel("A"), mask.resize((side, side), Image.LANCZOS)))
    return tile


def mac(art):
    """macOS grid: an 824 px tile centred on 1024 px, with a soft shadow."""
    canvas = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
    tile = rounded(art, 824, 185)
    shadow = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    shadow.paste((0, 0, 0, 80), (100, 112), tile.getchannel("A"))
    canvas.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(12)))
    canvas.alpha_composite(tile, (100, 100))
    return canvas


def png(image, size):
    out = io.BytesIO()
    image.resize((size, size), Image.LANCZOS).save(out, "PNG")
    return out.getvalue()


def icns(image):
    kinds = [("icp4", 16), ("icp5", 32), ("ic11", 32), ("ic12", 64), ("ic07", 128), ("ic13", 256),
             ("ic08", 256), ("ic14", 512), ("ic09", 512), ("ic10", 1024)]
    body = b""
    for kind, size in kinds:
        data = png(image, size)
        body += kind.encode() + struct.pack(">I", len(data) + 8) + data
    return b"icns" + struct.pack(">I", len(body) + 8) + body


def windows(art, repo):
    tile = rounded(art, 1024, 200)
    for name, size in {"32x32": 32, "128x128": 128, "128x128@2x": 256, "icon": 512}.items():
        (repo / f"src-tauri/icons/{name}.png").write_bytes(png(tile, size))
    tile.save(repo / "src-tauri/icons/icon.ico", sizes=[(s, s) for s in (16, 24, 32, 48, 64, 128, 256)])
    for name, size in {"favicon-32": 32, "icon-192": 192, "icon-512": 512}.items():
        (repo / f"ui/icons/{name}.png").write_bytes(png(tile, size))
    (repo / "ui/icons/icon.svg").write_text((ICONS / "mark.svg").read_text())


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--windows", type=pathlib.Path)
    options = parser.parse_args()
    art = square()
    (ICONS / "AppIcon.icns").write_bytes(icns(mac(art)))
    (ICONS / "preview.png").write_bytes(png(mac(art), 512))
    if options.windows:
        windows(art, options.windows)
