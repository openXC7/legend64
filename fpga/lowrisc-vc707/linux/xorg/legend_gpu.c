/* See LICENSE for license details.
 * legend_gpu.c: what the X driver asks of the Lumiere GPU, through its kernel driver (ghci): rectangles filled and
 * copied by its fill and copy unit, gathered into command buffers. No X in here.
 *
 * One object of ordinary memory, the arena, is mapped for both: the command buffers, a scratch picture, then the
 * memory X draws in. The display's own memory is a second object. The processor and the GPU see the same memory
 * (the GPU is behind the cache); a rectangle the GPU has been given is only there after gpu_sync. */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <drm.h>
#include "ghci_drm.h"
#include "legend_gpu.h"

enum { SLOTS = 8, SLOT = 0x8000, DESCS = 0x4000, NDESC = (SLOT - DESCS) / 192, WORDS = DESCS / 4 };
static struct { uint32_t sync; int busy; } slot[SLOTS];     /* batch n is in slot n % SLOTS */
static int fd = -1, nw, nd, failed;
static uint32_t batch;                                      /* the one being gathered */
#define CUR (batch % SLOTS)
static uint32_t vm;
static uint64_t arena_va, screen_va;
static uint8_t *arena;
static size_t arena_size;

static int io(unsigned long rq, void *a) { int r; do r = ioctl(fd, rq, a); while (r < 0 && (errno == EINTR || errno == EAGAIN)); return r; }
static int bad(const char *s) { fprintf(stderr, "legend: the GPU: %s: %s\n", s, strerror(errno)); failed = 1; return -1; }
int gpu_failed(void) { return failed; }

static int bind(uint32_t handle, uint64_t va, uint64_t size)
{
	/* (a piece at a time: the kernel's pages are scattered, and each run of them is a command) */
	for (uint64_t o = 0; o < size; o += 0x200000) {
		struct drm_ghci_vm_bind_op op = { .op = DRM_GHCI_VM_BIND_OP_MAP, .flags = DRM_GHCI_VM_BIND_READ | DRM_GHCI_VM_BIND_WRITE,
			.handle = handle, .bo_offset = o, .va = va + o, .size = size - o < 0x200000 ? size - o : 0x200000 };
		struct drm_ghci_vm_bind b = { .vm_id = vm, .ops = { sizeof op, 1, (uintptr_t)&op } };
		if (io(DRM_IOCTL_GHCI_VM_BIND, &b)) return -1;
	}
	return 0;
}

/* opens the GPU and makes the arena with `bytes' for X; returns that memory, or 0 */
void *gpu_open(const char *dev, size_t bytes)
{
	struct drm_ghci_dev_info info; struct drm_ghci_dev_query q = { .type = DRM_GHCI_DEV_QUERY_INFO, .size = sizeof info, .pointer = (uintptr_t)&info };
	struct drm_ghci_vm_create vc = { 0 };
	struct drm_ghci_bo_create a = { .size = GPU_SCRATCH + GPU_SCRATCH_BYTES + bytes }, s = { .size = 4096, .flags = DRM_GHCI_BO_SCREEN };
	failed = 0;
	if ((fd = open(dev, O_RDWR | O_CLOEXEC)) < 0) { bad(dev); return 0; }
	memset(&info, 0, sizeof info);
	arena_size = a.size = (a.size + 4095) & ~4095ull;
	if (io(DRM_IOCTL_GHCI_DEV_QUERY, &q)) bad("query");
	else if (io(DRM_IOCTL_GHCI_VM_CREATE, &vc)) bad("address space");
	else if (vm = vc.vm_id, io(DRM_IOCTL_GHCI_BO_CREATE, &a)) bad("memory");
	else if (io(DRM_IOCTL_GHCI_BO_CREATE, &s)) bad("the display's memory");
	else {
		struct drm_ghci_bo_mmap_offset m = { .handle = a.handle };
		arena_va = (info.va_start + 0xffffff) & ~0xffffffull; screen_va = arena_va + ((a.size + 0xffffff) & ~0xffffffull);
		if (io(DRM_IOCTL_GHCI_BO_MMAP_OFFSET, &m)) bad("mapping");
		else if ((arena = mmap(0, a.size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, m.offset)) == MAP_FAILED) { arena = 0; bad("mmap"); }
		else if (bind(a.handle, arena_va, a.size) || bind(s.handle, screen_va, s.size)) bad("the GPU's mapping");
		else {
			for (int i = 0; i < SLOTS; i++) { struct drm_syncobj_create c = { 0 }; if (io(DRM_IOCTL_SYNCOBJ_CREATE, &c)) bad("fence"); slot[i].sync = c.handle; slot[i].busy = 0; }
			batch = SLOTS; nw = nd = 0;
			if (!failed) return arena + GPU_SCRATCH + GPU_SCRATCH_BYTES;
		}
	}
	gpu_close();
	return 0;
}
void gpu_close(void) { if (arena) munmap(arena, arena_size); arena = 0; if (fd >= 0) close(fd); fd = -1; }

