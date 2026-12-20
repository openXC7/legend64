#define _GNU_SOURCE
#include <stdio.h>
#include <stdint.h>
#include <stdarg.h>
#include <string.h>
#include <stdlib.h>
#include <errno.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <unistd.h>
#include <drm/drm.h>
#include "ghci_drm.h"
#include "ops.h"
static struct { uint64_t va, size, off; uint32_t h; uint8_t *p; } m[4096]; static int nm, subs;
static void *cpu(int fd, uint64_t va)
{
	for (int i = nm - 1; i >= 0; i--) if (m[i].h && va >= m[i].va && va < m[i].va + m[i].size) {
		if (!m[i].p) {
			struct drm_ghci_bo_mmap_offset o = { .handle = m[i].h };
			if (syscall(SYS_ioctl, fd, DRM_IOCTL_GHCI_BO_MMAP_OFFSET, &o)) return 0;
			m[i].p = mmap(0, m[i].off + m[i].size, PROT_READ, MAP_SHARED, fd, o.offset); if (m[i].p == MAP_FAILED) { m[i].p = 0; return 0; }
		}
		return m[i].p + m[i].off + (va - m[i].va);
	}
	return 0;
}
static void words(int fd, const char *s, uint64_t va, int n)
{
	uint32_t *p = cpu(fd, va); fprintf(stderr, "      %s at %llx:", s, (long long)va); if (!p) { fprintf(stderr, " not mapped\n"); return; }
	for (int i = 0; i < n; i++) fprintf(stderr, "%s%08x", i % 8 ? " " : "\n        ", p[i]); fprintf(stderr, "\n");
}
static void dump(int fd, uint64_t va, uint32_t n)
{
	uint32_t *p = cpu(fd, va); if (!p) { fprintf(stderr, "   chunk %llx not mapped\n", (long long)va); return; }
	for (uint32_t i = 0; i < n;) {
		uint32_t h = p[i], l = h >> 8 & 255; if (!l) { fprintf(stderr, "   bad header %08x\n", h); break; }
		fprintf(stderr, "   %-22s", opn[h & 255] ? opn[h & 255] : "?"); for (uint32_t k = 0; k < l; k++) fprintf(stderr, " %x", p[i + k]); fprintf(stderr, "\n");
		uint64_t a = p[i + 1] | (uint64_t)p[i + 2] << 32;
		if ((h & 255) == 0x20) { uint32_t *q = cpu(fd, a); words(fd, "pipeline", a, 32); if (q && getenv("SHADERS")) for (int s = 0; s < 4; s++) { uint64_t v = q[2*s] | (uint64_t)q[2*s+1] << 32; if (v) words(fd, "program", v, 96); } }
		if ((h & 255) == 0x2b) words(fd, "render pass", a, 48);
		i += l;
	}
}
int ioctl(int fd, unsigned long rq, ...)
{
	va_list ap; va_start(ap, rq); void *a = va_arg(ap, void *); va_end(ap);
	int nr = (rq >> 8 & 255) == 'd' ? rq & 255 : -1;
	if (nr == (DRM_IOCTL_GHCI_SUBMIT & 255)) {
		struct drm_ghci_submit *s = a; struct drm_ghci_submit_chunk *c = (void *)s->chunks.array;
		fprintf(stderr, "SUBMIT %d: %d chunks\n", ++subs, s->chunks.count);
		for (int i = 0; i < s->chunks.count; i++) dump(fd, c[i].addr, c[i].dwords);
	}
	long r = syscall(SYS_ioctl, fd, rq, a); int e = errno;
	if (nr == (DRM_IOCTL_GHCI_VM_BIND & 255) && r == 0) {
		struct drm_ghci_vm_bind *b = a; struct drm_ghci_vm_bind_op *o = (void *)b->ops.array;
		for (int i = 0; i < b->ops.count; i++) if (o[i].op == DRM_GHCI_VM_BIND_OP_MAP && nm < 4096) { m[nm].va = o[i].va; m[nm].size = o[i].size; m[nm].off = o[i].bo_offset; m[nm].h = o[i].handle; nm++; }
			else for (int k = 0; k < nm; k++) if (m[k].va == o[i].va) m[k].h = 0;
	}
	if (nr >= 0 && r < 0) fprintf(stderr, "ioctl %02x: %s\n", nr, strerror(e));
	errno = e; return r;
}
