/* See LICENSE for license details.
 * gltest: OpenGL ES 2 without a window (EGL, surfaceless): which driver answers, then a triangle with a colour at each
 * corner, a rectangle with a picture on it and the same half transparent, each read back and checked in a few places
 * and timed, and shown on the frame buffer with -s. For the Lumiere GPU's Mesa: see gpu-env.sh. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <sys/mman.h>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#define N 512
static int errors;
static unsigned char px[N * N * 4];
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }
static void need(int ok, const char *s) { if (!ok) { printf("FAIL: %s (EGL %x)\n", s, eglGetError()); exit(1); } }
static GLuint prog(const char *v, const char *f)
{
	GLuint p = glCreateProgram(); const char *s[2] = { v, f };
	for (int i = 0; i < 2; i++) {
		GLuint h = glCreateShader(i ? GL_FRAGMENT_SHADER : GL_VERTEX_SHADER); GLint ok; char log[500] = "";
		glShaderSource(h, 1, &s[i], 0); glCompileShader(h); glGetShaderiv(h, GL_COMPILE_STATUS, &ok);
		if (!ok) { glGetShaderInfoLog(h, sizeof log, 0, log); printf("FAIL: shader: %s\n", log); exit(1); }
		glAttachShader(p, h);
	}
	glBindAttribLocation(p, 0, "pos"); glBindAttribLocation(p, 1, "att"); glLinkProgram(p);
	GLint ok; glGetProgramiv(p, GL_LINK_STATUS, &ok); need(ok, "link"); return p;
}
static void at(const char *what, int x, int y, int r, int g, int b)
{
	unsigned char *c = px + (y * N + x) * 4;
	int bad = abs(c[0] - r) > 3 || abs(c[1] - g) > 3 || abs(c[2] - b) > 3;
	if (bad) errors++;
	printf("  %s (%d, %d): %d %d %d%s", what, x, y, c[0], c[1], c[2], bad ? "" : " right\n");
	if (bad) printf(" WRONG, not %d %d %d\n", r, g, b);
}
static void finish(const char *what, double t, int show)
{
	glFinish(); double t1 = now();
	glReadPixels(0, 0, N, N, GL_RGBA, GL_UNSIGNED_BYTE, px);
	GLenum e = glGetError(); if (e) { errors++; printf("ERROR GL %x\n", e); }
	printf("%s: drawn in %.1f ms, read back in %.1f ms\n", what, (t1 - t) * 1e3, (now() - t1) * 1e3);
	if (show) {
		int f = open("/dev/fb0", O_RDWR); if (f < 0) return;
		for (int y = 0; y < N; y++) {
			unsigned int l[N]; unsigned char *c = px + (N - 1 - y) * N * 4;
			for (int x = 0; x < N; x++) l[x] = c[4 * x] << 16 | c[4 * x + 1] << 8 | c[4 * x + 2];
			if (pwrite(f, l, sizeof l, (off_t)(284 + y) * 7680 + 704 * 4) < 0) break;
		}
		close(f); sleep(3);
	}
}
int main(int argc, char **argv)
{
	int show = argc > 1 && !strcmp(argv[1], "-s"); double t = now();
	setvbuf(stdout, 0, _IOLBF, 0);
	PFNEGLGETPLATFORMDISPLAYEXTPROC gpd = (void *)eglGetProcAddress("eglGetPlatformDisplayEXT"); need(gpd != 0, "eglGetPlatformDisplayEXT");
	EGLDisplay d = gpd(EGL_PLATFORM_SURFACELESS_MESA, EGL_DEFAULT_DISPLAY, 0); EGLint mj, mn; need(d != EGL_NO_DISPLAY, "display");
	need(eglInitialize(d, &mj, &mn), "eglInitialize"); eglBindAPI(EGL_OPENGL_ES_API);
	EGLint ca[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
	EGLContext c = eglCreateContext(d, EGL_NO_CONFIG_KHR, EGL_NO_CONTEXT, ca); need(c != EGL_NO_CONTEXT, "context");
	need(eglMakeCurrent(d, EGL_NO_SURFACE, EGL_NO_SURFACE, c), "make current");
	printf("EGL %d.%d %s\nGL_RENDERER %s\nGL_VERSION %s\nstarted in %.1f s\n", mj, mn, eglQueryString(d, EGL_VENDOR), glGetString(GL_RENDERER), glGetString(GL_VERSION), now() - t);
	GLuint fb, tx[2]; glGenTextures(2, tx); glBindTexture(GL_TEXTURE_2D, tx[0]);
	glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, N, N, 0, GL_RGBA, GL_UNSIGNED_BYTE, 0);
	glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
	glGenFramebuffers(1, &fb); glBindFramebuffer(GL_FRAMEBUFFER, fb); glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tx[0], 0);
	need(glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE, "frame buffer");
	glViewport(0, 0, N, N);
	t = now(); glClearColor(0.2, 0.4, 0.6, 1); glClear(GL_COLOR_BUFFER_BIT); finish("clear", t, 0); at("the middle", N / 2, N / 2, 51, 102, 153);
	static const char *vs = "attribute vec4 pos; attribute vec4 att; varying vec4 v; void main() { gl_Position = pos; v = att; }";
	static const float tri[] = { -0.9, -0.9, 1, 0, 0, 1,  0.9, -0.9, 0, 1, 0, 1,  0, 0.9, 0, 0, 1, 1 };
	t = now(); GLuint p = prog(vs, "precision mediump float; varying vec4 v; void main() { gl_FragColor = v; }"); printf("programs: %.1f ms\n", (now() - t) * 1e3);
	glEnableVertexAttribArray(0); glEnableVertexAttribArray(1);
	for (int i = 0; i < 2; i++) {
		t = now(); glUseProgram(p); glVertexAttribPointer(0, 2, GL_FLOAT, 0, 24, tri); glVertexAttribPointer(1, 4, GL_FLOAT, 0, 24, tri + 2);
		glDrawArrays(GL_TRIANGLES, 0, 3); finish(i ? "triangle again" : "triangle", t, i && show);
	}
	at("outside", 3, N - 4, 51, 102, 153); at("the middle", N / 2, N / 2, 64, 64, 128);
	/* a picture: 64 x 64, each quarter of one colour */
	static unsigned int pic[64 * 64];
	for (int i = 0; i < 64 * 64; i++) pic[i] = 0xff000000 | (i % 64 < 32 ? (i < 2048 ? 0x0000ff : 0x00ff00) : (i < 2048 ? 0xff0000 : 0xffffff));
	glBindTexture(GL_TEXTURE_2D, tx[1]); glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 64, 64, 0, GL_RGBA, GL_UNSIGNED_BYTE, pic);
	glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
	static const float rect[] = { -0.5, -0.5, 0, 0, 0, 1,  0.5, -0.5, 1, 0, 0, 1,  -0.5, 0.5, 0, 1, 0, 1,  0.5, 0.5, 1, 1, 0, 1 };
	p = prog(vs, "precision mediump float; varying vec4 v; uniform sampler2D s; uniform float a; void main() { gl_FragColor = vec4(texture2D(s, v.xy).rgb, a); }");
	glUseProgram(p); GLint a = glGetUniformLocation(p, "a");
	for (int i = 0; i < 2; i++) {
		glClearColor(0, 0, 0, 1); glClear(GL_COLOR_BUFFER_BIT); glFinish(); t = now();
		if (i) { glEnable(GL_BLEND); glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA); }
		glUniform1f(a, i ? 0.5 : 1); glVertexAttribPointer(0, 2, GL_FLOAT, 0, 24, rect); glVertexAttribPointer(1, 4, GL_FLOAT, 0, 24, rect + 2);
		glDrawArrays(GL_TRIANGLE_STRIP, 0, 4); finish(i ? "picture, half transparent" : "picture", t, show);
		int m = i ? 128 : 255;
		at("lower left", 192, 192, m, 0, 0); at("lower right", 320, 192, 0, 0, m); at("upper left", 192, 320, 0, m, 0); at("upper right", 320, 320, m, m, m); at("outside", 64, 64, 0, 0, 0);
	}
	printf("%s: %d errors\n", errors ? "FAIL" : "PASS", errors);
	return errors != 0;
}
