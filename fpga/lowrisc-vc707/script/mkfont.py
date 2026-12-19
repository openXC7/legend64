#!/usr/bin/env python3
# See LICENSE for license details.
# src/font.vh, the font memory's contents, from the font lowRISC's software loads into it (`zifu` in
# bare_metal/driver/hid.c, as hid_init does it: twelve rows a character, a pixel to the right):
#   script/mkfont.py ../../bare_metal/driver/hid.c > src/font.vh
import re, sys
s = open(sys.argv[1]).read()
body = s[s.index('char zifu[]'):]
body = re.sub(r'/\*.*?\*/|//[^\n]*', '', body[body.index('{') + 1:body.index('};')], flags=re.S)
z = [int(x, 0) for x in re.findall(r'0[xX][0-9a-fA-F]+|\d+', body)]
assert len(z) == 127 * 12
font = bytearray(2048)
for c in range(127):
    for r in range(12):
        font[16 * c + r] = (0xFC & z[12 * c + r]) >> 1
print("// See LICENSE for license details.")
print("// The font memory's contents: the font lowRISC's software loads (bare_metal/driver/hid.c), made by")
print("// script/mkfont.py. Byte n is row n[3:0] of character n[10:4], the leftmost pixel in bit 7.")
print("localparam [16383:0] FONT = {")
for i in range(63, -1, -1):
    print("    256'h%s%s" % (font[32 * i:32 * i + 32][::-1].hex().upper(), "," if i else ""))
print("};")