/* memory for another driver in this program (OpenGL's: GL_EXT_memory_object_fd) to draw in, and the processor */
void *gpu_shared(size_t *size, int *share)
{
	struct drm_ghci_bo_create b = { .size = *size = (*size + 4095) & ~(size_t)4095 };
	void *p = 0;
	if (io(DRM_IOCTL_GHCI_BO_CREATE, &b)) return 0;
	struct drm_ghci_bo_mmap_offset m = { .handle = b.handle }; struct drm_prime_handle h = { .handle = b.handle, .flags = DRM_CLOEXEC | DRM_RDWR };
	if (!io(DRM_IOCTL_GHCI_BO_MMAP_OFFSET, &m) && !io(DRM_IOCTL_PRIME_HANDLE_TO_FD, &h) && (p = mmap(0, *size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, m.offset)) == MAP_FAILED) p = 0;
	*share = h.fd;
	return p;
}

uint64_t gpu_arena(const void *p) { return arena_va + ((const uint8_t *)p - arena); }
uint64_t gpu_screen(int buffer) { return screen_va + (buffer ? 0x800000 : 0); }
uint64_t gpu_scratch(void) { return arena_va + GPU_SCRATCH; }

static int wait_slot(int i, int block)                       /* 1: finished */
{
	struct drm_syncobj_wait w = { .handles = (uintptr_t)&slot[i].sync, .count_handles = 1 };
	struct timespec t;
	if (!slot[i].busy) return 1;
	if (!failed) {
		clock_gettime(CLOCK_MONOTONIC, &t); w.timeout_nsec = block ? (t.tv_sec + 10) * 1000000000ll + t.tv_nsec : 0;
		if (io(DRM_IOCTL_SYNCOBJ_WAIT, &w)) { if (!block && errno == ETIME) return 0; bad("waiting"); }
	}
	slot[i].busy = 0;
	return 1;
}
/* sends what is gathered; the GPU runs it after what it was sent before */
void gpu_flush(void)
{
	struct drm_ghci_submit_chunk c = { .addr = arena_va + CUR * SLOT, .dwords = nw };
	struct drm_ghci_sync o = { .handle = slot[CUR].sync };
	struct drm_ghci_submit s = { .vm_id = vm, .chunks = { sizeof c, 1, (uintptr_t)&c }, .out_syncs = { sizeof o, 1, (uintptr_t)&o } };
	if (!nw) return;
	nw = nd = 0;
	if (failed) return;
	__sync_synchronize();
	if (io(DRM_IOCTL_GHCI_SUBMIT, &s)) { bad("submitting"); return; }
	slot[CUR].busy = 1;
	batch++;
	wait_slot(CUR, 1);
}
/* the batch that what was asked for last is in, to wait for or ask after */
uint32_t gpu_mark(void) { return nw ? batch : batch - 1; }
static int old(uint32_t mark) { return (int32_t)(batch - mark) >= SLOTS; }      /* (its slot has been waited for) */
void gpu_wait(uint32_t mark) { if (old(mark)) return; if (mark == batch) gpu_flush(); if (mark != batch) wait_slot(mark % SLOTS, 1); }
int gpu_done(uint32_t mark) { return old(mark) || (mark != batch && wait_slot(mark % SLOTS, 0)); }
void gpu_sync(void) { gpu_wait(gpu_mark()); }

