/* See LICENSE for license details. */
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/extensions/XShm.h>
#include <sys/ipc.h>
#include <sys/shm.h>
#include <X11/keysym.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "../xorg/legend_gpu.h"
#include "show.h"
enum { SW = 1920, SH = 1080 };
double show_ms[4]; int show_shared;
GLuint show_fb; int show_x = -1, show_y = -1;
static GLuint fbs[2]; static EGLSyncKHR sent[2]; static uint32_t *imgs[2]; static int draw_in, first = 1, covered; static XImage *xi; static XShmSegmentInfo si;
static int W, H, S, pitch, px, py, mapped, flip; static uint32_t *img, *out[2], mark[2];
static Display *xd; static Window xw; static Atom wm_delete; static EGLDisplay ed;
static PFNEGLCREATESYNCKHRPROC mksync; static PFNEGLCLIENTWAITSYNCKHRPROC waitsync; static PFNEGLDESTROYSYNCKHRPROC rmsync;
static double t0;
/* SHOW_RECORD=file (- for standard output, the program's own output going to standard error): each frame is written there,
 * W x H, as RGB bytes from the top row down, and not shown; time is then frames / SHOW_FPS (25), as a movie plays it */
static FILE *rec; static double fps; static long frames;
double show_now(void) { struct timespec t; if (rec) return frames / fps; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }
static int no(const char *s) { fprintf(stderr, "show: %s (EGL %x, GL %x)\n", s, eglGetError(), eglGetCurrentContext() ? glGetError() : 0); return -1; }
static void place(void) { Window c; if (xw) XTranslateCoordinates(xd, xw, DefaultRootWindow(xd), 0, 0, &px, &py, &c); }

int show_open(const char *title, int w, int h, int scale)
{
	PFNEGLGETPLATFORMDISPLAYEXTPROC gpd = (void *)eglGetProcAddress("eglGetPlatformDisplayEXT");
	EGLContext c; GLuint tx, rb, mo; size_t size; int fd;
	W = w; H = h; S = scale; pitch = (W * 4 + 63) & ~63;
	if (getenv("SHOW_RECORD")) {
		const char *r = getenv("SHOW_RECORD"); fps = getenv("SHOW_FPS") ? atof(getenv("SHOW_FPS")) : 25; if (fps <= 0) fps = 25;
		if (!strcmp(r, "-")) { int d = dup(1); dup2(2, 1); rec = fdopen(d, "w"); } else rec = fopen(r, "w");
		if (!rec) { perror(r); return -1; }
	}
	if (!(out[0] = gpu_open("/dev/dri/card0", 2 * W * S * 4 * H))) return no("the GPU");
	out[1] = (uint32_t *)((char *)out[0] + W * S * 4 * H);
	if (!gpd || !(ed = gpd(EGL_PLATFORM_SURFACELESS_MESA, EGL_DEFAULT_DISPLAY, 0)) || !eglInitialize(ed, 0, 0)) return no("EGL");
	eglBindAPI(EGL_OPENGL_API);                     /* (not ES: Mesa shares memory only with the whole of OpenGL) */
	if (!(c = eglCreateContext(ed, EGL_NO_CONFIG_KHR, EGL_NO_CONTEXT, 0)) || !eglMakeCurrent(ed, EGL_NO_SURFACE, EGL_NO_SURFACE, c)) return no("context");
	mksync = (void *)eglGetProcAddress("eglCreateSyncKHR"); waitsync = (void *)eglGetProcAddress("eglClientWaitSyncKHR"); rmsync = (void *)eglGetProcAddress("eglDestroySyncKHR");
	glGenRenderbuffers(1, &rb); glBindRenderbuffer(GL_RENDERBUFFER, rb); glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT16, W, H);
	for (int b = 0; b < 2; b++) {
	show_shared = 0; size = pitch * H + 4096; if (!(img = gpu_shared(&size, &fd))) return no("memory");
	imgs[b] = img; memset(img, 0, size);
	glGenTextures(1, &tx); glBindTexture(GL_TEXTURE_2D, tx); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
	if (!getenv("SHOW_READ")) {
		PFNGLCREATEMEMORYOBJECTSEXTPROC mk = (void *)eglGetProcAddress("glCreateMemoryObjectsEXT"); PFNGLIMPORTMEMORYFDEXTPROC im = (void *)eglGetProcAddress("glImportMemoryFdEXT"); PFNGLTEXSTORAGEMEM2DEXTPROC st = (void *)eglGetProcAddress("glTexStorageMem2DEXT");
		glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_TILING_EXT, GL_LINEAR_TILING_EXT);
		GLenum e[3];
		mk(1, &mo); e[0] = glGetError(); im(mo, size, GL_HANDLE_TYPE_OPAQUE_FD_EXT, fd); e[1] = glGetError(); st(GL_TEXTURE_2D, 1, GL_RGBA8_OES, W, H, mo, 0); e[2] = glGetError();
		show_shared = !e[0] && !e[1] && !e[2];
		if (!show_shared) fprintf(stderr, "show: memory not shared: GL %x %x %x, size %zx\n", e[0], e[1], e[2], size);
	}
	glGenFramebuffers(1, &show_fb); glBindFramebuffer(GL_FRAMEBUFFER, show_fb);
	for (;;) {
		if (!show_shared) { glGenTextures(1, &tx); glBindTexture(GL_TEXTURE_2D, tx); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST); glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, W, H, 0, GL_RGBA, GL_UNSIGNED_BYTE, 0); }
		glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tx, 0);
		if (show_shared) {                              /* is it really the same memory, with the rows where they should be? */
			glClearColor(0, 0, 0, 1); glClear(GL_COLOR_BUFFER_BIT); glEnable(GL_SCISSOR_TEST); glScissor(W - 3, H - 2, 2, 1); glClearColor(1, 1, 1, 1); glClear(GL_COLOR_BUFFER_BIT); glDisable(GL_SCISSOR_TEST); glFinish();
			if (((uint32_t *)((char *)img + (H - 2) * pitch))[W - 3] == 0xffffffff && img[0] == 0xff000000) break;
			fprintf(stderr, "show: OpenGL's memory is not shared as it should be; by glReadPixels\n"); show_shared = 0; continue;
		}
		break;
	}
	glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, rb);
	if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) return no("frame buffer");
	fbs[b] = show_fb;
	}
	glViewport(0, 0, W, H);
	px = (SW - W * S) / 2; py = (SH - H * S) / 2; if (show_x >= 0) px = show_x; if (show_y >= 0) py = show_y; mapped = 1;
	if (!rec && getenv("DISPLAY") && (xd = XOpenDisplay(0))) {
		XSizeHints sh = {   .flags = USPosition | USSize | PMinSize | PMaxSize, .x = px, .y = py, .width = W * S, .height = H * S, .min_width = W * S, .max_width = W * S, .min_height = H * S, .max_height = H * S };
		XSetWindowAttributes a = { .background_pixmap = None, .event_mask = KeyPressMask | StructureNotifyMask | VisibilityChangeMask };
		xw = XCreateWindow(xd, DefaultRootWindow(xd), px, py, W * S, H * S, 0, CopyFromParent, InputOutput, CopyFromParent, CWBackPixmap | CWEventMask, &a);
		XSetWMNormalHints(xd, xw, &sh); XStoreName(xd, xw, title); wm_delete = XInternAtom(xd, "WM_DELETE_WINDOW", 0); XSetWMProtocols(xd, xw, &wm_delete, 1);
		XMapRaised(xd, xw); XFlush(xd); mapped = 0;
	}
	t0 = show_now();
	return 0;
}
void show_title(const char *s) { if (xw) { XStoreName(xd, xw, s); XFlush(xd); } }

