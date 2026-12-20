/* See LICENSE for license details.
 * gputri: shading by the Lumiere GPU, from Linux without a driver (rmmod ghci first; the rest is gputest's): a triangle
 * with a colour at each corner, through the vertex fetch, a vertex and a fragment program, the rasteriser and the
 * pixel output. First 256 x 256 in memory, every pixel compared with the same worked out here; then on the screen, and
 * turning. The programs (gsi1asm.py's output): the vertex program passes on the position and the colour; the fragment
 * program sums the three corners' colours by the pixel's barycentric coordinates. */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <math.h>
#include <sys/mman.h>

#define GPU_PA 0x40100000ul
#define FB_PA  0x40800000ul
#define FB_LEN 0x7e9000u              /* 1920 x 1080 x 4 */
#define SZ     0x200000ul
enum { RING = 0x10000, FENCE = 0x20000, COMP = 0x21000, PT = 0x30000, DATA = 0x100000 };       /* in the buffer */
enum { VA_DATA = 0x100000, VA_FB = 0x800000 };                                                 /* the GPU's addresses */
enum { MAGIC = 0, VERSION = 4, CAPS = 8, STATUS = 0x10, CTRL = 0x14, FAULT_INFO = 0x18, FAULT_ADDR = 0x1c, RING_LO = 0x24, RING_HI = 0x28,
       RING_SIZE = 0x2c, WPTR = 0x30, RPTR = 0x34, IRQ_STATUS = 0x38, IRQ_ENABLE = 0x3c, FW_CTRL = 0x170, FW_STATUS = 0x174, FW_VERSION = 0x178 };

