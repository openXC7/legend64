// vplasma: a moving plasma on /dev/fb0 (the lowRISC frame buffer: 1920 x 1080, 32 bits a pixel), each line made
// on its bytes, the four of every pixel at once:  v = wave1[4x + 4a] + wave2[4x + 4b] + c,  where wave1 carries
// a phase of 0, 85 and 170 in the three colour bytes, then  byte = tri(v)  (a triangle wave: v + v, inverted
// when v >= 128, so that the wrap-around of the bytes does not show). By a plain C loop, then by the vector
// extension (vle8, vadd, vmslt, vxor, vmerge, vse8 at LMUL 8 with 128-bit registers: 128 bytes, 32 pixels,
// an instruction, every one of them an operation the unit does a 64-bit word at a time), five seconds each
// in turn, with the frame rate of each written on the screen. Usage: vplasma [seconds, default 60]
// It draws straight into the frame buffer: run it with X stopped, or X redraws over it.
// No C library (the cross library of a recent distribution uses instructions the core does not have):
//   riscv64-linux-gnu-gcc -O2 -march=rv64gc -mabi=lp64d -static -nostdlib -ffreestanding -fno-builtin \
//     -fno-stack-protector -fno-tree-loop-distribute-patterns -o vplasma vplasma.c
#include <linux/fb.h>
#include <stdint.h>
#include <stddef.h>
static long sc(long n, long a, long b, long c, long d, long e, long f) {
  register long a7 __asm__("a7") = n, a0 __asm__("a0") = a, a1 __asm__("a1") = b, a2 __asm__("a2") = c, a3 __asm__("a3") = d, a4 __asm__("a4") = e, a5 __asm__("a5") = f;
  __asm__ volatile("ecall" : "+r"(a0) : "r"(a7), "r"(a1), "r"(a2), "r"(a3), "r"(a4), "r"(a5) : "memory");
  return a0;
}
struct ts { long tv_sec, tv_nsec; };
static size_t slen(const char *s) { size_t n = 0; while (s[n]) n++; return n; }
static void out(const char *s) { sc(64, 1, (long)s, slen(s), 0, 0, 0); }
static char *fmt(char *p, long v) { char b[24]; int i = 0; do b[i++] = '0' + v % 10; while (v /= 10); while (i) *p++ = b[--i]; *p = 0; return p; }
static void outn(long v) { char b[24]; fmt(b, v); out(b); }
static long ms_now(void) { struct ts t; sc(113, 1, (long)&t, 0, 0, 0, 0); return t.tv_sec * 1000 + t.tv_nsec / 1000000; }
static int atoi(const char *s) { int v = 0; while (*s >= '0' && *s <= '9') v = v * 10 + *s++ - '0'; return v; }
void *memset(void *d, int c, size_t n) { uint8_t *p = d; while (n--) *p++ = c; return d; }
static double sine(double x) {            // x in turns
  x -= (long)x; if (x < 0) x += 1; if (x > 0.5) x -= 1; x *= 6.283185307179586;
  double x2 = x * x; return x * (1 - x2 / 6 * (1 - x2 / 20 * (1 - x2 / 42 * (1 - x2 / 72 * (1 - x2 / 110 * (1 - x2 / 156))))));
}

// the line, twice
__attribute__((noipa)) void s_line(uint8_t *d, const uint8_t *a, const uint8_t *b, int c, size_t n) {
  for (size_t i = 0; i < n; i++) { uint8_t v = a[i] + b[i] + c, t = v + v; d[i] = v & 0x80 ? t ^ 0xff : t; }
}
void v_line(uint8_t *d, const uint8_t *a, const uint8_t *b, int c, size_t n);
__asm__(".option push\n.option arch, +v\n.globl v_line\nv_line:\n"
        "1: vsetvli t0, a4, e8, m8, ta, ma\n vle8.v v8, (a1)\n vle8.v v16, (a2)\n vadd.vv v8, v8, v16\n vadd.vx v8, v8, a3\n"
        " vmslt.vx v0, v8, zero\n vadd.vv v16, v8, v8\n vxor.vi v24, v16, -1\n vmerge.vvm v8, v16, v24, v0\n vse8.v v8, (a0)\n"
        " add a0, a0, t0\n add a1, a1, t0\n add a2, a2, t0\n sub a4, a4, t0\n bnez a4, 1b\n ret\n.option pop\n");

