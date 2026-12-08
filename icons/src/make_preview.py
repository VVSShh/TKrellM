#!/usr/bin/env python3
"""Contact sheet of the icon at its real sizes, on a light and a dark background (needs PIL)."""
from PIL import Image
import sys
here = sys.argv[1] if len(sys.argv) > 1 else '.'
def png(s): return Image.open('%s/png/tkrellm-%d.png' % (here, s)).convert('RGBA')
sizes = [16, 22, 24, 32, 48, 64, 96, 128]
W = 20 + 256 + 40 + sum(s + 18 for s in sizes) + 10
sheet = Image.new('RGB', (W, 300), (236, 236, 240))
dark = Image.new('RGB', (W - 20 - 256 - 40 + 10, 130), (30, 32, 40))
big = png(256); sheet.paste(big, (20, 22), big)
x0 = 20 + 256 + 40
sheet.paste(dark, (x0 - 10, 150))
for row_y, bg in ((20, None), (160, None)):
    x = x0
    for s in sizes:
        im = png(s)
        sheet.paste(im, (x, row_y + (128 - s)), im)
        x += s + 18
sheet.save(here + '/preview.png')
print('preview written')