/* the vertex program: exp position, exp colour; the fragment program: lda, fmul, fmadd, fmadd for each of r g b a, exp */
static const uint32_t vs_code[] = {
	0x0000402b, 0x00000000, 0x001040ab, 0x00000000, 0x0020412b, 0x00000000, 0x003041ab, 0x00000000,
	0x0040482b, 0x00000000, 0x005048ab, 0x00000000, 0x0060492b, 0x00000000, 0x007049ab, 0x00000000,
	0x0000700b, 0x00000000,
};
static const uint32_t fs_code[] = {
	0x0100552b, 0x00000000, 0x011055ab, 0x00000000, 0x0120562b, 0x00000000, 0x10a00853, 0x00000000,
	0x80b08843, 0x00000000, 0x80c10843, 0x00000000, 0x0140552b, 0x00000000, 0x015055ab, 0x00000000,
	0x0160562b, 0x00000000, 0x10a008d3, 0x00000000, 0x88b088c3, 0x00000000, 0x88c108c3, 0x00000000,
	0x0180552b, 0x00000000, 0x019055ab, 0x00000000, 0x01a0562b, 0x00000000, 0x10a00953, 0x00000000,
	0x90b08943, 0x00000000, 0x90c10943, 0x00000000, 0x01c0552b, 0x00000000, 0x01d055ab, 0x00000000,
	0x01e0562b, 0x00000000, 0x10a009d3, 0x00000000, 0x98b089c3, 0x00000000, 0x98c109c3, 0x00000000,
	0x1100402b, 0x00000000, 0x111040ab, 0x00000000, 0x1120412b, 0x00000000, 0x113041ab, 0x00000000,
	0x0000700b, 0x00000000,
};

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
	if (wp > 16384 - 256) while (wp) put(0x0100);          /* no packet may cross the ring's end: NOPs to it */
	return d;
}
static void fill(uint32_t va, uint32_t n, uint32_t v) { put(0x0543); put(va); put(0); put(n); put(v); }
static void copy(uint32_t s, uint32_t d, uint32_t n) { put(0x0840); put(s); put(0); put(d); put(0); put(n); put(0); put(0); }
static void map(uint32_t va, uint64_t p, uint32_t n, uint32_t pt, uint32_t comp)
{
	put(0x1010); put(1); put(7); put(0); put(va); put(0); put((uint32_t)p); put(p >> 32); put(n); put(0);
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

enum { VS = 0x80000, FS = 0x80400, PSO = 0x81000, RP = 0x81100, VB = 0x82000 };     /* in DATA */
static void putf(float f) { union { float f; uint32_t u; } x = { f }; put(x.u); }
static void setup(void)
{
	uint32_t *p = (void *)(buf + DATA + PSO);
	memcpy(buf + DATA + VS, vs_code, sizeof vs_code); memcpy(buf + DATA + FS, fs_code, sizeof fs_code);
	memset(p, 0, 128);
	p[0] = VA_DATA + VS; p[2] = VA_DATA + FS;
	p[8] = 3 | 0xf << 12;                                 /* triangles, all samples */
	p[9] = 1 << 6;                                        /* no culling; lines of width 1 */
	p[10] = 7 << 2;                                       /* no depth test */
	p[11] = 0xfu << 27 | 1 << 1 | 1 << 14;                /* no blending, all four components written */
	p[13] = 8 | 24 << 8 | 1 << 24;                        /* registers used, one varying of four words */
	p[16] = 0x6c; p[17] = 0x6c | 16 << 13;                /* position and colour: R32G32B32A32_SFLOAT */
}
/* draws n vertices (8 floats each, from vertex `first' of VB) on the image at va, w x h, `pitch' bytes to a row */
static void draw(uint32_t va, int w, int h, int pitch, int first, int n)
{
	uint32_t *r = (void *)(buf + DATA + RP);
	memset(r, 0, 192);
	r[0] = va; r[2] = pitch; r[3] = 0x28;                 /* B8G8R8A8_UNORM, loaded and stored */
	r[0x8c / 4] = (2 | 1 << 2 | 2 << 4 | 1 << 6) << 8;    /* no depth or stencil */
	r[0xa0 / 4] = w | h << 16; r[0xa4 / 4] = 1 | 1 << 16;
	put(0x0431); put(0x3f); put(0x3f); put(0x3f);      /* barrier: the programs and tables are new */
	put(0x0a2b); put(VA_DATA + RP); put(0); put(0); put(w | h << 16); put(0); put(0); put(0); put(0); put(0);
	put(0x0724); putf(0); putf(0); putf(w); putf(h); putf(0); putf(1);
	put(0x0525); put(0); put(0); put(w); put(h);
	put(0x0320); put(VA_DATA + PSO); put(0);
	put(0x0621); put(1 << 16); put(VA_DATA + VB); put(0); put(0x1000); put(32);
	put(0x0527); put(n); put(1); put(first); put(0);
	put(0x012c);
}
static void vertex(int i, float x, float y, float r, float gr, float b)
{
	float *v = (float *)(buf + DATA + VB) + 8 * i;
	v[0] = x; v[1] = y; v[2] = 0.5f; v[3] = 1; v[4] = r; v[5] = gr; v[6] = b; v[7] = 1;
}

/* -2: the same turning with the screen's two buffers: drawn in the one that is not shown, then turned over */
enum { VA_FB2 = 0x1000000 };
static void two(int m)
{
	char l[200]; unsigned long long from, to; FILE *f = fopen("/proc/iomem", "r");
	volatile uint32_t *p = mmap(0, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, m, FB_PA + 0x7ff000) , *r = p + 0xfe0 / 4;
	while (f && fgets(l, sizeof l, f)) if (strstr(l, "System RAM") && sscanf(l, "%llx-%llx", &from, &to) == 2 && to >= 0xbf000000ull) {
		printf("no second buffer: Linux has its memory (%llx-%llx)\n", from, to); errors++; return; }
	if (f) fclose(f);
	if (p == MAP_FAILED) { perror("registers"); errors++; return; }
	uint32_t low = r[0] & 0x3fffffff;                      /* doubleword 4: the first line shown and the round */
	map(VA_FB2, FB_PA + 0x800000, FB_LEN, 0x60000, COMP + 0x180);
	for (int b = 0; b < 2; b++) { fill(b ? VA_FB2 : VA_FB, FB_LEN & ~0xfffu, 0x00202020); go("clear", 20); }
	r[0] = low | 1u << 31; double t = now(); while (!(r[0] >> 30 & 1)) if (now() - t > 1) { printf("ERROR the buffers do not turn over: %08x\n", r[0]); errors++; return; }
	printf("turned over after %.1f ms\n", (now() - t) * 1e3);
	enum { F = 270 }; double wait = 0, t0 = now();
	for (int i = 0; i < F; i++) {
		uint32_t to = i & 1;                           /* the second is shown first: so draw in the first */
		for (int k = 0; k < 3; k++) { double q = i * 2 * M_PI / 90 + k * 2 * M_PI / 3; vertex(6 + k, 0.95 * sin(q), -0.95 * cos(q), k == 0, k == 1, k == 2); }
		mb();
		draw((to ? VA_FB2 : VA_FB) + 284 * 7680 + 704 * 4, 512, 512, 7680, 3, 6); go("a frame", 10);
		t = now(); r[0] = (low & 0x3fffffff) | to << 31; while ((r[0] >> 30 & 1) != to) ; wait += now() - t;
	}
	t = now() - t0; printf("turning with two buffers: %d frames in %.2f s, %.1f a second (%.1f ms of each waiting for the screen)\n", F, t, F / t, wait / F * 1e3);
	r[0] = low & 0x3fffffff;
}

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

	enum { N = 256 };
	volatile uint32_t *a = (void *)(buf + DATA);
	double x[3] = { 0, 0.9, -0.9 }, y[3] = { -0.9, 0.9, 0.9 };
	int drawn = 0, outside = 0, missing = 0, off = 0, worst = 0;
	setup();
	for (int i = 0; i < N * N; i++) a[i] = 0x00101010;
	vertex(0, x[0], y[0], 1, 0, 0); vertex(1, x[1], y[1], 0, 1, 0); vertex(2, x[2], y[2], 0, 0, 1); mb();
	draw(VA_DATA, N, N, N * 4, 0, 3);
	printf("triangle in memory, %d x %d: %.3f ms\n", N, N, go("the triangle", 10) * 1e3);
	for (int i = 0; i < N * N; i++) {
		double px = (i % N + 0.5) / N * 2 - 1, py = (i / N + 0.5) / N * 2 - 1, d = (x[1] - x[0]) * (y[2] - y[0]) - (x[2] - x[0]) * (y[1] - y[0]), b[3];
		b[1] = ((px - x[0]) * (y[2] - y[0]) - (x[2] - x[0]) * (py - y[0])) / d;
		b[2] = ((x[1] - x[0]) * (py - y[0]) - (px - x[0]) * (y[1] - y[0])) / d;
		b[0] = 1 - b[1] - b[2];
		double m = fmin(b[0], fmin(b[1], b[2]));
		uint32_t v = a[i];
		if (v != 0x00101010) drawn++;
		if (m < -0.005) outside += v != 0x00101010;
		else if (m > 0.005) {
			if (v == 0x00101010) { missing++; continue; }
			for (int c = 0; c < 3; c++) { int e = abs((int)(v >> (16 - 8 * c) & 255) - (int)lround(b[c] * 255)); if (e > worst) worst = e; if (e > 2) off++; }
		}
	}
	printf("%d pixels drawn; %d outside it, %d missing, %d colours off by more than 2, the worst by %d; the middle is %08x\n", drawn, outside, missing, off, worst, a[N * N / 2 + N / 2]);
	if (!drawn || outside || missing || off) errors++;
	if (screen) {
		int c = open("/dev/tty1", O_WRONLY);
		if (c >= 0) { if (write(c, "\033[?25l", 6) != 6) perror("tty1"); close(c); }
		map(VA_FB, FB_PA, FB_LEN, 0x50000, COMP + 0x100);
		fill(VA_FB, FB_LEN & ~0xfffu, 0x00202020); go("clear", 20);
		draw(VA_FB, 1920, 1080, 7680, 0, 3);
		double t1 = go("the screen's triangle", 30); printf("triangle on the screen, 839808 pixels: %.1f ms, %.2f Mpixel/s\n", t1 * 1e3, 0.839808 / t1);
		sleep(4);
		/* turning, in a square of 512 x 512 in the middle: its background (two triangles) and the triangle, each time */
		for (int k = 0; k < 3; k++) { vertex(3 + k, k == 1 ? 3 : -1, k == 2 ? 3 : -1, 0.1, 0.1, 0.2); }
		enum { F = 90 };
		fill(VA_FB, FB_LEN & ~0xfffu, 0x00202020); go("clear", 20);
		t = now();
		for (int i = 0; i < F; i++) {
			for (int k = 0; k < 3; k++) { double q = i * 2 * M_PI / F + k * 2 * M_PI / 3; vertex(6 + k, 0.95 * sin(q), -0.95 * cos(q), k == 0, k == 1, k == 2); }
			mb();
			draw(VA_FB + 284 * 7680 + 704 * 4, 512, 512, 7680, 3, 6); go("a frame", 10);
		}
		t = now() - t; printf("turning, 512 x 512: %d frames in %.2f s, %.1f a second\n", F, t, F / t);
		if (argc > 1 && !strcmp(argv[1], "-2")) two(m);
	}
	if (!contiguous()) { errors++; printf("ERROR the memory was moved during the test\n"); }
	wr(CTRL, 1); wr(FW_CTRL, 0);
	printf("%s: %d errors\n", errors ? "FAIL" : "PASS", errors);
	return errors != 0;
}
