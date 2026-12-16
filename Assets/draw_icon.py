"""Render the two MiniToo cabinets and the macOS icon set."""
from pathlib import Path
from tempfile import TemporaryDirectory
import subprocess
from PIL import Image, ImageDraw

assets = Path(__file__).resolve().parent
canvas = Image.new("RGBA", (1024, 1024))
draw = ImageDraw.Draw(canvas)
draw.rounded_rectangle((56, 56, 968, 968), 204, fill="#24314D")
# Each enclosure has its own pixel display, with the traces facing the center.
for x, accent, reverse in [(138, "#FFB079", False), (538, "#8CCDFF", True)]:
    draw.rounded_rectangle((x, 272, x+348, 692), 58, fill="#0F162B")
    draw.rounded_rectangle((x, 248, x+348, 666), 58, fill="#ECE8DE")
    draw.rounded_rectangle((x+32, 287, x+316, 554), 40, fill="#354259")
    draw.rounded_rectangle((x+43, 298, x+305, 544), 32, fill="#17213A")
    for i, h in enumerate(([44, 108, 160, 80, 36][::-1] if reverse else [44, 108, 160, 80, 36])):
        cx = x+75+i*44
        draw.rounded_rectangle((cx, 421-h//2, cx+27, 421+h//2), 12, fill=accent)
    draw.rounded_rectangle((x+57, 596, x+201, 611), 7, fill="#737989")
    draw.ellipse((x+259, 580, x+294, 615), fill="#495164")
    draw.rounded_rectangle((x+21, 683, x+327, 738), 23, fill="#AEB6C6")
    draw.rounded_rectangle((x+9, 677, x+339, 718), 18, fill="#E5E4DA")
canvas.save(assets/"AppIcon.png")
with TemporaryDirectory() as temp:
    iconset = Path(temp)/"AppIcon.iconset"
    iconset.mkdir()
    for size in [16, 32, 128, 256, 512]:
        for scale in [1, 2]:
            pic = canvas.resize((size*scale, size*scale), Image.Resampling.LANCZOS)
            pic.save(iconset/f"icon_{size}x{size}{'@2x' if scale == 2 else ''}.png")
    subprocess.run(["/usr/bin/iconutil","-c","icns",str(iconset),"-o",str(assets/"AppIcon.icns")],check=True)
