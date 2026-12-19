// See LICENSE for license details.
// What the simulation's card holds as LEGEND64/FW_JUMP.BIN: started by the monitor at 0x8000_0000 with the
// device tree's address, it says what it finds where the kernel and the device tree were to be loaded.
#include <stdint.h>
#define REG8(a)  (*(volatile uint8_t *)(a))
static void putch(int c) { if (c == '\n') putch('\r'); while (!(REG8(0x10000005) & 0x20)) ; REG8(0x10000000) = c; }
static void puts_(const char *s) { while (*s) putch(*s++); }
static void puthex(uint64_t v, int d) { for (int i = d - 1; i >= 0; i--) putch("0123456789abcdef"[(v >> (4 * i)) & 15]); }
static uint32_t sum(const uint8_t *p, uint32_t n) { uint32_t s = 0; while (n--) s = s * 31 + *p++; return s; }
void payload(uint64_t a0, uint64_t a1) {
  const uint8_t *k = (const uint8_t *)0x80200000UL, *d = (const uint8_t *)a1;
  uint32_t klen = k[0x10] | k[0x11] << 8 | k[0x12] << 16 | (uint32_t)k[0x13] << 24;
  uint32_t dlen = (uint32_t)d[4] << 24 | d[5] << 16 | d[6] << 8 | d[7];
  puts_("\npayload: a1 "); puthex(a1, 8); puts_(" kernel "); puthex(klen, 8); putch(' '); puthex(sum(k, klen), 8);
  puts_(" dtb "); puthex(dlen, 8); putch(' '); puthex(sum(d, dlen), 8); puts_(" after "); puthex(k[klen], 2); puthex(d[dlen], 2); putch('\n');
  for (;;) ;
}
