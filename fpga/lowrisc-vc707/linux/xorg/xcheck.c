/* See LICENSE for license details.
 * xcheck: a fixed, random mixture of what X programs draw; pictures of the result to a file, to compare between drivers
 * (cmp), and against the display's memory. xcheck <file> [operations [seed]] */
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/extensions/Xrender.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
enum { W = 1200, H = 900, X0 = 100, Y0 = 60, NP = 6 };
static unsigned long long state = 1;
static int rnd(int n) { state = state * 6364136223846793005ull + 1442695040888963407ull; return (int)((state >> 33) % n); }
static int errors(Display *d, XErrorEvent *e) { char t[200]; XGetErrorText(d, e->error_code, t, 200); printf("X ERROR %s, request %d.%d\n", t, e->request_code, e->minor_code); exit(1); }
int main(int c, char **v)
{
	Display *d = XOpenDisplay(0); int n = c > 2 ? atoi(v[2]) : 3000, s, wrong = 0; FILE *f; XSetWindowAttributes a = { 0 };
	if (c < 2 || !d || !(f = fopen(v[1], "w"))) return 1;
	if (c > 3) state = atoll(v[3]);
	XSetErrorHandler(errors); s = DefaultScreen(d); a.override_redirect = 1; a.background_pixel = 0x204060;
	Window w = XCreateWindow(d, RootWindow(d, s), X0, Y0, W, H, 0, 24, InputOutput, CopyFromParent, CWOverrideRedirect | CWBackPixel, &a);
	XMapRaised(d, w); XWarpPointer(d, None, RootWindow(d, s), 0, 0, 0, 0, 1919, 1079); XSync(d, 0);
	XGCValues gv = { .graphics_exposures = 0 }; GC gc = XCreateGC(d, w, GCGraphicsExposures, &gv);
	XRenderPictFormat *rgb = XRenderFindVisualFormat(d, DefaultVisual(d, s)), *a8 = XRenderFindStandardFormat(d, PictStandardA8);
	Picture wp = XRenderCreatePicture(d, w, rgb, 0, 0); Pixmap p[NP]; int pw[NP], ph[NP];
	for (int i = 0; i < NP; i++) { p[i] = XCreatePixmap(d, w, pw[i] = 200 + 100 * i, ph[i] = 500 - 80 * i, 24); XSetForeground(d, gc, 0x112233 * (i + 1)); XFillRectangle(d, p[i], gc, 0, 0, pw[i], ph[i]); }
	XFontStruct *fn = XLoadQueryFont(d, "fixed"); if (fn) XSetFont(d, gc, fn->fid);
	GlyphSet gs = XRenderCreateGlyphSet(d, a8);
	for (Glyph g = 1; g <= 40; g++) {
		char bits[24 * 20]; XGlyphInfo gi = { .width = 5 + g % 12, .height = 8 + g % 11, .x = -1, .y = 10, .xOff = 7 + g % 10, .yOff = 0 }; int st = (gi.width + 3) & ~3;
		for (int i = 0; i < st * gi.height; i++) bits[i] = rnd(3) ? rnd(256) : 0;
		XRenderAddGlyphs(d, gs, &g, &gi, 1, bits, st * gi.height);
	}
	static unsigned px[700 * 500]; for (int i = 0; i < 700 * 500; i++) px[i] = rnd(1 << 24);
	XImage *im = XCreateImage(d, DefaultVisual(d, s), 24, ZPixmap, 0, (char *)px, 700, 500, 32, 0);
	int fb = open("/dev/fb0", O_RDONLY); unsigned *mem = mmap(0, 1920 * 1080 * 4, PROT_READ, MAP_SHARED, fb, 0);
	for (int k = 1; k <= n; k++) {
		int big = !rnd(4), x = rnd(W) - 20, y = rnd(H) - 20, ww = 1 + rnd(big ? 900 : 60), hh = 1 + rnd(big ? 600 : 40), i = rnd(NP);
		XSetForeground(d, gc, rnd(1 << 24));
		switch (rnd(12)) {
		case 0: XFillRectangle(d, w, gc, x, y, ww, hh); break;
		case 1: XCopyArea(d, w, w, gc, x + rnd(61) - 30, y + rnd(61) - 30, ww, hh, x, y); break;
		case 2: XCopyArea(d, w, w, gc, rnd(W), rnd(H), ww, hh, x, y); break;
		case 3: XCopyArea(d, p[i], w, gc, rnd(40), rnd(40), ww, hh, x, y); break;
		case 4: XCopyArea(d, w, p[i], gc, x, y, ww, hh, rnd(60), rnd(60)); break;
		case 5: XPutImage(d, rnd(2) ? w : p[i], gc, im, rnd(50), rnd(50), x, y, ww > 600 ? 600 : ww, hh > 400 ? 400 : hh); break;
		case 6: { char t[60]; int l = 1 + rnd(59); for (int j = 0; j < l; j++) t[j] = 32 + rnd(95); if (rnd(2)) XDrawString(d, w, gc, x, y, t, l); else XDrawImageString(d, w, gc, x, y, t, l); break; }
		case 7: { char t[60]; int l = 1 + rnd(59); XRenderColor col = { rnd(65536), rnd(65536), rnd(65536), 65535 }; Picture q = XRenderCreateSolidFill(d, &col); for (int j = 0; j < l; j++) t[j] = 1 + rnd(40);
			XRenderCompositeString8(d, PictOpOver, q, wp, rnd(2) ? a8 : 0, gs, 0, 0, x, y, t, l); XRenderFreePicture(d, q); break; }
		case 8: { XRenderColor col = { rnd(30000), rnd(30000), rnd(30000), 30000 }; XRenderFillRectangle(d, PictOpOver, wp, &col, x, y, ww / 2 + 1, hh / 2 + 1); break; }
		case 9: XDrawLine(d, w, gc, x, y, rnd(W), rnd(H)); XDrawRectangle(d, w, gc, x, y, ww, hh); break;
		case 10: XFreePixmap(d, p[i]); pw[i] = 20 + rnd(1000); ph[i] = 20 + rnd(700); p[i] = XCreatePixmap(d, w, pw[i], ph[i], 24); XFillRectangle(d, p[i], gc, 0, 0, pw[i], ph[i]); break;
		case 11: XSetFunction(d, gc, GXxor); XFillRectangle(d, w, gc, x, y, ww, hh); XSetFunction(d, gc, GXcopy); break;
		}
		if (k % 250 == 0 || k == n) {
			XImage *g = XGetImage(d, w, 0, 0, W, H, AllPlanes, ZPixmap); int bad = 0;
			for (int j = 0; j < H; j++) { for (int q = 0; q < W; q++) ((unsigned *)(g->data + j * g->bytes_per_line))[q] &= 0xffffff; fwrite(g->data + j * g->bytes_per_line, 4, W, f); }
			XSync(d, 0); usleep(300000);
			if (mem != MAP_FAILED) for (int j = 0; j < H; j++) for (int q = 0; q < W; q++) bad += (mem[(j + Y0) * 1920 + q + X0] & 0xffffff) != ((unsigned *)(g->data + j * g->bytes_per_line))[q];
			if (bad) printf("after %d: %d pixels on the display are not X's\n", k, bad);
			wrong += bad; XDestroyImage(g);
		}
	}
	printf("%d operations; the display: %s\n", n, mem == MAP_FAILED ? "not looked at" : wrong ? "WRONG" : "as X has it");
	return fclose(f) || wrong;
}
