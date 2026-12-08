#!/bin/sh
# Regenerates every icon file from src/make_icon.py.
# Needs: python3, rsvg-convert (librsvg) and ImageMagick (convert). Only for rebuilding -
# the generated files are included, so using the icon needs none of these.
set -e
cd "$(dirname "$0")"
python3 src/make_icon.py .
mkdir -p png
# small sizes use the simplified drawing (bolder, no fine detail), large sizes the detailed one
for s in 16 22 24 32; do rsvg-convert -w $s -h $s tkrellm-small.svg -o png/tkrellm-$s.png; done
for s in 48 64 96 128 192 256 512; do rsvg-convert -w $s -h $s tkrellm.svg -o png/tkrellm-$s.png; done
# Windows icon with the usual sizes, each frame rendered separately (not scaled from one)
convert png/tkrellm-16.png png/tkrellm-24.png png/tkrellm-32.png png/tkrellm-48.png \
        png/tkrellm-64.png png/tkrellm-128.png png/tkrellm-256.png tkrellm.ico
python3 src/make_preview.py . 2>/dev/null || echo "(preview.png skipped: needs python3 with PIL)"
echo "icons rebuilt"
