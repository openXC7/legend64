// See LICENSE for license details.
// The boot monitor's side of lowRISC's text display on this board (src/video_periph.sv; in lowRISC's own
// software bare_metal/driver/hid.c): with -DLOWRISC_HID what the monitor sends to the UART is shown on the
// screen as well, 120 columns by 45 rows (the text memory's rows are 128 cells: the last eight are not shown),
// the screen moving up a row at the bottom. The display needs no setting up: it leaves reset with its timing
// (1920 x 1080 at 60 Hz from its own 148.5 MHz clock), its font and its palette.
#ifndef LOWRISC_HID_H
#define LOWRISC_HID_H
#include <stdint.h>
#define HID_TEXT     ((volatile uint64_t *)0x40004000UL)      // four 16-bit cells to a doubleword
#define HID_CELL     ((volatile uint16_t *)0x40004000UL)      // character, colour << 8, background << 12
#define HID_REG(n)   (*(volatile uint64_t *)(0x4000e000UL + 8 * (n)))
#define HID_FONT     ((volatile uint8_t *)0x4000f000UL)       // 16 rows for each of 128 characters, write only
#define HID_XCUR     2
#define HID_YCUR     3
#define HID_STRIDE   128                                       // cells in a row of the text memory
#define HID_COLS     120                                       // of which the screen shows these
#define HID_ROWS     45
#define HID_BLANK    0x0f20
static unsigned hid_x, hid_y;
static void hid_scroll(void) {
  for (unsigned i = 0; i < (HID_ROWS - 1) * HID_STRIDE / 4; i++) HID_TEXT[i] = HID_TEXT[i + HID_STRIDE / 4];
  for (unsigned i = (HID_ROWS - 1) * HID_STRIDE / 4; i < HID_ROWS * HID_STRIDE / 4; i++) HID_TEXT[i] = HID_BLANK * 0x0001000100010001UL;
  hid_y = HID_ROWS - 1;
}
static void hid_putc(int c) {
  if (c == '\r') hid_x = 0;
  else if (c == '\n') { hid_x = 0; hid_y++; }
  else if (c == '\b') { if (hid_x) hid_x--; }
  else if (c >= 0x20 && c < 0x7f) {
    if (hid_x == HID_COLS) { hid_x = 0; hid_y++; }
    if (hid_y == HID_ROWS) hid_scroll();
    HID_CELL[hid_y * HID_STRIDE + hid_x++] = 0x0f00 | c;
  } else return;
  if (hid_y == HID_ROWS) hid_scroll();
  HID_REG(HID_XCUR) = hid_x < HID_COLS ? hid_x : HID_COLS - 1;
  HID_REG(HID_YCUR) = hid_y;
}

// 'v': the graphics. The frame buffer (1920 x 1080 pixels of 32 bits at 0x4080_0000: blue in the low byte, then
// green, then red; it is in the last 8 MiB of the main memory, reached through the register port and not through
// the cache) is written and read back with accesses of every size, then filled with a picture -- red growing
// across the screen, green down it, blue along the diagonal, a white line round the edge -- which is shown for a
// few seconds in place of the text.
#define HID_FB       ((volatile uint8_t *)0x40800000UL)
#define HID_FB_W     1920
#define HID_FB_H     1080
#define HID_MODE     0                                         // register 0: bit 0 shows the graphics
#define HID_PIXEL(x, y) ((uint32_t)(((x) >> 3) << 16 | ((y) >> 3) << 8 | ((((x) + (y)) >> 4) & 0xff)))
static void puts_(const char *s);
static void puthex(uint64_t v, int digits);
static void hid_fb_test(void) {
  volatile uint64_t *q = (volatile uint64_t *)HID_FB;
  volatile uint32_t *w = (volatile uint32_t *)HID_FB;
  volatile uint16_t *h = (volatile uint16_t *)HID_FB;
  volatile uint8_t  *b = HID_FB;
  unsigned bad = 0;
  unsigned long last = (unsigned long)HID_FB_W * HID_FB_H / 2 - 1;
  q[0] = 0x0807060504030201UL; q[1] = 0; q[last] = 0xf8f7f6f5f4f3f2f1UL;
  if (q[0] != 0x0807060504030201UL || q[last] != 0xf8f7f6f5f4f3f2f1UL) bad |= 1;
  if (w[0] != 0x04030201 || w[1] != 0x08070605 || h[1] != 0x0403 || h[3] != 0x0807 || b[0] != 1 || b[5] != 6 || b[7] != 8) bad |= 2;
  b[9] = 0xa9; h[5] = 0xbbaa; w[3] = 0xffeeddcc;
  if (q[1] != 0xffeeddccbbaaa900UL || q[0] != 0x0807060504030201UL) bad |= 4;
  if (b[8 * last + 7] != 0xf8 || w[2 * last] != 0xf4f3f2f1) bad |= 8;
  puts_("  frame buffer: ");
  if (bad) { puts_("FAILED "); puthex(bad, 1); puts_("\n"); return; }
  puts_("OK\n");
  for (unsigned y = 0; y < HID_FB_H; y++)
    for (unsigned x = 0; x < HID_FB_W; x += 2) {
      uint64_t d = (y == 0 || y == HID_FB_H - 1) ? 0x00ffffff00ffffffUL : (uint64_t)HID_PIXEL(x + 1, y) << 32 | HID_PIXEL(x, y);
      if (x == 0) d |= 0xffffff;
      if (x == HID_FB_W - 2) d |= 0xffffffUL << 32;
      q[(y * HID_FB_W + x) / 2] = d;
    }
  HID_REG(HID_MODE) = 1;
#ifndef QUICK
  for (uint64_t t0 = MTIME; MTIME - t0 < (uint64_t)CLOCK_HZ * 4; ) ;
#endif
  HID_REG(HID_MODE) = 0;
}
#endif
