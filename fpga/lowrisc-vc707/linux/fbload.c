// fbload: for the frame buffer in the main memory (src/fb_ddr.sv; through /dev/mem, so as root).
// fbload <mem|memrd|fbread|fbwrite|idle> <seconds> [settings, hex: 3:0 reads at once, bit 4 apart, 11:8 gap]: one kind of load at a time, with the frame buffer's late-line count before and after
#include <fcntl.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/mman.h>
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }
int main(int argc, char **argv) {
  if (argc < 3) return 2;
  int fd = open("/dev/mem", O_RDWR | O_SYNC); if (fd < 0) { perror("/dev/mem"); return 1; }
  volatile uint64_t *fb = mmap(0, 0x800000, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0x40800000); if (fb == MAP_FAILED) { perror("mmap"); return 1; }
  volatile uint64_t *st = fb + 0x7fffc0 / 8;
  if (argc > 3) { st[5] = strtoul(argv[3], 0, 16); struct timespec ts = {0, 100000000}; nanosleep(&ts, 0); }
  uint64_t c0 = st[6] >> 32;
  uint64_t u0 = st[0], f0 = st[1], w0 = st[2]; double t0 = now(), secs = atof(argv[2]); long n = 0;
  size_t big = 32 << 20; char *a = malloc(big), *b = malloc(big); memset(a, 1, big); memset(b, 2, big);
  uint64_t sum = 0;
  while (now() - t0 < secs) {
    if (!strcmp(argv[1], "mem")) { memcpy(a, b, big); memcpy(b, a, big); n += 2 * big; }
    else if (!strcmp(argv[1], "memrd")) { for (size_t i = 0; i < big; i += 64) sum += a[i] + b[i]; n += 2 * big; }
    else if (!strcmp(argv[1], "fbread")) { for (int i = 0; i < 960 * 100; i++) sum += fb[960 * 400 + i]; n += 960 * 100 * 8; }
    else if (!strcmp(argv[1], "fbwrite")) { for (int k = 0; k < 8; k++) for (int i = 0; i < 960 * 4; i++) fb[960 * 1076 + i] = 0; n += 960 * 4 * 8 * 8; }
    else { struct timespec ts = {0, 100000000}; nanosleep(&ts, 0); }
  }
  double dt = now() - t0;
  printf("%-8s set %03lx %5.1f s, %6.2f MB/s: FRAMES CHANGED +%lu of %.0f, late scan lines +%lu, flushes +%lu\n", argv[1], st[5], dt, n / dt / 1e6, (st[6] >> 32) - c0, (st[1] - f0) / 1080.0, st[0] - u0, st[2] - w0);
  return 0;
}
