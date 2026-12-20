/* See LICENSE for license details.
 * xdrag: how long X takes to move a window of 800 x 600 over another, and to scroll one as a terminal does */
#include <X11/Xlib.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec * 1e-6; }
int main(void)
{
	Display *d = XOpenDisplay(0); XSetWindowAttributes a = { 0 }; Window w[2]; GC gc; double t; enum { N = 100 }; XEvent e; char s[100];
	if (!d) return 1;
	a.override_redirect = 1;
	for (int i = 0; i < 2; i++) { a.background_pixel = i ? 0xf0f0e0 : 0x305070; w[i] = XCreateWindow(d, DefaultRootWindow(d), i ? 100 : 0, i ? 100 : 0, i ? 800 : 1920, i ? 600 : 1080, 0, CopyFromParent, InputOutput, CopyFromParent, CWOverrideRedirect | CWBackPixel, &a); XSelectInput(d, w[i], ExposureMask); XMapRaised(d, w[i]); }
	gc = XCreateGC(d, w[1], 0, 0); XSetGraphicsExposures(d, gc, 0); XLoadQueryFont(d, "fixed"); XSync(d, 0);
	memset(s, 'x', 100);
	for (int y = 13; y < 600; y += 13) XDrawString(d, w[1], gc, 4, y, s, 100);
	XSync(d, 0);
	t = now(); for (int i = 1; i <= N; i++) { XMoveWindow(d, w[1], 100 + i * 7, 100 + i * 3); XSync(d, 0); while (XCheckTypedEvent(d, Expose, &e)); }
	printf("move a window of 800 x 600: %.1f ms each\n", (now() - t) / N);
	t = now(); for (int i = 1; i <= N; i++) { XMoveWindow(d, w[1], 800 - i * 7, 400 - i * 3); XSync(d, 0); while (XCheckTypedEvent(d, Expose, &e)); }
	printf("and back, up and to the left: %.1f ms each\n", (now() - t) / N);
	t = now(); for (int i = 1; i <= N; i++) { XMoveWindow(d, w[1], 100 + i % 10 * 60, 100 + i % 10 * 25); XSync(d, 0); while (XCheckTypedEvent(d, Expose, &e)); }
	printf("in larger steps: %.1f ms each\n", (now() - t) / N);
	t = now(); for (int i = 1; i <= N; i++) { XCopyArea(d, w[1], w[1], gc, 0, 13, 800, 585, 0, 0); XClearArea(d, w[1], 0, 585, 800, 15, 0); XDrawString(d, w[1], gc, 4, 597, s, 100); XSync(d, 0); }
	printf("scroll it by a line of text: %.1f ms each\n", (now() - t) / N);
	return 0;
}
