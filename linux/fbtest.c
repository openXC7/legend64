// fbtest: a test picture and a moving pattern on /dev/fb0 (the lowRISC frame buffer: 1920 x 1080, a byte a pixel,
// 256 colours). Usage: fbtest [seconds of animation, default 20]
#include <linux/fb.h>
#include <stdint.h>
#include <stddef.h>
// no C library (this machine's is built for more of RISC-V than the core has): the system calls by hand
static long sc(long n, long a, long b, long c, long d, long e, long f) {
  register long a7 __asm__("a7") = n, a0 __asm__("a0") = a, a1 __asm__("a1") = b, a2 __asm__("a2") = c, a3 __asm__("a3") = d, a4 __asm__("a4") = e, a5 __asm__("a5") = f;
  __asm__ volatile("ecall" : "+r"(a0) : "r"(a7), "r"(a1), "r"(a2), "r"(a3), "r"(a4), "r"(a5) : "memory");
  return a0;
}
struct ts { long tv_sec, tv_nsec; };
#define O_RDWR 2
#define PROT_READ 1
#define PROT_WRITE 2
#define MAP_SHARED 1
#define MAP_FAILED ((void *)-1)
#define CLOCK_MONOTONIC 1
static int open(const char *p, int fl) { return sc(56, -100, (long)p, fl, 0, 0, 0); }
static int ioctl(int fd, unsigned long req, void *arg) { return sc(29, fd, req, (long)arg, 0, 0, 0); }
static void *mmap(void *a, size_t len, int prot, int fl, int fd, long off) { long r = sc(222, (long)a, len, prot, fl, fd, off); return (r < 0 && r > -4096) ? MAP_FAILED : (void *)r; }
static void usleep(long us) { struct ts t = { us / 1000000, us % 1000000 * 1000 }; sc(101, (long)&t, 0, 0, 0, 0, 0); }
void *memset(void *d, int c, size_t n) { uint8_t *p = d; while (n--) *p++ = c; return d; }
static size_t slen(const char *s) { size_t n = 0; while (s[n]) n++; return n; }
static void out(const char *s) { sc(64, 1, (long)s, slen(s), 0, 0, 0); }
static void outn(long v) { char b[24]; int i = 23; b[i] = 0; int neg = v < 0; if (neg) v = -v; do b[--i] = '0' + v % 10; while (v /= 10); if (neg) b[--i] = '-'; out(b + i); }
static void outx(unsigned long v) { char b[20]; int i = 19; b[i] = 0; do b[--i] = "0123456789abcdef"[v & 15]; while (v >>= 4); out("0x"); out(b + i); }
static long ms_now(void) { struct ts t; sc(113, CLOCK_MONOTONIC, (long)&t, 0, 0, 0, 0); return t.tv_sec * 1000 + t.tv_nsec / 1000000; }
static int atoi(const char *s) { int v = 0; while (*s >= '0' && *s <= '9') v = v * 10 + *s++ - '0'; return v; }

