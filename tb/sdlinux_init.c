// See LICENSE for license details.
// Linux's first program on the simulation's card (tb_sd +sdlinux; mkfatimg.py --init=, built -static -nostdlib): reads a megabyte of the kernel's file, writes a file,
// reads it back from the card, and says what it found. No C library.
typedef unsigned long u64; typedef unsigned int u32; typedef unsigned char u8;
static long sc(long n, long a, long b, long c, long d, long e) {
  register long a7 __asm__("a7") = n, a0 __asm__("a0") = a, a1 __asm__("a1") = b, a2 __asm__("a2") = c, a3 __asm__("a3") = d, a4 __asm__("a4") = e;
  __asm__ volatile("ecall" : "+r"(a0) : "r"(a7), "r"(a1), "r"(a2), "r"(a3), "r"(a4) : "memory");
  return a0;
}
static int out = 1;
static void say(const char *s) { int n = 0; while (s[n]) n++; sc(64, out, (long)s, n, 0, 0); }
static void hex(u64 v) { char b[20]; int i; for (i = 0; i < 16; i++) b[i] = "0123456789abcdef"[v >> (60 - 4 * i) & 15]; b[16] = 0; say(b + 8); }
static u8 buf[65536];
static u8 pat(u32 i) { return (u8)(i * 7 + (i >> 9) * 13 + 3); }
void _start_c(void) {
  if (sc(64, 1, (long)"", 0, 0, 0) < 0) {                      // no console was opened for us
    sc(40, (long)"devtmpfs", (long)"/dev", (long)"devtmpfs", 0, 0);
    out = sc(56, -100, (long)"/dev/console", 2, 0, 0);
  }
  say("sdhci-init: started\n");
  long fd = sc(56, -100, (long)"/legend64/image", 0, 0, 0), n; u32 sum = 0, got = 0;
  if (fd < 0) { say("sdhci-init: cannot open the kernel's file "); hex(-fd); say("\n"); }
  else {
    while (got < 1048576 && (n = sc(63, fd, (long)buf, 65536, 0, 0)) > 0) { for (long i = 0; i < n; i++) sum = sum * 31 + buf[i]; got += n; }
    say("sdhci-init: read "); hex(got); say(" bytes, checksum "); hex(sum); say("\n");
    sc(57, fd, 0, 0, 0, 0);
  }
  fd = sc(56, -100, (long)"/t.dat", 01 | 0100 | 01000, 0644, 0);
  if (fd < 0) { say("sdhci-init: cannot make a file "); hex(-fd); say("\n"); }
  else {
    long bad = 0, wr = 0;
    for (u32 o = 0; o < 262144; o += 65536) { for (u32 i = 0; i < 65536; i++) buf[i] = pat(o + i); wr += sc(64, fd, (long)buf, 65536, 0, 0); }
    long e = sc(82, fd, 0, 0, 0, 0);
    sc(223, fd, 0, 0, 4, 0);                                    // (out of the page cache: the next read is the card's)
    sc(57, fd, 0, 0, 0, 0);
    fd = sc(56, -100, (long)"/t.dat", 0, 0, 0);
    sc(223, fd, 0, 0, 4, 0);
    for (u32 o = 0; o < 262144; o += 65536) {
      for (u32 i = 0; i < 65536; i++) buf[i] = 0;
      n = sc(63, fd, (long)buf, 65536, 0, 0);
      for (u32 i = 0; i < 65536; i++) if (n != 65536 || buf[i] != pat(o + i)) bad++;
    }
    sc(57, fd, 0, 0, 0, 0);
    say("sdhci-init: wrote "); hex(wr); say(" bytes (fsync "); hex(e); say("), read back with "); hex(bad); say(bad ? " wrong: FAILED\n" : " wrong: OK\n");
  }
  sc(81, 0, 0, 0, 0, 0);
  say("sdhci-init: done\n");
  for (;;) sc(101, (long)(u64[]){3600, 0}, 0, 0, 0, 0);
}
__asm__(".globl _start\n_start:\n.option push\n.option norelax\nla gp, __global_pointer$\n.option pop\nandi sp, sp, -16\nj _start_c\n");
