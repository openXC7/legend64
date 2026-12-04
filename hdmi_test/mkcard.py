#!/usr/bin/env python3
# See LICENSE for license details.
# The test card of hdmi_test_top.sv: a picture of 480 x 270 bytes (each shown as 4 x 4 pixels of 1920 x 1080), a
# byte one of 256 colours, and the colours.
#   mkcard.py <output directory>      writes card.mem (a byte a line, row by row), palette.mem (0xRRGGBB a line),
#                                     detail.mem (the panel of single pixels: a byte of eight a line, the
#                                     leftmost in bit 0) and, where Python
#                                     has PIL, card.png: the whole picture as the screen shows it
# What is on it, and what each part is for:
#   a grid of sixteen squares by nine      the picture's shape and size: every square the same, none cut off
#   a mark in each corner: red top left, green top right, blue bottom left, yellow bottom right
#                                          which way up and which way round; the colour lines' order
#   a circle                               the same scale across and down
#   colour bars, full and three quarters   the three colours and their mixtures
#   a grey staircase of 64 steps, and ramps of red, green and blue of 32
#                                          every bit of a colour: a stuck or swapped data line shows as a break
#   text                                   what should be on the screen
# The card has no pixel smaller than 4 x 4. What needs single pixels is the panel (detail.mem: DW x DH bits, a
# pixel each, white or black, which hdmi_test_top.sv shows over the card from (DX, DY)): text in the font's own
# size, 8 x 12 pixels a letter, and stripes, lines and chequers of one pixel beside the same of two and of
# three. And the frame's edge, a white line one pixel wide, which the logic draws.
import os, re, sys
W, H = 480, 270
out = sys.argv[1] if len(sys.argv) > 1 else '.'
here = os.path.dirname(os.path.abspath(__file__))

pal = [0] * 256
BLACK, WHITE, GREY, DARK = 0, 1, 2, 23
pal[WHITE] = 0xffffff; pal[GREY] = 0x808080; pal[DARK] = 0x303030
bars = [(1, 1, 1), (1, 1, 0), (0, 1, 1), (0, 1, 0), (1, 0, 1), (1, 0, 0), (0, 0, 1), (0, 0, 0)]
for i, (r, g, b) in enumerate(bars):
    pal[3 + i] = (r * 255) << 16 | (g * 255) << 8 | b * 255          # 3..10: full
    pal[11 + i] = (r * 191) << 16 | (g * 191) << 8 | b * 191         # 11..18: three quarters
RED, GREEN, BLUE, YELLOW = 19, 20, 21, 22
pal[RED] = 0xff0000; pal[GREEN] = 0x00ff00; pal[BLUE] = 0x0000ff; pal[YELLOW] = 0xffff00
for i in range(64):
    v = i * 255 // 63; pal[64 + i] = v << 16 | v << 8 | v            # 64..127: grey
for i in range(32):
    v = i * 255 // 31
    pal[128 + i] = v << 16; pal[160 + i] = v << 8; pal[192 + i] = v  # red, green, blue

img = [bytearray([DARK]) * W for _ in range(H)]
def rect(x, y, w, h, c):
    for yy in range(max(y, 0), min(y + h, H)):
        for xx in range(max(x, 0), min(x + w, W)): img[yy][xx] = c

# the display's font (src/font.vh): byte n is row n[3:0] of character n[10:4], the leftmost pixel in bit 7
f = open(os.path.join(here, '..', 'src', 'font.vh')).read()
font = int(''.join(re.findall(r"256'h([0-9A-Fa-f]+)", f)), 16).to_bytes(2048, 'little')
def text(x, y, s, c, k=1, bg=None):
    if bg is not None: rect(x - 2 * k, y - k, 8 * k * len(s) + 4 * k, 14 * k, bg)
    for ch in s:
        for r in range(12):
            for b in range(8):
                if font[16 * ord(ch) + r] & (0x80 >> b): rect(x + b * k, y + r * k, k, k, c)
        x += 8 * k

# the grid: a line every 30 (16 squares by 9), the last line on the last row and column
for x in list(range(0, W, 30)) + [W - 1]: rect(x, 0, 1, H, GREY)
for y in list(range(0, H, 30)) + [H - 1]: rect(0, y, W, 1, GREY)
# the circle, 8 squares across, 2 units thick
cx, cy, R = W / 2 - 0.5, H / 2 - 0.5, 120
for y in range(H):
    for x in range(W):
        d = ((x - cx) ** 2 + (y - cy) ** 2) ** 0.5
        if R - 2 <= d < R: img[y][x] = WHITE
