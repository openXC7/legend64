/* See LICENSE for license details.
 * gputest: the Lumiere GPU (src/gpu_periph.sv) tried from Linux without a driver: its registers through /dev/mem, and
 * two megabytes of this program's own memory, gathered from pages that lie side by side, for the command ring, the
 * page tables and the data. It starts the firmware, sets up a session, fills and copies in memory and on the screen,
 * checks every byte, and times the same work done by the processor. Run as root, with nothing else using the GPU.
 *   gputest [-n]      -n: leave the screen alone */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <sys/mman.h>

#define GPU_PA 0x40100000ul
#define FB_PA  0x40800000ul
#define FB_LEN 0x7e9000u              /* 1920 x 1080 x 4 */
#define SZ     0x200000ul
enum { RING = 0x10000, FENCE = 0x20000, COMP = 0x21000, PT = 0x30000, DATA = 0x100000 };       /* in the buffer */
enum { VA_DATA = 0x100000, VA_FB = 0x800000 };                                                 /* the GPU's addresses */
enum { MAGIC = 0, VERSION = 4, CAPS = 8, STATUS = 0x10, CTRL = 0x14, FAULT_INFO = 0x18, FAULT_ADDR = 0x1c, RING_LO = 0x24, RING_HI = 0x28,
       RING_SIZE = 0x2c, WPTR = 0x30, RPTR = 0x34, IRQ_STATUS = 0x38, IRQ_ENABLE = 0x3c, FW_CTRL = 0x170, FW_STATUS = 0x174, FW_VERSION = 0x178 };

static volatile uint32_t *g, *fb;
static uint8_t *buf;
static uint64_t pa;
static uint32_t wp, seq;
static int errors;

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }
static void mb(void) { __asm__ volatile("fence iorw, iorw" ::: "memory"); }
static uint32_t rr(int r) { uint32_t v = g[r / 4]; mb(); return v; }
static void wr(int r, uint32_t v) { mb(); g[r / 4] = v; mb(); }
static void put(uint32_t v) { ((volatile uint32_t *)(buf + RING))[wp] = v; wp = (wp + 1) % 16384; }

static int contiguous(void)
{
	int f = open("/proc/self/pagemap", O_RDONLY);
	uint64_t e[SZ / 4096];
	if (f < 0 || pread(f, e, sizeof e, (uintptr_t)buf / 4096 * 8) != sizeof e) return 0;
	close(f);
	for (unsigned i = 0; i < SZ / 4096; i++)
		if (!(e[i] >> 63) || (e[i] & ((1ull << 55) - 1)) != (e[0] & ((1ull << 55) - 1)) + i) return 0;
	uint64_t p = (e[0] & ((1ull << 55) - 1)) * 4096;
	if (!p || (pa && p != pa)) return 0;
	pa = p;
	return 1;
}

