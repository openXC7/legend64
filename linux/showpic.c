// showpic: a picture on /dev/fb0 (the lowRISC frame buffer: 1920 x 1080; 32 bits a pixel, or a byte and 256
// colours on the bitstreams that had that).
//   showpic <file from script/mkpic.py> [seconds]
// The file is 256 colours of three bytes (red, green, blue) and then the screen's rows of a byte a pixel
// (mkpic.py's first kind), or, for 32 bits a pixel, the screen's rows of three bytes a pixel (red, green, blue:
// mkpic.py ... rgb). While the picture is
// shown the console does not draw on the screen (the virtual terminal is put in its graphics mode); after the
// seconds given, or when the program is ended (Ctrl-C, kill), the console and its colours are put back. Without
// a number of seconds it stays until it is ended.
#include <fcntl.h>
#include <linux/fb.h>
#include <linux/kd.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

static volatile sig_atomic_t stop;
static void on_signal(int s) { (void)s; stop = 1; }

int main(int argc, char **argv) {
  if (argc < 2) { fprintf(stderr, "usage: showpic <file> [seconds]\n"); return 2; }
  int fb = open("/dev/fb0", O_RDWR);
  if (fb < 0) { perror("/dev/fb0"); return 1; }
  struct fb_var_screeninfo v; struct fb_fix_screeninfo f;
  if (ioctl(fb, FBIOGET_VSCREENINFO, &v) || ioctl(fb, FBIOGET_FSCREENINFO, &f)) { perror("ioctl"); return 1; }
  if (v.bits_per_pixel != 8 && v.bits_per_pixel != 32) { fprintf(stderr, "a frame buffer of 8 or 32 bits a pixel wanted\n"); return 1; }
  int deep = v.bits_per_pixel == 32;
  size_t n = (size_t)v.xres * v.yres * (deep ? 3 : 1);
  unsigned char pal[768], *pic = malloc(n);
  FILE *in = fopen(argv[1], "rb");
  if (!in || !pic || (!deep && fread(pal, 1, 768, in) != 768) || fread(pic, 1, n, in) != n) {
    fprintf(stderr, "%s: not a picture of %u x %u\n", argv[1], v.xres, v.yres); return 1;
  }
  fclose(in);
  unsigned char *scr = mmap(0, f.smem_len, PROT_READ | PROT_WRITE, MAP_SHARED, fb, 0);
  if (scr == MAP_FAILED) { perror("mmap"); return 1; }
  __u16 r[256], g[256], b[256], r0[256], g0[256], b0[256];
  struct fb_cmap cm = { 0, 256, r, g, b, 0 }, old = { 0, 256, r0, g0, b0, 0 };
  int have_old = !ioctl(fb, FBIOGETCMAP, &old);
  for (int i = 0; i < 256; i++) { r[i] = pal[3 * i] * 257; g[i] = pal[3 * i + 1] * 257; b[i] = pal[3 * i + 2] * 257; }
  int tty = open("/dev/tty0", O_RDWR);
  signal(SIGINT, on_signal); signal(SIGTERM, on_signal); signal(SIGHUP, SIG_IGN);
  if (tty >= 0) ioctl(tty, KDSETMODE, KD_GRAPHICS);
  // (the console may have scrolled the screen round: the picture is drawn from the memory's first line)
  struct fb_var_screeninfo pan = v; pan.yoffset = 0; pan.vmode |= FB_VMODE_YWRAP;
  int panned = v.yoffset != 0 && !ioctl(fb, FBIOPAN_DISPLAY, &pan);
  if (!deep) {
    if (ioctl(fb, FBIOPUTCMAP, &cm)) perror("FBIOPUTCMAP");
    for (unsigned y = 0; y < v.yres; y++) memcpy(scr + (size_t)y * f.line_length, pic + (size_t)y * v.xres, v.xres);
  } else
    for (unsigned y = 0; y < v.yres; y++) {             // two pixels to a doubleword store
      unsigned long *row = (unsigned long *)(scr + (size_t)y * f.line_length);
      const unsigned char *p = pic + (size_t)y * v.xres * 3;
      for (unsigned x = 0; x < v.xres; x += 2, p += 6)
        row[x / 2] = (unsigned long)(p[3] << 16 | p[4] << 8 | p[5]) << 32 | (unsigned long)(p[0] << 16 | p[1] << 8 | p[2]);
    }
  long left = argc > 2 ? atol(argv[2]) * 10 : -1;
  while (!stop && left != 0) { usleep(100000); if (left > 0) left--; }
  memset(scr, 0, (size_t)v.yres * f.line_length);
  if (have_old && !deep) ioctl(fb, FBIOPUTCMAP, &old);
  if (panned) { v.vmode |= FB_VMODE_YWRAP; ioctl(fb, FBIOPAN_DISPLAY, &v); }
  if (tty >= 0) ioctl(tty, KDSETMODE, KD_TEXT);
  return 0;
}
