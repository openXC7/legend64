#!/usr/bin/env python3
# See LICENSE for license details.
# check_frame.py <frame.ppm from tb_hdmi_test> <directory with card.mem and palette.mem> [bars]
# The frame the simulation saw at the pins against what hdmi_test_top.sv should make of the card: every pixel.
import sys
ppm, d = sys.argv[1], sys.argv[2]
bars = len(sys.argv) > 3 and sys.argv[3] == 'bars'
card = [int(x, 16) for x in open(d + '/card.mem').read().split()]
det = [int(x, 16) for x in open(d + '/detail.mem').read().split()]
DX, DY, DW, DH = 448, 944, 1024, 128
pal = [int(x, 16) for x in open(d + '/palette.mem').read().split()]
t = open(ppm).read().split()
assert t[:4] == ['P3', '1920', '1080', '255'], t[:4]
v = list(map(int, t[4:]))
assert len(v) == 1920 * 1080 * 3, len(v)
BAR = [0xffffff, 0xffff00, 0x00ffff, 0x00ff00, 0xff00ff, 0xff0000, 0x0000ff, 0x000000]
bad = 0
for y in range(1080):
    for x in range(1920):
        if x in (0, 1919) or y in (0, 1079): want = 0xffffff
        elif bars: want = BAR[x // 240]
        elif DX <= x < DX + DW and DY <= y < DY + DH:
            i = (y - DY) * DW + x - DX
            want = 0xffffff if det[i >> 3] >> (i & 7) & 1 else 0
        else: want = pal[card[(y // 4) * 480 + x // 4]]
        i = 3 * (y * 1920 + x)
        got = v[i] << 16 | v[i + 1] << 8 | v[i + 2]
        if got != want:
            if bad < 5: print('(%d, %d): %06x, should be %06x' % (x, y, got, want))
            bad += 1
print('@@ hdmi-test: picture %s (%d of %d pixels wrong)' % ('PASS' if bad == 0 else 'FAIL', bad, 1920 * 1080))
sys.exit(1 if bad else 0)
