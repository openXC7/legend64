#!/usr/bin/env python3
# See LICENSE for license details.
# A picture for the display's frame buffer (1920 x 1080 bytes, a byte one of 256 colours), for linux/showpic.c:
#   script/mkpic.py <picture: PNG, JPEG, ...> <output file> [fit] [rgb]
# The picture is shown pixel for pixel, in the middle of a black screen, and made smaller only if it is larger
# than the screen; with "fit" it is made as large as the screen allows (and is then no longer pixel for pixel).
# For the frame buffer of 32 bits a pixel (bitstream 00003024 on), "rgb": the file is 1080 rows of 1920 pixels of
# three bytes, red, green, blue, as they are. Without it, for the frame buffer of a byte a pixel, the colours are
# brought down to 256 chosen for the picture, with dithering, and the file is those 256 colours of three bytes
# (red, green, blue), then 1080 rows of 1920 bytes.
import sys
from PIL import Image
W, H = 1920, 1080
src, out = sys.argv[1], sys.argv[2]
fit = 'fit' in sys.argv[3:]
rgb = 'rgb' in sys.argv[3:]
im = Image.open(src).convert('RGB')
k = min(W / im.width, H / im.height)
if k < 1 or fit:
    im = im.resize((max(1, round(im.width * k)), max(1, round(im.height * k))), Image.LANCZOS)
scr = Image.new('RGB', (W, H))
scr.paste(im, ((W - im.width) // 2, (H - im.height) // 2))
if rgb:
    open(out, 'wb').write(scr.tobytes())
    print('%s: %d x %d on a screen of %d x %d, 24 bits a pixel' % (out, im.width, im.height, W, H))
    sys.exit(0)
# (the 256 colours first, chosen and then settled on the picture's own; then every pixel given one of them, the
# error of each spread over its neighbours, so that a slope of colour is a mixture and not a staircase)
# (A small coloured thing in a large dark picture would get few of the 256: the colours are chosen from the
# picture with its strongly coloured pixels counted sixteen times over.)
px = list(scr.get_flattened_data() if hasattr(scr, "get_flattened_data") else scr.getdata())
strong = [c for c in px if max(c) - min(c) > 48]
votes = px[::4] + strong * 4
side = int(len(votes) ** 0.5)
pv = Image.new('RGB', (side, side)); pv.putdata(votes[:side * side])
p = pv.quantize(256, method=Image.MEDIANCUT, kmeans=5)
q = scr.quantize(256, palette=p, dither=Image.FLOYDSTEINBERG)
pal = (q.getpalette() + [0] * 768)[:768]
with open(out, 'wb') as o:
    o.write(bytes(pal)); o.write(q.tobytes())
print('%s: %d x %d on a screen of %d x %d, %d colours' % (out, im.width, im.height, W, H, len(q.getcolors())))