static uint32_t *room(int n) { uint32_t *p; if (nw + n > WORDS) gpu_flush(); p = (uint32_t *)(arena + CUR * SLOT) + nw; nw += n; return p; }

/* fills x y w h of the picture at va (64 bytes aligned, pitch bytes to a row, rows of them) with the pixel v */
void gpu_fill(uint64_t va, int pitch, int rows, int x, int y, int w, int h, uint32_t v)
{
	uint32_t *d, *p; uint64_t dva;
	if (nd == NDESC || nw + 11 > WORDS) gpu_flush();
	d = (uint32_t *)(arena + CUR * SLOT + DESCS) + nd * 48; dva = arena_va + CUR * SLOT + DESCS + nd * 192; nd++;
	memset(d, 0, 192);                                    /* a render pass that only clears: the copy unit does it */
	d[0] = va; d[1] = va >> 32; d[2] = pitch; d[3] = 0x20 | 2 << 8;   /* (R8G8B8A8: the pixel's bytes as they are) */
	d[0x8c / 4] = (2 | 1 << 2 | 2 << 4 | 1 << 6) << 8;
	d[0xa0 / 4] = pitch / 4 | rows << 16; d[0xa4 / 4] = 1 | 1 << 16;
	p = room(11);
	p[0] = 0x0a2b; p[1] = dva; p[2] = dva >> 32; p[3] = x | y << 16; p[4] = w | h << 16; p[5] = v; p[6] = p[7] = 0; p[8] = 1; p[9] = 0;
	p[10] = 0x012c;
}
static void copy(uint64_t s, int sp, int sx, int sy, uint64_t d, int dp, int dx, int dy, int w, int h)
{
	uint32_t *p = room(11);
	p[0] = 0x0b41; p[1] = s; p[2] = s >> 32; p[3] = d; p[4] = d >> 32; p[5] = sp; p[6] = dp;
	p[7] = sx | sy << 16; p[8] = dx | dy << 16; p[9] = w | h << 16; p[10] = 0x20;
}
/* copies a rectangle, AT LEAST GPU_COPY_MIN wide: the unit loses pixels of narrower ones that cross a multiple of 8 pixels
 * (or 4) some ways of lying in the 64 bytes. Within one picture the two may overlap: the unit goes through the rows
 * from the top and each from the left, so that up, and to the left in the same rows, is right in one go (found by
 * trying; gpu2d checks it). */
void gpu_copy(uint64_t s, int sp, int sx, int sy, uint64_t d, int dp, int dx, int dy, int w, int h)
{
	int up = dy - sy, b = up < 0 ? -up : up, across = dx > sx ? dx - sx : sx - dx, rows, cols;
	if (s != d || b >= h || across >= w || up < 0 || (!up && dx < sx)) { copy(s, sp, sx, sy, d, dp, dx, dy, w, h); return; }
	/* down, or to the right: in bands as high (or wide) as the way, the far end first, or twice by way of the scratch
	 * picture: what takes less, at 0.17 ms for a copy and 20 pixels in 1 us */
	rows = b ? (h + b - 1) / b : 1 << 20; cols = dx > sx && across >= 2 * GPU_COPY_MIN ? (w + across - 1) / across : 1 << 20;
	if ((rows < cols ? rows : cols) <= 2 + w * h / 20 / 170) {
		if (rows <= cols) for (int o = 0; o < h; o += b) {
			int n = h - o < b ? h - o : b, y = h - o - n;
			copy(s, sp, sx, sy + y, d, dp, dx, dy + y, w, n);
		} else for (int i = cols; i--;) {               /* (even ones, so that none is too narrow) */
			int x = i * w / cols, n = (i + 1) * w / cols - x;
			copy(s, sp, sx + x, sy, d, dp, dx + x, dy, n, h);
		}
		return;
	}
	copy(s, sp, sx, sy, arena_va + GPU_SCRATCH, GPU_SCRATCH_PITCH, 0, 0, w, h);
	copy(arena_va + GPU_SCRATCH, GPU_SCRATCH_PITCH, 0, 0, d, dp, dx, dy, w, h);
}
