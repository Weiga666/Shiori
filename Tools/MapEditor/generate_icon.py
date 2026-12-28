"""Generate crisp multi-resolution Windows .ico and .png icon for Shiori Map Editor."""
from __future__ import annotations

import math
import os
from PIL import Image, ImageDraw, ImageFilter


def build_icon(out_ico: str, out_png: str) -> None:
    os.makedirs(os.path.dirname(out_ico), exist_ok=True)
    size = 512
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)

    # Rounded dark-navy background squircle
    pad = 24
    radius = 104
    draw.rounded_rectangle([pad, pad, size - pad, size - pad], radius=radius, fill=(11, 18, 36, 255))

    # Subtle radial glow layer
    glow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    gdraw = ImageDraw.Draw(glow)
    gdraw.ellipse([70, 50, 440, 420], fill=(14, 116, 144, 72))
    gdraw.ellipse([170, 180, 460, 470], fill=(99, 102, 241, 55))
    glow = glow.filter(ImageFilter.GaussianBlur(48))

    # Clip glow inside squircle mask
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).rounded_rectangle([pad, pad, size - pad, size - pad], radius=radius, fill=255)
    img.paste(glow, (0, 0), mask)

    # Subtle map grid lines clipped to squircle
    grid_layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    gr = ImageDraw.Draw(grid_layer)
    for k in range(64, size - 40, 64):
        gr.line([(k, pad), (k, size - pad)], fill=(56, 189, 248, 28), width=2)
        gr.line([(pad, k), (size - pad, k)], fill=(56, 189, 248, 28), width=2)

    # Stylized road network (golden expressway + cyan arterial + curved ramp)
    # 1. Golden diagonal expressway
    gr.line([(76, 404), (436, 108)], fill=(245, 158, 11, 255), width=28)
    gr.line([(76, 404), (436, 108)], fill=(254, 240, 138, 255), width=8)

    # 2. Cyan curved highway & ramp
    pts_curve = []
    for t_i in range(25):
        t = t_i / 24.0
        # Quadratic Bezier from (90, 150) via (255, 290) to (430, 395)
        x = (1 - t) ** 2 * 90 + 2 * (1 - t) * t * 260 + t * t * 435
        y = (1 - t) ** 2 * 145 + 2 * (1 - t) * t * 300 + t * t * 390
        pts_curve.append((x, y))
    gr.line(pts_curve, fill=(2, 132, 199, 255), width=32, joint="curve")
    gr.line(pts_curve, fill=(56, 189, 248, 255), width=14, joint="curve")

    # 3. Node edit handles (white circle + cyan ring)
    for cx, cy in [(142, 350), (368, 164), (256, 256)]:
        r = 22 if (cx == 256) else 15
        gr.ellipse([cx - r - 5, cy - r - 5, cx + r + 5, cy + r + 5], fill=(11, 18, 36, 255))
        gr.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(248, 250, 252, 255), outline=(56, 189, 248, 255), width=6)

    # 4. Crisp Shiori Navigation Chevron in bottom-right accent badge
    bx, by = 365, 365
    gr.ellipse([bx - 76, by - 76, bx + 76, by + 76], fill=(15, 23, 42, 240), outline=(56, 189, 248, 255), width=8)
    chev = [(bx, by - 44), (bx + 36, by + 34), (bx, by + 16), (bx - 36, by + 34)]
    gr.polygon(chev, fill=(56, 189, 248, 255))
    gr.polygon([(bx, by - 44), (bx + 36, by + 34), (bx, by + 16)], fill=(224, 242, 254, 255))

    img.paste(grid_layer, (0, 0), mask)

    # Outer glossy rim
    draw.rounded_rectangle(
        [pad, pad, size - pad, size - pad],
        radius=radius,
        outline=(56, 189, 248, 175),
        width=6,
    )

    img.save(out_png)
    icon_sizes = [(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)]
    img.save(out_ico, format="ICO", sizes=icon_sizes)
    print(f"[Icon] Generated {out_ico} and {out_png}")


if __name__ == "__main__":
    base = os.path.dirname(os.path.abspath(__file__))
    build_icon(
        os.path.join(base, "assets", "shiori_editor.ico"),
        os.path.join(base, "assets", "shiori_editor.png"),
    )
