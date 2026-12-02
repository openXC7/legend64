// See LICENSE for license details.
// The boot monitor's side of lowRISC's text display on this board (src/video_periph.sv; in lowRISC's own
// software bare_metal/driver/hid.c): with -DLOWRISC_HID what the monitor sends to the UART is shown on the
// screen as well, 128 columns by 32 rows, the screen moving up a row at the bottom. The display needs no setting
// up: it leaves reset with its timing (1024 x 768 at 70 Hz from a 75 MHz clock), its font and its palette.
#ifndef LOWRISC_HID_H
#define LOWRISC_HID_H
#include <stdint.h>
#define HID_TEXT     ((volatile uint64_t *)0x40004000UL)      // four 16-bit cells to a doubleword
#define HID_CELL     ((volatile uint16_t *)0x40004000UL)      // character, colour << 8, background << 12
#define HID_REG(n)   (*(volatile uint64_t *)(0x4000e000UL + 8 * (n)))
#define HID_FONT     ((volatile uint8_t *)0x4000f000UL)       // 16 rows for each of 128 characters, write only
#define HID_XCUR     2
#define HID_YCUR     3
#define HID_COLS     128
#define HID_ROWS     32
#define HID_BLANK    0x0f20
static unsigned hid_x, hid_y;
static void hid_scroll(void) {
  for (unsigned i = 0; i < (HID_ROWS - 1) * HID_COLS / 4; i++) HID_TEXT[i] = HID_TEXT[i + HID_COLS / 4];
  for (unsigned i = (HID_ROWS - 1) * HID_COLS / 4; i < HID_ROWS * HID_COLS / 4; i++) HID_TEXT[i] = HID_BLANK * 0x0001000100010001UL;
  hid_y = HID_ROWS - 1;
}
static void hid_putc(int c) {
  if (c == '\r') hid_x = 0;
  else if (c == '\n') { hid_x = 0; hid_y++; }
  else if (c == '\b') { if (hid_x) hid_x--; }
  else if (c >= 0x20 && c < 0x7f) {
    if (hid_x == HID_COLS) { hid_x = 0; hid_y++; }
    if (hid_y == HID_ROWS) hid_scroll();
    HID_CELL[hid_y * HID_COLS + hid_x++] = 0x0f00 | c;
  } else return;
  if (hid_y == HID_ROWS) hid_scroll();
  HID_REG(HID_XCUR) = hid_x < HID_COLS ? hid_x : HID_COLS - 1;
  HID_REG(HID_YCUR) = hid_y;
}

// 'v': the graphics. The frame buffer (1024 x 768 bytes at 0x4010_0000, a pixel each) is written and read back
// with accesses of every size, then filled with a picture -- the 256 colours across the screen (three bits of
// red, three of green, two of blue), a white line round the edge -- which is shown for a few seconds in place
// of the text.
#define HID_FB       ((volatile uint8_t *)0x40100000UL)
#define HID_FB_W     1024
#define HID_FB_H     768
#define HID_MODE     0                                         // register 0: bit 0 shows the graphics
#define HID_GPAL     256                                       // register 256 + n: colour n, 0xRRGGBB
static void puts_(const char *s);
static void puthex(uint64_t v, int digits);
static void hid_fb_test(void) {
  volatile uint64_t *q = (volatile uint64_t *)HID_FB;
  volatile uint32_t *w = (volatile uint32_t *)HID_FB;
  volatile uint16_t *h = (volatile uint16_t *)HID_FB;
  volatile uint8_t  *b = HID_FB;
  unsigned bad = 0;
  unsigned long last = (unsigned long)HID_FB_W * HID_FB_H / 8 - 1;
  q[0] = 0x0807060504030201UL; q[1] = 0; q[last] = 0xf8f7f6f5f4f3f2f1UL;
  if (q[0] != 0x0807060504030201UL || q[last] != 0xf8f7f6f5f4f3f2f1UL) bad |= 1;
  if (w[0] != 0x04030201 || w[1] != 0x08070605 || h[1] != 0x0403 || h[3] != 0x0807 || b[0] != 1 || b[5] != 6 || b[7] != 8) bad |= 2;
  b[9] = 0xa9; h[5] = 0xbbaa; w[3] = 0xffeeddcc;
  if (q[1] != 0xffeeddccbbaaa900UL || q[0] != 0x0807060504030201UL) bad |= 4;
  if (b[8 * last + 7] != 0xf8 || w[2 * last] != 0xf4f3f2f1) bad |= 8;
  puts_("  frame buffer: ");
  if (bad) { puts_("FAILED "); puthex(bad, 1); puts_("\n"); return; }
  puts_("OK\n");
  for (unsigned n = 0; n < 256; n++)
    HID_REG(HID_GPAL + n) = ((n >> 5) * 36UL) << 16 | (((n >> 2) & 7) * 36UL) << 8 | (n & 3) * 85UL;
  HID_REG(HID_GPAL + 255) = 0xffffff;
  for (unsigned y = 0; y < HID_FB_H; y++)
    for (unsigned xw = 0; xw < HID_FB_W / 8; xw++) {
      uint64_t d = (y == 0 || y == HID_FB_H - 1) ? ~0UL : ((xw >> 1) & 0x3f) * 0x0404040404040404UL + (((xw & 1) ? 0x0303030302020202UL : 0x0101010100000000UL));
      if (xw == 0) d |= 0xff;
      if (xw == HID_FB_W / 8 - 1) d |= 0xffUL << 56;
      q[y * (HID_FB_W / 8) + xw] = d;
    }
  HID_REG(HID_MODE) = 1;
#ifndef QUICK
  for (uint64_t t0 = MTIME; MTIME - t0 < (uint64_t)CLOCK_HZ * 4; ) ;
#endif
  HID_REG(HID_MODE) = 0;
}
#endif