static uint8_t *fb; static int W, H, LL;
static void px(int x, int y, int c) { if (x >= 0 && x < W && y >= 0 && y < H) fb[y * LL + x] = c; }
static void rect(int x0, int y0, int w, int h, int c) { for (int y = y0; y < y0 + h; y++) if (y >= 0 && y < H) memset(fb + y * LL + x0, c, w); }
// a 5x7 digit/letter, enough for a caption
static const char *glyph(char ch) {
  switch (ch) {
    case '0': return "01110100011001110101110011000101110"; case '1': return "00100011000010000100001000010001110";
    case '2': return "01110100010000100010001000100011111"; case '4': return "00010001100101010010111110001000010";
    case '5': return "11111100001111000001000011000101110"; case '6': return "00110010001000011110100011000101110";
    case '7': return "11111000010001000100010000100001000"; case '8': return "01110100011000101110100011000101110";
    case 'x': return "00000000001000101010001000101010001"; case 'l': return "01100001000010000100001000010001110";
    case 'e': return "00000000000111010001111111000001110"; case 'g': return "00000011111000110001011110000101110";
    case 'n': return "00000000001011011001100011000110001"; case 'd': return "00001000010110110011100011000101111";
    case 'f': return "00110010010100011100010000100001000"; case 'b': return "10000100001011011001100011100110110";
    case 'V': return "10001100011000110001100010101000100"; case 'C': return "01110100011000010000100001000101110";
    default:  return "00000000000000000000000000000000000";
  }
}
static void text(int x, int y, const char *s, int c, int k) {
  for (; *s; s++, x += 6 * k) { const char *g = glyph(*s);
    for (int r = 0; r < 7; r++) for (int q = 0; q < 5; q++) if (g[r * 5 + q] == '1') rect(x + q * k, y + r * k, k, k, c); }
}
static int main_(int argc, char **argv) {
  int secs = argc > 1 ? atoi(argv[1]) : 20;
  int fd = open("/dev/fb0", O_RDWR);
  if (fd < 0) { out("cannot open /dev/fb0\n"); return 1; }
  struct fb_var_screeninfo v; struct fb_fix_screeninfo f;
  if (ioctl(fd, FBIOGET_VSCREENINFO, &v) || ioctl(fd, FBIOGET_FSCREENINFO, &f)) { out("ioctl failed\n"); return 1; }
  W = v.xres; H = v.yres; LL = f.line_length;
  out(f.id); out(": "); outn(W); out("x"); outn(H); out(", "); outn(v.bits_per_pixel); out(" bits a pixel, line "); outn(LL); out(" bytes, "); outn(f.smem_len); out(" bytes at "); outx(f.smem_start); out("\n");
  if (v.bits_per_pixel != 8) { out("8 bits a pixel wanted\n"); return 1; }
  fb = mmap(0, f.smem_len, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  if (fb == MAP_FAILED) { out("mmap failed\n"); return 1; }
  // colours: 0..15 the PC's (left as the console has them), 16..231 a 6x6x6 cube, 232..255 greys
  uint16_t r[256], g[256], b[256]; struct fb_cmap cm = { 16, 240, r, g, b, 0 };
  for (int i = 0; i < 216; i++) { r[i] = (i / 36) * 0x3333; g[i] = (i / 6 % 6) * 0x3333; b[i] = (i % 6) * 0x3333; }
  for (int i = 0; i < 24; i++) r[216 + i] = g[216 + i] = b[216 + i] = i * 0xffff / 23;
  if (ioctl(fd, FBIOPUTCMAP, &cm)) out("FBIOPUTCMAP failed\n");
  #define RGB(R, G, B) (16 + 36 * (R) + 6 * (G) + (B))
  // read-back check of the mapping
  long t0 = ms_now(); memset(fb, 0, (size_t)LL * H); long tfill = ms_now() - t0;
  int bad = 0; for (int i = 0; i < 4096; i++) fb[i * 191 % (LL * H)] = i; for (int i = 4095; i >= 0; i--) if (fb[i * 191 % (LL * H)] != (uint8_t)i) bad++;
  memset(fb, 0, (size_t)LL * H);
  out("clear "); outn(tfill); out(" ms, read-back check: "); outn(bad); out(" wrong of 4096\n");
  // the picture: a one-pixel white frame at the very edge, corner marks, eight colour bars, the colour cube, greys, a grid
  rect(0, 0, W, 1, 255); rect(0, H - 1, W, 1, 255); for (int y = 0; y < H; y++) { px(0, y, 255); px(W - 1, y, 255); }
  static const int bars[8][3] = {{5,5,5},{5,5,0},{0,5,5},{0,5,0},{5,0,5},{5,0,0},{0,0,5},{0,0,0}};
  for (int i = 0; i < 8; i++) rect(32 + i * 120, 32, 120, 160, RGB(bars[i][0], bars[i][1], bars[i][2]));
  for (int i = 0; i < 216; i++) rect(32 + (i % 36) * 26, 208 + (i / 36) * 24, 26, 24, 16 + i);
  for (int i = 0; i < 24; i++) rect(32 + i * 40, 368, 40, 48, 232 + i);
  for (int x = 32; x <= 992; x += 32) for (int y = 432; y <= 560; y++) px(x, y, 255);
  for (int y = 432; y <= 560; y += 32) for (int x = 32; x <= 992; x++) px(x, y, 255);
  for (int x = 32; x < 992; x++) if ((x / 1) & 1) for (int y = 440; y < 456; y++) px(x, y, 255);     // one-pixel stripes
  text(40, 584, "1920x1080x8  legend64 fb", RGB(5, 5, 0), 4);
  // animation: a ball bouncing in the lower band, with the frame rate measured
  int bx = 100, by = 660, dx = 7, dy = 5, R = 28, frames = 0; t0 = ms_now();
  while (ms_now() - t0 < secs * 1000L) {
    rect(bx - R, by - R, 2 * R + 1, 2 * R + 1, 0);
    bx += dx; by += dy;
    if (bx < 8 + R || bx > W - 8 - R) { dx = -dx; bx += 2 * dx; }
    if (by < 630 + R || by > H - 8 - R) { dy = -dy; by += 2 * dy; }
    for (int y = -R; y <= R; y++) for (int x = -R; x <= R; x++) if (x * x + y * y <= R * R) px(bx + x, by + y, RGB(5, (x + R) * 5 / (2 * R), (y + R) * 5 / (2 * R)));
    frames++; usleep(20000);
  }
  outn(frames); out(" frames of animation in "); outn(secs); out(" s\n");
  return 0;
}

void start_c(long *sp) { int argc = sp[0]; char **argv = (char **)(sp + 1); sc(93, main_(argc, argv), 0, 0, 0, 0, 0); for (;;) ; }
__asm__(".globl _start\n_start:\n.option push\n.option norelax\nla gp, __global_pointer$\n.option pop\nmv a0, sp\nandi sp, sp, -16\ncall start_c\n");