/* two megabytes in one piece: many pages, sorted by where they are, and a run of neighbours moved to stand in order */
struct pg { uint64_t pfn; uint8_t *va; };
static int cmp(const void *a, const void *b) { uint64_t x = ((struct pg *)a)->pfn, y = ((struct pg *)b)->pfn; return x < y ? -1 : x > y; }
static void find_memory(void)
{
	enum { N = 32768, W = SZ / 4096 };
	static uint64_t e[N]; static struct pg q[N];
	int f = open("/proc/sys/vm/compact_unevictable_allowed", O_WRONLY);     /* locked pages are then left where they are */
	if (f >= 0) { if (write(f, "0", 1) != 1) perror("compact_unevictable_allowed"); close(f); }
	uint8_t *p = mmap(0, N * 4096ul, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
	if (p == MAP_FAILED || mlock(p, N * 4096ul)) { perror("memory"); return; }
	f = open("/proc/self/pagemap", O_RDONLY);
	if (f < 0 || pread(f, e, sizeof e, (uintptr_t)p / 4096 * 8) != sizeof e) { perror("pagemap"); return; }
	close(f);
	for (int i = 0; i < N; i++) { q[i].pfn = e[i] >> 63 ? e[i] & ((1ull << 55) - 1) : 0; q[i].va = p + i * 4096ul; }
	qsort(q, N, sizeof q[0], cmp);
	for (int i = 0, run = 1; i + 1 < N; i++) {
		run = q[i].pfn && q[i + 1].pfn == q[i].pfn + 1 ? run + 1 : 1;
		if (run < W) continue;
		struct pg *s = &q[i + 2 - W];
		buf = mmap(0, SZ, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
		if (buf == MAP_FAILED) return;
		for (int k = 0; k < W; k++)
			if (mremap(s[k].va, 4096, 4096, MREMAP_MAYMOVE | MREMAP_FIXED, buf + k * 4096ul) == MAP_FAILED) { perror("mremap"); return; }
		memset(buf, 0, SZ);
		if (mlock(buf, SZ) || !contiguous()) pa = 0;
		return;
	}
}

static void die(const char *s)
{
	printf("STOP: %s: STATUS %08x FAULT_INFO %08x FAULT_ADDR %08x RPTR %x WPTR %x FW_STATUS %08x\n", s, rr(STATUS), rr(FAULT_INFO),
	       rr(FAULT_ADDR), rr(RPTR), wp, rr(FW_STATUS));
	wr(CTRL, 1); wr(FW_CTRL, 0);
	printf("FAIL\n");
	exit(1);
}

static double go(const char *what, double limit)
{
	volatile uint32_t *f = (void *)(buf + FENCE);
	double t = now(), d;
	put(0x0633); put((uint32_t)(pa + FENCE)); put((pa + FENCE) >> 32); put(++seq); put(0); put(7);
	wr(WPTR, wp);
	while (*f != seq) if (now() - t > limit) die(what);
	d = now() - t; mb();
	if (rr(FAULT_INFO)) die(what);
	return d;
}
static void fill(uint32_t va, uint32_t n, uint32_t v) { put(0x0543); put(va); put(0); put(n); put(v); }
static void copy(uint32_t s, uint32_t d, uint32_t n) { put(0x0840); put(s); put(0); put(d); put(0); put(n); put(0); put(0); }
static void map(uint32_t va, uint64_t p, uint32_t n, uint32_t pt, uint32_t comp)
{
	put(0x1010); put(1); put(3); put(0); put(va); put(0); put((uint32_t)p); put(p >> 32); put(n); put(0);
	put((uint32_t)(pa + pt)); put((pa + pt) >> 32); put(0x10000); put(0); put((uint32_t)(pa + comp)); put((pa + comp) >> 32);
	go("mapping", 20);
	uint32_t *c = (void *)(buf + comp);
	if (c[0]) { printf("mapping %x: status %u, needs %u bytes\n", va, c[0], c[2]); die("mapping refused"); }
}
static void check(const char *s, volatile uint32_t *p, uint32_t n, uint32_t v)
{
	unsigned bad = 0, first = 0;
	for (uint32_t i = 0; i < n / 4; i++) if (p[i] != v) { if (!bad++) first = i; }
	if (bad) { errors++; printf("  ERROR %s: %u of %u words wrong, the first at %u: %08x, not %08x\n", s, bad, n / 4, first, p[first], v); }
}
static void rate(const char *s, uint32_t n, double t) { printf("%-34s %8u bytes %9.3f ms %8.2f MB/s\n", s, n, t * 1e3, n / t * 1e-6); }

int main(int argc, char **argv)
{
	int screen = !(argc > 1 && !strcmp(argv[1], "-n")), m = open("/dev/mem", O_RDWR | O_SYNC);
	setvbuf(stdout, NULL, _IOLBF, 0);
	if (m < 0) { perror("/dev/mem"); return 1; }
	g = mmap(0, 0x20000, PROT_READ | PROT_WRITE, MAP_SHARED, m, GPU_PA);
	fb = mmap(0, FB_LEN, PROT_READ | PROT_WRITE, MAP_SHARED, m, FB_PA);
	if (g == MAP_FAILED || fb == MAP_FAILED) { perror("mmap"); return 1; }
	find_memory();
	if (!pa) { printf("no two megabytes in one piece: nothing tried\n"); return 1; }
	printf("memory at %llx\n", (unsigned long long)pa);
	printf("MAGIC %08x VERSION %08x CAPS %08x STATUS %08x\n", rr(MAGIC), rr(VERSION), rr(CAPS), rr(STATUS));
	if (rr(MAGIC) != 0x47484349) { printf("no GPU in this bitstream\n"); return 1; }


	wr(FW_CTRL, 0); wr(CTRL, 1);
	for (int i = 0; i < 100000 && (rr(CTRL) & 1); i++);
	wr(RING_LO, (uint32_t)(pa + RING)); wr(RING_HI, (pa + RING) >> 32); wr(RING_SIZE, 0x10000);
	wr(IRQ_STATUS, 0x7f); wr(IRQ_ENABLE, 0);
	double t = now();
	wr(FW_CTRL, 2);
	while ((rr(FW_STATUS) & 0xff09) != 0x0201) if (now() - t > 5) die("the firmware does not start");
	printf("firmware %08x started in %.1f ms\n", rr(FW_VERSION), (now() - t) * 1e3);
	wr(CTRL, 2);
	printf("fence: %.1f us\n", go("fence", 2) * 1e6);
	put(0x0618); put(0); put((uint32_t)(pa + PT)); put((pa + PT) >> 32); put(0x1000); put(0);
	put(0x0612); put(1); put(0); put((uint32_t)(pa + PT + 0x1000)); put((pa + PT + 0x1000) >> 32); put(0x1000);
	put(0x0214); put(1);
	go("MMU and session", 20);
	map(VA_DATA, pa + DATA, 0x100000, 0x40000, COMP);
	printf("MMU, session and mapping done\n");

	volatile uint32_t *a = (void *)(buf + DATA), *b = (void *)(buf + DATA + 0x80000);
	static const uint32_t sizes[] = { 64, 4096, 65536, 0x7fff0 };
	for (unsigned i = 0; i < 4; i++) {
		uint32_t n = sizes[i], v = 0xc0de0000 + i;
		memset((void *)a, 0x11, 0x100000); mb();
		fill(VA_DATA, n, v); rate("memory fill, GPU", n, go("fill", 60)); check("fill", a, n, v); check("after the fill", a + n / 4, 16, 0x11111111);
		for (uint32_t k = 0; k < n / 4; k++) a[k] = k * 0x01000193u;
		mb();
		copy(VA_DATA, VA_DATA + 0x80000, n); rate("memory copy, GPU", n, go("copy", 60));
		unsigned bad = 0;
		for (uint32_t k = 0; k < n / 4; k++) bad += b[k] != k * 0x01000193u;
		if (bad) { errors++; printf("  ERROR copy: %u words wrong\n", bad); }
		check("after the copy", b + n / 4, 4, 0x11111111);
		t = now(); memcpy((void *)b, (void *)a, n); mb(); rate("memory copy, processor", n, now() - t);
	}
	if (screen) {
		int c = open("/dev/tty1", O_WRONLY);                  /* the console's cursor would be in the picture */
		if (c >= 0) { if (write(c, "\033[?25l", 6) != 6) perror("tty1"); close(c); }
		static const uint32_t col[8] = { 0xffffff, 0xffff00, 0x00ffff, 0x00ff00, 0xff00ff, 0xff0000, 0x0000ff, 0x202020 };
		const uint32_t band = 135 * 7680;
		map(VA_FB, FB_PA, FB_LEN, 0x50000, COMP + 0x100);
		for (int i = 0; i < 8; i++) fill(VA_FB + i * band, band, col[i]);
		rate("screen, eight bands, GPU", FB_LEN & ~0xfffu, go("bands", 120));
		for (int i = 0; i < 8; i++) check("band", fb + i * (band / 4), band, col[i]);
		sleep(5);
		copy(VA_FB, VA_FB + 4 * band, 4 * band); rate("top half to bottom half, GPU", 4 * band, go("screen copy", 120));
		for (int i = 0; i < 4; i++) check("copied band", fb + (4 + i) * (band / 4), band, col[i]);
		t = now(); for (uint32_t k = 0; k < band / 8; k++) ((volatile uint64_t *)fb)[k] = 0x0040804000408040ull; mb(); rate("screen fill, processor", band, now() - t);
	}
	if (!contiguous()) { errors++; printf("ERROR the memory was moved during the test\n"); }
	wr(CTRL, 1); wr(FW_CTRL, 0);
	printf("%s: %d errors\n", errors ? "FAIL" : "PASS", errors);
	return errors != 0;
}
