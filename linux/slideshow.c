// slideshow: pictures in turn on /dev/fb0 (the lowRISC frame buffer: 1920 x 1080, 32 bits a pixel).
//   slideshow <seconds each> <slide> ...        (slides from script/mkslides.py; round and round until ended)
// While it runs the console does not draw on the screen and the screen's scrolling is put to nought; both are
// put back when it is ended (Ctrl-C, kill).
#include <fcntl.h>
#include <linux/fb.h>
#include <linux/kd.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

static volatile sig_atomic_t stop;
static void on_signal(int s) { (void)s; stop = 1; }
static unsigned char *scr; static struct fb_var_screeninfo v; static struct fb_fix_screeninfo f;

static void black(unsigned y0, unsigned y1, unsigned x0, unsigned x1) {      // rows y0..y1-1, columns x0..x1-1
  for (unsigned y = y0; y < y1; y++) memset(scr + (size_t)y * f.line_length + 4 * x0, 0, 4 * (size_t)(x1 - x0));
}
// a slide: its pieces drawn, and what is around them made black (the picture before is never all gone at once)
static int show(const char *name) {
  FILE *in = fopen(name, "rb"); unsigned char h[8]; unsigned n, done_y = 0;
  if (!in || fread(h, 1, 6, in) != 6 || memcmp(h, "LRS1", 4)) { fprintf(stderr, "%s: not a slide\n", name); if (in) fclose(in); return 1; }
  n = h[4] | h[5] << 8;
  unsigned char *row = malloc(3 * v.xres);
  for (unsigned i = 0; i < n && !stop; i++) {
    if (fread(h, 1, 8, in) != 8) break;
    unsigned x = h[0] | h[1] << 8, y = h[2] | h[3] << 8, w = h[4] | h[5] << 8, ht = h[6] | h[7] << 8;
    if (x + w > v.xres || y + ht > v.yres || y < done_y) break;                 // (pieces come from the top down)
    black(done_y, y, 0, v.xres);
    for (unsigned r = 0; r < ht; r++) {
      if (fread(row, 3, w, in) != w) { ht = r; break; }
      uint32_t *d = (uint32_t *)(scr + (size_t)(y + r) * f.line_length);
      for (unsigned c = 0; c < x; c++) d[c] = 0;
      for (unsigned c = 0; c < w; c++) d[x + c] = row[3 * c] << 16 | row[3 * c + 1] << 8 | row[3 * c + 2];
      for (unsigned c = x + w; c < v.xres; c++) d[c] = 0;
    }
    done_y = y + ht;
  }
  black(done_y, v.yres, 0, v.xres);
  free(row); fclose(in); return 0;
}

int main(int argc, char **argv) {
  if (argc < 3) { fprintf(stderr, "usage: slideshow <seconds each> <slide> ...\n"); return 2; }
  int fb = open("/dev/fb0", O_RDWR);
  if (fb < 0) { perror("/dev/fb0"); return 1; }
  if (ioctl(fb, FBIOGET_VSCREENINFO, &v) || ioctl(fb, FBIOGET_FSCREENINFO, &f)) { perror("ioctl"); return 1; }
  if (v.bits_per_pixel != 32) { fprintf(stderr, "a frame buffer of 32 bits a pixel wanted\n"); return 1; }
  scr = mmap(0, f.smem_len, PROT_READ | PROT_WRITE, MAP_SHARED, fb, 0);
  if (scr == MAP_FAILED) { perror("mmap"); return 1; }
  int tty = open("/dev/tty0", O_RDWR), secs = atoi(argv[1]);
  signal(SIGINT, on_signal); signal(SIGTERM, on_signal); signal(SIGHUP, SIG_IGN);
  if (tty >= 0) ioctl(tty, KDSETMODE, KD_GRAPHICS);
  struct fb_var_screeninfo pan = v; pan.yoffset = 0; pan.vmode |= FB_VMODE_YWRAP;
  int panned = v.yoffset != 0 && !ioctl(fb, FBIOPAN_DISPLAY, &pan);
  for (int i = 2; !stop; i = i + 1 < argc ? i + 1 : 2) {
    if (show(argv[i]) && argc == 3) break;
    for (int t = 0; t < secs * 10 && !stop; t++) usleep(100000);
  }
  black(0, v.yres, 0, v.xres);
  if (panned) { v.vmode |= FB_VMODE_YWRAP; ioctl(fb, FBIOPAN_DISPLAY, &v); }
  if (tty >= 0) ioctl(tty, KDSETMODE, KD_TEXT);
  return 0;
}
