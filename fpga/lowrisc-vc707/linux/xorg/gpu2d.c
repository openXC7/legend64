/* See LICENSE for license details.
 * gpu2d: legend_gpu.c without X: random fills and copies (overlapping too) against the same by the processor, then
 * the sizes from which the GPU is the faster. gpu2d [number [x: check after each]] */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "legend_gpu.h"
enum { W = 1920, H = 1080, N = W * H };
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }
static int rnd(int n) { return (int)(((unsigned)random()) % (unsigned)n); }
int main(int c, char **v)
{
	double t = now(); int n = c > 1 ? atoi(v[1]) : 300, errors = 0, each = c > 2;
	uint32_t *p = gpu_open("/dev/dri/card0", N * 4), *m = malloc(N * 4), *line = malloc(N * 4);
	if (!p) return 1;
	printf("opened in %.2f s\n", now() - t);
	for (int i = 0; i < N; i++) m[i] = p[i] = i * 2654435761u;
	for (int k = 0; k < n; k++) {
		int sx = -1, sy = -1, w = (k % 4 ? GPU_COPY_MIN : 1) + rnd(k % 3 ? 60 : 900), h = 1 + rnd(k % 3 ? 60 : 500), x = rnd(W - w + 1), y = rnd(H - h + 1);
		if (k % 4 == 0) {
			uint32_t f = random() * 2u + k;
			gpu_fill(gpu_arena(p), W * 4, H, x, y, w, h, f);
			for (int j = 0; j < h; j++) for (int i = 0; i < w; i++) m[(y + j) * W + x + i] = f;
		} else {
			sx = rnd(W - w + 1); sy = rnd(H - h + 1);
			if (k % 2) { int far = k % 5 ? 20 : 150; sx = x + rnd(2 * far + 1) - far; sy = y + rnd(2 * far + 1) - far; if (k % 7 == 0) sy = y; if (k % 8 == 1) sx = x; sx = sx < 0 ? 0 : sx > W - w ? W - w : sx; sy = sy < 0 ? 0 : sy > H - h ? H - h : sy; }
			gpu_copy(gpu_arena(p), W * 4, sx, sy, gpu_arena(p), W * 4, x, y, w, h);
			for (int j = 0; j < h; j++) memcpy(line + j * w, m + (sy + j) * W + sx, w * 4);
			for (int j = 0; j < h; j++) memcpy(m + (y + j) * W + x, line + j * w, w * 4);
		}
		if (each || k % 50 == 49 || k == n - 1) {
			int x0 = W, x1 = 0, y0 = H, y1 = 0, bad = 0;
			gpu_sync(); if (gpu_failed()) return 1;
			if (each) for (int j = 0; j < H; j++) if (memcmp(p + j * W, m + j * W, W * 4)) for (int i = 0; i < W; i++) if (p[j * W + i] != m[j * W + i]) { bad++; if (i < x0) x0 = i; if (i > x1) x1 = i; if (j < y0) y0 = j; if (j > y1) y1 = j; }
			if (bad) printf("%d: %d x %d from %d, %d to %d, %d: %d wrong, in x %d-%d y %d-%d\n", k, w, h, sx, sy, x, y, bad, x0, x1, y0, y1);
			if (each && !bad) continue;
			for (int i = 0; i < N; i++) if (p[i] != m[i]) { if (errors++ < 5) printf("ERROR after %d: pixel %d, %d is %08x, should be %08x\n", k + 1, i % W, i / W, p[i], m[i]); p[i] = m[i]; }
		}
	}
	printf("%s: %d fills and copies, %d wrong pixels\n", errors ? "FAIL" : "PASS", n, errors);
	if (each) return errors != 0;
	printf("  pixels    fill: GPU  processor   copy: GPU  processor   show: GPU (ms)\n");
	for (int s = 16; s <= 1024; s *= 2) {
		int w = s, h = s; double r[5]; enum { R = 20 };
		gpu_sync();
		t = now(); for (int i = 0; i < R; i++) { gpu_fill(gpu_arena(p), W * 4, H, 8, 8, w, h, i); gpu_sync(); } r[0] = now() - t;
		t = now(); for (int i = 0; i < R; i++) for (int y = 0; y < h; y++) { uint64_t *q = (uint64_t *)(p + (y + 8) * W + 8); for (int x = 0; x < w / 2; x++) q[x] = i; __asm__ volatile("" ::: "memory"); } r[1] = now() - t;
		t = now(); for (int i = 0; i < R; i++) { gpu_copy(gpu_arena(p), W * 4, 8, 8, gpu_scratch(), W * 4, 0, 0, w, h); gpu_sync(); } r[2] = now() - t;
		t = now(); for (int i = 0; i < R; i++) for (int y = 0; y < h; y++) memcpy(line + y * W, p + (y + 8) * W + 8, w * 4); r[3] = now() - t;
		t = now(); for (int i = 0; i < R; i++) { gpu_copy(gpu_arena(p), W * 4, 8, 8, gpu_screen(0), W * 4, 100, 20, w, h); gpu_sync(); } r[4] = now() - t;
		printf("%4d x %-4d  %9.3f  %9.3f   %9.3f  %9.3f   %9.3f\n", w, h, r[0] / R * 1e3, r[1] / R * 1e3, r[2] / R * 1e3, r[3] / R * 1e3, r[4] / R * 1e3);
	}
	gpu_close();
	return errors || gpu_failed();
}