static uint8_t *fb; static int W, H, LL;
#define TOP 48                                      // the caption's band
static uint8_t w1[4 * (1920 + 256)], w2[4 * (1920 + 512)], wob[256], vt[768];   // 4 bytes a pixel
static void frame(uint8_t *to, int t, int vec) {
  for (int y = TOP; y < H; y++) {
    const uint8_t *a = w1 + 4 * wob[(y + 3 * t) & 255], *b = w2 + 4 * ((y / 2 + 5 * t + wob[(2 * y - t) & 255]) & 511);
    int c = vt[(y + 2 * t) % 768] + 2 * t;
    if (vec) v_line(to + (size_t)y * LL, a, b, c, 4 * W); else s_line(to + (size_t)y * LL, a, b, c, 4 * W);
  }
}
static const char *glyph(char ch) {                 // 5 x 7
  switch (ch) {
    case '0': return "01110100011001110101110011000101110"; case '1': return "00100011000010000100001000010001110";
    case '2': return "01110100010000100010001000100011111"; case '3': return "11110000010000101110000010000111110";
    case '4': return "00010001100101010010111110001000010"; case '5': return "11111100001111000001000011000101110";
    case '6': return "00110010001000011110100011000101110"; case '7': return "11111000010001000100010000100001000";
    case '8': return "01110100011000101110100011000101110"; case '9': return "01110100011000101111000010001001100";
    case 's': return "00000000000111110000011100000111110"; case 'c': return "00000000000111010000100001000101110";
    case 'a': return "00000000000111000001011111000101111"; case 'l': return "01100001000010000100001000010001110";
    case 'r': return "00000000001011011001100001000010000"; case 'v': return "00000000001000110001100010101000100";
    case 'e': return "00000000000111010001111111000001110"; case 't': return "01000010001110001000010000100100110";
    case 'o': return "00000000000111010001100011000101110"; case 'f': return "00110010010100011100010000100001000";
    case 'p': return "00000000001111010001111101000010000"; case '.': return "00000000000000000000000000110001100";
    case 'x': return "00000000001000101010001000101010001";
    default:  return "00000000000000000000000000000000000";
  }
}
static void caption(const char *s) {               // white on black
  memset(fb, 0, (size_t)LL * TOP);
  for (int x = 16; *s; s++, x += 30) { const char *g = glyph(*s);
    for (int r = 0; r < 7; r++) for (int q = 0; q < 5; q++) if (g[r * 5 + q] == '1') for (int j = 0; j < 5; j++) memset(fb + (size_t)(6 + r * 5 + j) * LL + 4 * (x + q * 5), 0xff, 4 * 5); }
}
static char *rate(char *p, long frames, long ms) { long f10 = frames * 10000 / ms; p = fmt(p, f10 / 10); *p++ = '.'; return fmt(p, f10 % 10); }

static int main_(int argc, char **argv) {
  int secs = argc > 1 ? atoi(argv[1]) : 60;
  int fd = sc(56, -100, (long)"/dev/fb0", 2, 0, 0, 0);
  if (fd < 0) { out("cannot open /dev/fb0\n"); return 1; }
  struct fb_var_screeninfo v; struct fb_fix_screeninfo f;
  if (sc(29, fd, FBIOGET_VSCREENINFO, (long)&v, 0, 0, 0) || sc(29, fd, FBIOGET_FSCREENINFO, (long)&f, 0, 0, 0)) { out("ioctl failed\n"); return 1; }
  W = v.xres; H = v.yres; LL = f.line_length;
  if (v.bits_per_pixel != 32 || W > 1920 || H > 1080 || LL < 4 * W || LL > 4 * 1920) { out("a frame buffer of 32 bits a pixel, 1920 x 1080 at most, wanted\n"); return 1; }
  long m = sc(222, 0, f.smem_len, 3, 1, fd, 0);
  if (m < 0 && m > -4096) { out("mmap failed\n"); return 1; }
  fb = (uint8_t *)m;
  static const uint8_t phase[4] = { 0, 85, 170, 0 };   // the colour bytes apart on the triangle wave; the fourth is unused
  for (int i = 0; i < 1920 + 256; i++) for (int k = 0; k < 4; k++) w1[4 * i + k] = (uint8_t)(64 + 63 * sine(i / 256.0)) + phase[k];
  for (int i = 0; i < 1920 + 512; i++) for (int k = 0; k < 4; k++) w2[4 * i + k] = 64 + 63 * sine(i / 512.0);
  for (int i = 0; i < 256; i++) wob[i] = 128 + 127 * sine(i / 256.0);
  for (int i = 0; i < 768; i++) vt[i] = 64 + 63 * sine(i / 384.0);
  // the two give the same picture? (into memory, three frames)
  static uint8_t ps[1080 * 4 * 1920], pv[1080 * 4 * 1920]; long bad = 0;
  for (int t = 0; t < 3; t++) { frame(ps, t * 37, 0); frame(pv, t * 37, 1); for (long i = (long)TOP * LL; i < (long)H * LL; i++) bad += ps[i] != pv[i]; }
  out("scalar and vector pictures: "); outn(bad); out(" bytes differ\n");
  long tot[2] = {0, 0}, tms[2] = {0, 0}; int t = 0; long end = ms_now() + secs * 1000L; char cap[64], *p;
  for (int vec = 0; ms_now() < end; vec ^= 1) {
    caption(vec ? "vector" : "scalar");
    long t0 = ms_now(), frames = 0, t1 = t0, shown = t0;
    do { frame(fb, t++, vec); frames++; t1 = ms_now();
      if (t1 - shown >= 1000) { p = fmt(cap, 0); p = cap; for (const char *s = vec ? "vector " : "scalar "; *s;) *p++ = *s++; p = rate(p, frames, t1 - t0); for (const char *s = " fps"; *s;) *p++ = *s++; *p = 0; caption(cap); shown = t1; }
    } while (t1 - t0 < 5000 && t1 < end);
    tot[vec] += frames; tms[vec] += t1 - t0;
    out(vec ? "vector: " : "scalar: "); outn(frames); out(" frames in "); outn(t1 - t0); out(" ms = "); rate(cap, frames, t1 - t0); out(cap); out(" a second\n");
  }
  if (tot[0] && tot[1]) { long x10 = tot[1] * tms[0] * 10 / (tot[0] * tms[1]); out("vector / scalar: "); outn(x10 / 10); out("."); outn(x10 % 10); out("\n"); }
  memset(fb, 0, (size_t)LL * H);
  return bad != 0;
}
void start_c(long *sp) { int argc = sp[0]; char **argv = (char **)(sp + 1); sc(93, main_(argc, argv), 0, 0, 0, 0, 0); for (;;) ; }
__asm__(".globl _start\n_start:\n.option push\n.option norelax\nla gp, __global_pointer$\n.option pop\nmv a0, sp\nandi sp, sp, -16\ncall start_c\n");