/* a row of pixels, each twice: Zbkb's pack puts the low halves of two registers together */
static void row(uint64_t *d, const uint64_t *s, int n)
{
	for (; n > 0; n -= 4, s += 2, d += 4) {
		uint64_t a = s[0], b = s[1], w, x, y, z;
		__asm__(".option push\n.option arch, +zbkb\npack %0, %4, %4\nsrli %1, %4, 32\npack %1, %1, %1\npack %2, %5, %5\nsrli %3, %5, 32\npack %3, %3, %3\n.option pop"
			: "=&r"(w), "=&r"(x), "=&r"(y), "=&r"(z) : "r"(a), "r"(b));
		d[0] = w; d[1] = x; d[2] = y; d[3] = z;
	}
}
int show_frame(void)
{
	double t1 = show_now(), t2, t3; int key = 0, dp = W * S * 4; uint32_t *o = out[flip];
	if (rec) {                                              /* this frame, when it is drawn, to the file */
		static uint8_t *line; if (!line) line = malloc(W * 3);
		if (show_shared) glFinish(); else { glReadPixels(0, 0, W, H, GL_RGBA, GL_UNSIGNED_BYTE, img); pitch = W * 4; }
		t2 = show_now();
		for (int y = H; y--;) {
			const uint32_t *f = (const uint32_t *)((char *)img + y * pitch);
			for (int x = 0; x < W; x++) { line[3 * x] = f[x] >> 16; line[3 * x + 1] = f[x] >> 8; line[3 * x + 2] = f[x]; }
			if (fwrite(line, 3, W, rec) != (size_t)W) return -1;
		}
		frames++; show_ms[0] = (t1 - t0) * 1e3; show_ms[1] = show_ms[2] = show_ms[3] = 0; t0 = show_now();
		return gpu_failed() ? -1 : 0;
	}
	if (show_shared) {                                      /* the GPU goes on with this one; the one before it goes to the screen */
		sent[draw_in] = mksync(ed, EGL_SYNC_FENCE_KHR, 0); glFlush(); draw_in ^= 1; img = imgs[draw_in]; show_fb = fbs[draw_in]; glBindFramebuffer(GL_FRAMEBUFFER, show_fb);
		EGLSyncKHR f = sent[draw_in];
		while (f && waitsync(ed, f, 0, 0) == EGL_TIMEOUT_EXPIRED_KHR) usleep(300);      /* (a sleeping wait ends at the kernel's tick) */
		if (f) rmsync(ed, f);
		sent[draw_in] = 0;
	} else { glReadPixels(0, 0, W, H, GL_RGBA, GL_UNSIGNED_BYTE, img); pitch = W * 4; }
	t2 = show_now();
	if (first && show_shared) { first = 0; t0 = t2; return 0; }
	gpu_wait(mark[flip]);
	for (int y = 0; y < H; y++) {
		char *f = (char *)img + (H - 1 - y) * pitch;
		if (S == 2) row((uint64_t *)(o + y * W * S), (uint64_t *)f, W); else memcpy(o + y * W, f, W * 4);
	}
	t3 = show_now();
	while (xd && XPending(xd)) {
		XEvent e; XNextEvent(xd, &e);
		if (e.type == MapNotify) { mapped = 1; place(); } else if (e.type == UnmapNotify) mapped = 0; else if (e.type == VisibilityNotify) covered = e.xvisibility.state == VisibilityFullyObscured ? 2 : e.xvisibility.state == VisibilityPartiallyObscured; else if (e.type == ConfigureNotify || e.type == ReparentNotify) place();
		else if (e.type == KeyPress) key = XLookupKeysym(&e.xkey, 0); else if (e.type == ClientMessage && (Atom)e.xclient.data.l[0] == wm_delete) key = -1;
	}
	static double awake; if (xd && mapped && t3 > awake) { awake = t3 + 30; XResetScreenSaver(xd); XFlush(xd); }      /* no screen saver meanwhile */
	if (mapped && covered == 1 && !xi) {                         /* another window is over this one: X knows what shows */
		xi = XShmCreateImage(xd, DefaultVisual(xd, DefaultScreen(xd)), DefaultDepth(xd, DefaultScreen(xd)), ZPixmap, 0, &si, W * S, H * S);
		si.shmid = shmget(IPC_PRIVATE, xi->bytes_per_line * xi->height, IPC_CREAT | 0600); si.shmaddr = xi->data = shmat(si.shmid, 0, 0); si.readOnly = 0; XShmAttach(xd, &si); XSync(xd, 0); shmctl(si.shmid, IPC_RMID, 0);
	}
	if (mapped && covered == 1) {
		for (int y = 0; y < H * S; y++) memcpy(xi->data + y * xi->bytes_per_line, o + y / S * W * S, dp);
		XShmPutImage(xd, xw, DefaultGC(xd, DefaultScreen(xd)), xi, 0, 0, 0, 0, W * S, H * S, 0); XSync(xd, 0);
	} else if (mapped && !covered) {
		int x = px < 0 ? 0 : px, y = py < 0 ? 0 : py, w = px + W * S > SW ? SW - x : px + W * S - x, sx = x - px;
		if (S == 1) { int h = py + H > SH ? SH - y : py + H - y; if (w >= GPU_COPY_MIN && h > 0) gpu_copy(gpu_arena(o), dp, sx, y - py, gpu_screen(0), SW * 4, x, y, w, h); }
		else for (int k = 0; k < 2; k++) {              /* every second row, twice */
			int a = y - py, r = (a + 1 - k) / 2, last = (SH - py - k + 1) / 2, h = (last < H ? last : H) - r, top = py + k + 2 * r;
			if (w >= GPU_COPY_MIN && h > 0) gpu_copy(gpu_arena(o), dp, sx, r, gpu_screen(0) + (uint64_t)(top & 1) * SW * 4, 2 * SW * 4, x, top / 2, w, h);
		}
		gpu_flush();
	}
	mark[flip] = gpu_mark(); flip ^= 1;
	show_ms[0] = (t1 - t0) * 1e3; show_ms[1] = (t2 - t1) * 1e3; show_ms[2] = (t3 - t2) * 1e3; t0 = show_now(); show_ms[3] = (t0 - t3) * 1e3;
	return gpu_failed() ? -1 : key;
}
int show_save(const char *file)                                /* the last frame drawn, as a PPM */
{
	FILE *f = fopen(file, "w"); if (!f) return -1;
	fprintf(f, "P6\n%d %d\n255\n", W, H);
	for (int y = H; y--;) for (int x = 0; x < W; x++) { uint32_t v = ((uint32_t *)((char *)img + y * pitch))[x]; putc(v >> 16 & 255, f); putc(v >> 8 & 255, f); putc(v & 255, f); }
	return fclose(f);
}
void show_close(void) { gpu_sync(); if (xd) XCloseDisplay(xd); if (rec) fclose(rec); gpu_close(); }