# colour bars: full above, three quarters below
for i in range(8):
    rect(120 + 30 * i, 61, 30, 29, 3 + i)
    rect(120 + 30 * i, 91, 30, 29, 11 + i)
# grey: 64 steps of 5; then red, green and blue: 32 steps of 10 (squares 2 to 13 across: 80 to 400)
for i in range(64): rect(80 + 5 * i, 151, 5, 14, 64 + i)
for i in range(32):
    rect(80 + 10 * i, 166, 10, 14, 128 + i)
    rect(80 + 10 * i, 181, 10, 14, 160 + i)
    rect(80 + 10 * i, 196, 10, 14, 192 + i)
# the corners
for (x, y, c, s) in ((1, 1, RED, 'TL'), (W - 29, 1, GREEN, 'TR'), (1, H - 29, BLUE, 'BL'), (W - 29, H - 29, YELLOW, 'BR')):
    rect(x, y, 28, 28, c); text(x + 6, y + 8, s, BLACK if c != BLUE else WHITE)
# the text
text(132, 124, 'legend64 on the VC707', WHITE, 1, BLACK)
text(104, 138, 'ADV7511 HDMI test card', YELLOW, 1, BLACK)
text(316, 124, '1920 x 1080', WHITE, 1, BLACK)
text(292, 138, '60 Hz  148.5 MHz', WHITE, 1, BLACK)
text(92, 34, 'red top left, green top right, blue bottom left', GREY, 1, DARK)
text(124, 216, 'grey 64 steps; red, green, blue 32', GREY, 1, DARK)

# ---- the panel of single pixels
DW, DH, DX, DY = 1024, 128, 448, 944
det = [bytearray(DW) for _ in range(DH)]
def dtext(x, y, s):
    for ch in s:
        for r in range(12):
            for b in range(8):
                if font[16 * ord(ch) + r] & (0x80 >> b): det[y + r][x + b] = 1
        x += 8
for x in range(DW): det[0][x] = det[DH - 1][x] = 1
for y in range(DH): det[y][0] = det[y][DW - 1] = 1
dtext(12, 6,  'This panel is drawn pixel for pixel, 1920 x 1080: its letters are 8 x 12 pixels, a quarter the size of')
dtext(12, 20, 'the card\'s. Sharp letters and even patterns: every pixel is shown as it was sent. Blurred, or the fine')
dtext(12, 34, 'patterns banded or shimmering: the picture is being scaled, or pixels are taken on the wrong clock edge.')
# three rows of patterns: lines of 1, 2 and 3 pixels; in each row stripes down, lines across, chequers, dots
for i, n in enumerate((1, 2, 3)):
    y0 = 52 + 24 * i
    dtext(12, y0 + 5, '%d pixel%s' % (n, ' ' if n == 1 else 's'))
    for (x0, kind) in ((96, 'v'), (328, 'h'), (560, 'c'), (792, 'd')):
        for y in range(y0, y0 + 21):
            for x in range(x0, x0 + 216):
                a, b = (x - x0) // n, (y - y0) // n
                det[y][x] = {'v': a & 1, 'h': b & 1, 'c': (a ^ b) & 1, 'd': int(a % 4 == 0 and b % 4 == 0)}[kind]

os.makedirs(out, exist_ok=True)
with open(os.path.join(out, 'detail.mem'), 'w') as o:
    for row in det: o.write('\n'.join('%02x' % sum(row[x + i] << i for i in range(8)) for x in range(0, DW, 8)) + '\n')
with open(os.path.join(out, 'card.mem'), 'w') as o:
    for row in img: o.write('\n'.join('%02x' % b for b in row) + '\n')
with open(os.path.join(out, 'palette.mem'), 'w') as o:
    o.write('\n'.join('%06x' % c for c in pal) + '\n')
try:
    from PIL import Image
    im = Image.new('RGB', (W, H))
    im.putdata([(pal[b] >> 16, (pal[b] >> 8) & 255, pal[b] & 255) for row in img for b in row])
    im = im.resize((4 * W, 4 * H), Image.NEAREST)
    for y in range(DH):
        for x in range(DW): im.putpixel((DX + x, DY + y), (255, 255, 255) if det[y][x] else (0, 0, 0))
    for x in range(4 * W): im.putpixel((x, 0), (255, 255, 255)); im.putpixel((x, 4 * H - 1), (255, 255, 255))
    for y in range(4 * H): im.putpixel((0, y), (255, 255, 255)); im.putpixel((4 * W - 1, y), (255, 255, 255))
    im.save(os.path.join(out, 'card.png'))
except ImportError:
    pass
print('card.mem (%d bytes), palette.mem, detail.mem (%d x %d bits) in %s' % (W * H, DW, DH, out))
