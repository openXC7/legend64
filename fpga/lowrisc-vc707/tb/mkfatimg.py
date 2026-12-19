#!/usr/bin/env python3
# See LICENSE for license details.
"""A card image for the simulation of the monitor's start from the SD card: a partition table, one FAT partition
made by mkfs.vfat, and in it LEGEND64/{FW_JUMP.BIN, IMAGE, LEGEND64.DTB} put there by this script -- with long
name entries before the short ones, a deleted entry, the kernel's clusters in three separate runs and the
directory itself more than a cluster long, so that the reader's chains are followed.
  mkfatimg.py <out.img> <fw_jump.bin> <dtb> [--fat32]     prints the checksums the payload should report
  ... [--kernel=<Image>] [--init=<program>]    a real kernel in place of the made-up one, and a program as
                                               SBIN/INIT beside an empty DEV: a root for Linux (tb_sd +sdlinux)"""
import struct, subprocess, sys, os, tempfile
out, fw, dtb = sys.argv[1:4]
fat32 = '--fat32' in sys.argv
start = 64
psecs = 80000 if fat32 else 30000
with tempfile.NamedTemporaryFile(delete=False) as t: part = t.name
with open(part, 'wb') as f: f.truncate(psecs * 512)
subprocess.run(['/usr/sbin/mkfs.vfat', '-F', '32' if fat32 else '16', '-s', '1' if fat32 else '4', '-n', 'BOOT', part], check=True, stdout=subprocess.DEVNULL)
p = bytearray(open(part, 'rb').read()); os.unlink(part)
spc = p[13]; rsvd = struct.unpack_from('<H', p, 14)[0]; nfat = p[16]; rootent = struct.unpack_from('<H', p, 17)[0]
fatsz = struct.unpack_from('<H', p, 22)[0] or struct.unpack_from('<I', p, 36)[0]
fat0 = rsvd * 512; rootsec = rsvd + nfat * fatsz; data = rootsec + (rootent * 32 + 511) // 512
free = [3 if fat32 else 2]                      # next free cluster (FAT32: 2 is the root directory)
def setfat(c, v):
    for k in range(nfat):
        o = fat0 + k * fatsz * 512
        if fat32: struct.pack_into('<I', p, o + 4 * c, v)
        else: struct.pack_into('<H', p, o + 2 * c, v & 0xffff)
EOC = 0x0fffffff
def alloc(n, gap=0):
    cs = []
    for i in range(n):
        cs.append(free[0]); free[0] += 1
        if gap and i % gap == gap - 1: free[0] += 3          # leave holes: the chain is not one run
    for a, b in zip(cs, cs[1:] + [EOC]): setfat(a, b)
    return cs
def put(cs, blob):
    for i, c in enumerate(cs):
        o = (data + (c - 2) * spc) * 512
        chunk = blob[i * spc * 512:(i + 1) * spc * 512]
        p[o:o + len(chunk)] = chunk
def short(name, attr, cl, size):
    return name.encode() + bytes([attr]) + bytes(8) + struct.pack('<H', cl >> 16) + bytes(4) + struct.pack('<HI', cl & 0xffff, size)
def lfn(text):                                   # one long-name entry (not a valid checksum: only to be skipped)
    u = (text + '\0').encode('utf-16le').ljust(26, b'\xff')[:26]
    return bytes([0x41]) + u[0:10] + bytes([0x0f, 0, 0x55]) + u[10:22] + bytes(2) + u[22:26]
def store(blob, gap=0):
    cs = alloc(max(1, (len(blob) + spc * 512 - 1) // (spc * 512)), gap); put(cs, blob); return cs[0]
fwb = open(fw, 'rb').read(); dtbb = open(dtb, 'rb').read()
opt = dict(a[2:].split('=', 1) for a in sys.argv[4:] if '=' in a)
if 'kernel' in opt:
    k = bytearray(open(opt['kernel'], 'rb').read()); klen = len(k)
else:
    klen = 150001
    k = bytearray((i * 37 + (i >> 9) * 11 + 5) & 255 for i in range(klen))
    struct.pack_into('<Q', k, 0x10, klen); struct.pack_into('<I', k, 0x38, 0x05435352)
ents = b''
for i in range(spc * 16 + 3): ents += short('FILL%04d   ' % i, 0x20, 0, 0)       # pushes the wanted entries past the first cluster
ents += bytes([0xe5]) + short('IMAGE      ', 0x20, 0, 0)[1:]                      # a deleted one of the same name
ents += lfn('Image') + short('IMAGE      ', 0x20, store(bytes(k), gap=7), klen)
ents += lfn('fw_jump.bin') + short('FW_JUMP BIN', 0x20, store(fwb), len(fwb))
ents += lfn('legend64.dtb') + short('LEGEND64DTB', 0x20, store(dtbb, gap=1), len(dtbb))
dircl = alloc((len(ents) + 64 + spc * 512 - 1) // (spc * 512), gap=1)
put(dircl, short('.          ', 0x10, dircl[0], 0) + short('..         ', 0x10, 0, 0) + ents)
rootents = lfn('legend64') + short('LEGEND64   ', 0x10, dircl[0], 0)
if 'init' in opt:
    blob = open(opt['init'], 'rb').read()
    sb = alloc(1); put(sb, short('.          ', 0x10, sb[0], 0) + short('..         ', 0x10, 0, 0) + short('INIT       ', 0x20, store(blob), len(blob)))
    dv = alloc(1); put(dv, short('.          ', 0x10, dv[0], 0) + short('..         ', 0x10, 0, 0))
    rootents += short('SBIN       ', 0x10, sb[0], 0) + short('DEV        ', 0x10, dv[0], 0)
ro = (data * 512) if fat32 else rootsec * 512     # FAT32: cluster 2
while p[ro] not in (0, 0xe5): ro += 32            # after the volume label
p[ro:ro + len(rootents)] = rootents
mbr = bytearray(512)
mbr[446:462] = bytes([0, 0, 0, 0, 0x0c if fat32 else 0x06, 0, 0, 0]) + struct.pack('<II', start, psecs)
mbr[510:512] = b'\x55\xaa'
with open(out, 'wb') as f:
    f.write(mbr); f.write(bytes((start - 1) * 512)); f.write(p)
def s31(b):
    s = 0
    for x in b: s = (s * 31 + x) & 0xffffffff
    return s
print('payload: a1 86000000 kernel %08x %08x dtb %08x %08x' % (klen, s31(k), len(dtbb), s31(dtbb)))
