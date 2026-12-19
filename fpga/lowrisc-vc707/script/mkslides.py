#!/usr/bin/env python3
# See LICENSE for license details.
# Slides for linux/slideshow.c from a web gallery's page (figures of <a href=picture><img alt=...></a> and a
# <figcaption><b>title</b><br>details</figcaption>), the pictures already fetched beside the page:
#   script/mkslides.py <index.html> <output directory> [directory of better pictures [number of the first slide]]
# (a picture <name>.png in that directory is used in place of the page's <name>.jpg: one not compressed, say)
# Each slide is a file NN_name.lrs: "LRS1", the number of pieces, then for each piece x, y, width, height
# (16 bits each, little-endian) and its rows of three bytes a pixel (red, green, blue). A picture is shown pixel
# for pixel (made smaller only if it would not fit), centred above its caption, on a 1920 x 1080 screen.
import html, os, re, struct, sys
from PIL import Image, ImageDraw, ImageFont
page, out = sys.argv[1], sys.argv[2]
better = sys.argv[3] if len(sys.argv) > 3 else None
first = int(sys.argv[4]) if len(sys.argv) > 4 else 1
base = os.path.dirname(os.path.abspath(page))
W, H, TOP = 1920, 1080, 1000                     # the picture's part of the screen is the top 1000 rows
def font(size, bold=False):
    for f in (['DejaVuSans-Bold.ttf'] if bold else []) + ['DejaVuSans.ttf']:
        try: return ImageFont.truetype(f, size)
        except OSError: pass
    return ImageFont.load_default()
def piece(im, x, y): return struct.pack('<4H', x, y, im.width, im.height) + im.convert('RGB').tobytes()
def line(text, f, colour):
    box = f.getbbox(text); im = Image.new('RGB', (min(W, box[2] + 4), box[3] + 4))
    ImageDraw.Draw(im).text((2, 2), text, font=f, fill=colour); return im
os.makedirs(out, exist_ok=True)
figs = []
for fig in open(page, encoding='utf-8').read().split('<figure>')[1:]:
    m = re.search(r'<a href="([^"]+)".*?<figcaption><b>(.*?)</b>(.*?)<br>(.*?)</figcaption>', fig, re.S)
    if m: figs.append((m.group(1), m.group(2), (re.sub('<[^>]+>', '', m.group(3)).strip() + ' \u00b7 ' if m.group(3).strip() else '') + m.group(4)))
for n, (href, title, detail) in enumerate(figs):
    alt = better and os.path.join(better, os.path.splitext(os.path.basename(href))[0] + '.png')
    im = Image.open(alt if alt and os.path.exists(alt) else os.path.join(base, href)).convert('RGB')
    k = min(1, W / im.width, TOP / im.height)
    if k < 1: im = im.resize((round(im.width * k), round(im.height * k)), Image.LANCZOS)
    t = line(html.unescape(re.sub('<[^>]+>', '', title)), font(30, True), (255, 255, 255))
    d = line(html.unescape(re.sub('<[^>]+>', '', detail)), font(20), (170, 170, 170))
    ps = [piece(im, (W - im.width) // 2, (TOP - im.height) // 2), piece(t, (W - t.width) // 2, 1004), piece(d, (W - d.width) // 2, 1046)]
    name = '%02d_%s.lrs' % (n + first, os.path.splitext(os.path.basename(href))[0])
    open(os.path.join(out, name), 'wb').write(b'LRS1' + struct.pack('<H', len(ps)) + b''.join(ps))
    print(name, im.size, html.unescape(title))
