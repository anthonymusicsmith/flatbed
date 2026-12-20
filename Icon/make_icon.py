"""Draws Flatbed's icon: a strip of film with a yellow In/Out selection box.

Writes Icon/AppIcon.png (1024px) and Resources/AppIcon.icns.
Run:  python3 Icon/make_icon.py   (needs Pillow)
"""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter

S = 1024
SS = 4  # supersample for smooth edges
W = S * SS
here = Path(__file__).resolve().parent
root = here.parent


def rr(d, box, r, **kw):
    d.rounded_rectangle([int(v * SS) for v in box], radius=int(r * SS), **kw)


img = Image.new("RGBA", (W, W), (0, 0, 0, 0))

# macOS-style rounded square with a soft vertical gradient (charcoal).
bg = Image.new("RGBA", (W, W))
top, bottom = (58, 62, 72), (22, 24, 30)
gd = ImageDraw.Draw(bg)
for y in range(W):
    t = y / W
    gd.line([(0, y), (W, y)], fill=tuple(int(top[i] * (1 - t) + bottom[i] * t) for i in range(3)) + (255,))
mask = Image.new("L", (W, W), 0)
rr(ImageDraw.Draw(mask), (100, 100, 924, 924), 185, fill=255)
img.paste(bg, (0, 0), mask)

# Drop shadow for the film strip.
shadow = Image.new("RGBA", (W, W), (0, 0, 0, 0))
rr(ImageDraw.Draw(shadow), (150, 362, 874, 682), 18, fill=(0, 0, 0, 150))
shadow = shadow.filter(ImageFilter.GaussianBlur(14 * SS))
img.alpha_composite(shadow, (0, 10 * SS))

d = ImageDraw.Draw(img)

# The film strip.
strip = (150, 350, 874, 674)
rr(d, strip, 18, fill=(16, 16, 18, 255))

# Sprocket holes along the top and bottom.
for row_y in (368, 632):
    x = 172
    while x + 34 <= 856:
        rr(d, (x, row_y, x + 34, row_y + 24), 6, fill=(225, 225, 230, 255))
        x += 58

# Three frames, each a simple colour scene (sky + hill), cooler at the edges.
frames = [
    ((178, 412, 382, 612), (88, 132, 196), (52, 110, 84)),
    ((410, 412, 614, 612), (255, 170, 92), (196, 84, 74)),
    ((642, 412, 846, 612), (110, 96, 170), (60, 92, 140)),
]
for (x0, y0, x1, y1), sky, hill in frames:
    # Paint each frame on its own layer, then clip it to the frame's shape.
    layer = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    ld = ImageDraw.Draw(layer)
    ld.rectangle([int(v * SS) for v in (x0, y0, x1, y1)], fill=sky + (255,))
    cx, cy = x0 + (x1 - x0) * 0.68, y0 + (y1 - y0) * 0.34
    rad = (x1 - x0) * 0.11
    ld.ellipse([int(v * SS) for v in (cx - rad, cy - rad, cx + rad, cy + rad)], fill=(255, 236, 170, 255))
    w = x1 - x0
    ld.ellipse([int(v * SS) for v in (x0 - w * 0.25, y0 + (y1 - y0) * 0.58, x1 + w * 0.35, y1 + (y1 - y0) * 0.9)],
               fill=hill + (255,))
    fmask = Image.new("L", (W, W), 0)
    rr(ImageDraw.Draw(fmask), (x0, y0, x1, y1), 8, fill=255)
    clear = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    img.alpha_composite(Image.composite(layer, clear, fmask))

d = ImageDraw.Draw(img)

# The yellow In/Out box around the middle frame, with chunky handles.
yellow = (255, 204, 0, 255)
box = (394, 392, 630, 632)
rr(d, box, 16, outline=yellow, width=14 * SS)
for hx in (box[0], box[2] - 26):
    rr(d, (hx, box[1], hx + 26, box[3]), 9, fill=yellow)
    # grip lines
    gx = hx + 13
    for dy in (-22, 0, 22):
        rr(d, (gx - 2, (box[1] + box[3]) / 2 + dy - 7, gx + 2, (box[1] + box[3]) / 2 + dy + 7), 2,
           fill=(120, 90, 0, 255))

icon = img.resize((S, S), Image.LANCZOS)
(here / "AppIcon.png").parent.mkdir(exist_ok=True)
icon.save(here / "AppIcon.png")
(root / "Resources").mkdir(exist_ok=True)
icon.save(root / "Resources" / "AppIcon.icns",
          sizes=[(16, 16), (32, 32), (64, 64), (128, 128), (256, 256), (512, 512), (1024, 1024)])
print("wrote", here / "AppIcon.png", "and Resources/AppIcon.icns")

# iPhone/iPad: a full-bleed square (iOS rounds the corners itself).
square = Image.new("RGBA", (S, S))
sd = ImageDraw.Draw(square)
for y in range(S):
    t = y / S
    sd.line([(0, y), (S, y)], fill=tuple(int(top[i] * (1 - t) + bottom[i] * t) for i in range(3)) + (255,))
inner = icon.crop((100, 100, 924, 924)).resize((S, S), Image.LANCZOS)
square.alpha_composite(inner)
ios_dir = root / "iOS" / "Assets.xcassets" / "AppIcon.appiconset"
ios_dir.mkdir(parents=True, exist_ok=True)
square.convert("RGB").save(ios_dir / "icon-1024.png")
(ios_dir / "Contents.json").write_text("""{
  "images" : [
    { "filename" : "icon-1024.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
""")
(root / "iOS" / "Assets.xcassets" / "Contents.json").write_text("""{
  "info" : { "author" : "xcode", "version" : 1 }
}
""")
print("wrote iOS app icon")

