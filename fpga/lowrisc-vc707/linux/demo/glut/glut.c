/* See LICENSE for license details.
 * glut.c: GLUT on show.c, so that a small GLUT program draws on the Lumiere GPU (see GL/glut.h). The program draws in a
 * frame buffer of its own; glutSwapBuffers copies it, red and blue changed over (the display's order), to show.c's, which
 * shows it. Time for the timer callbacks is show.c's: frames at SHOW_FPS when recording, so a movie keeps the program's
 * own pace. GLUT_SCALE=2: drawn at half the window's size each way, every pixel shown twice over. */
#define GL_GLEXT_PROTOTYPES
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <GL/gl.h>
#include <GL/glext.h>
#include "GL/glut.h"
/* show.c's interface (show.h is for OpenGL ES, whose headers clash with desktop OpenGL's) */
int show_open(const char *title, int w, int h, int scale);
int show_frame(void);
void show_title(const char *s);
void show_close(void);
double show_now(void);
extern GLuint show_fb;
extern int show_x, show_y;

static int win_w = 300, win_h = 300, scale = 1, w, h, redisplay = 1, opened;
static void (*display_f)(void), (*reshape_f)(int, int), (*idle_f)(void), (*key_f)(unsigned char, int, int), (*special_f)(int, int, int);
static GLuint fb, color, depth, swap_prog;
static double t_start;
enum { TIMERS = 32 };
static struct { void (*f)(int); int value; double when; } timers[TIMERS];

void glutInit(int *argc, char **argv) { (void)argc; (void)argv; if (getenv("GLUT_SCALE")) scale = atoi(getenv("GLUT_SCALE")) == 2 ? 2 : 1; }
void glutInitDisplayMode(unsigned int mode) { (void)mode; }
void glutInitWindowSize(int ww, int hh) { win_w = ww; win_h = hh; }
void glutInitWindowPosition(int x, int y) { show_x = x; show_y = y; }
void glutDisplayFunc(void (*f)(void)) { display_f = f; }
void glutReshapeFunc(void (*f)(int, int)) { reshape_f = f; }
void glutIdleFunc(void (*f)(void)) { idle_f = f; }
void glutKeyboardFunc(void (*f)(unsigned char, int, int)) { key_f = f; }
void glutSpecialFunc(void (*f)(int, int, int)) { special_f = f; }
void glutPostRedisplay(void) { redisplay = 1; }
void glutSetWindowTitle(const char *title) { show_title(title); }

void glutTimerFunc(unsigned int ms, void (*f)(int), int value)
{
	for (int i = 0; i < TIMERS; i++) if (!timers[i].f) { timers[i].f = f; timers[i].value = value; timers[i].when = show_now() + ms * 1e-3; return; }
	fprintf(stderr, "glut: more than %d timers\n", TIMERS);
}

int glutGet(GLenum what)
{
	if (what == GLUT_ELAPSED_TIME) return (int)((show_now() - t_start) * 1e3);
	if (what == GLUT_WINDOW_WIDTH) return w;
	if (what == GLUT_WINDOW_HEIGHT) return h;
	return 0;
}

int glutCreateWindow(const char *title)
{
	static const char *vs = "#version 120\nvarying vec2 t; void main() { t = gl_Vertex.xy * .5 + .5; gl_Position = gl_Vertex; }";
	static const char *fs = "#version 120\nuniform sampler2D s; varying vec2 t; void main() { gl_FragColor = vec4(texture2D(s, t).bgr, 1.); }";
	GLint ok;
	if (opened) { fprintf(stderr, "glut: one window only\n"); return 0; }
	w = (win_w / scale) & ~3; h = win_h / scale;
	if (show_open(title, w, h, scale)) exit(1);
	opened = 1;
	glGenTextures(1, &color); glBindTexture(GL_TEXTURE_2D, color);
	glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
	glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, 0);
	glGenRenderbuffers(1, &depth); glBindRenderbuffer(GL_RENDERBUFFER, depth); glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT16, w, h);
	glGenFramebuffers(1, &fb); glBindFramebuffer(GL_FRAMEBUFFER, fb);
	glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, color, 0);
	glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, depth);
	if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) { fprintf(stderr, "glut: frame buffer\n"); exit(1); }
	swap_prog = glCreateProgram();
	for (int i = 0; i < 2; i++) {
		GLuint s = glCreateShader(i ? GL_FRAGMENT_SHADER : GL_VERTEX_SHADER); glShaderSource(s, 1, i ? &fs : &vs, 0); glCompileShader(s);
		glGetShaderiv(s, GL_COMPILE_STATUS, &ok); if (!ok) { fprintf(stderr, "glut: shader\n"); exit(1); }
		glAttachShader(swap_prog, s);
	}
	glLinkProgram(swap_prog); glGetProgramiv(swap_prog, GL_LINK_STATUS, &ok); if (!ok) { fprintf(stderr, "glut: link\n"); exit(1); }
	glViewport(0, 0, w, h);
	printf("%s, OpenGL %s; %d x %d, shown %d x %d\n", glGetString(GL_RENDERER), glGetString(GL_VERSION), w, h, w * scale, h * scale);
	t_start = show_now();
	return 1;
}

/* the program's picture to show.c's, red and blue changed over, its state as it was */
void glutSwapBuffers(void)
{
	GLint prog, tex, unit, vp[4];
	if (getenv("GLUT_BLIT")) {                      /* test: a plain copy, red and blue changed over */
		glBindFramebuffer(GL_READ_FRAMEBUFFER, fb); glBindFramebuffer(GL_DRAW_FRAMEBUFFER, show_fb);
		glBlitFramebuffer(0, 0, w, h, 0, 0, w, h, GL_COLOR_BUFFER_BIT, GL_NEAREST);
		int k = show_frame(); glBindFramebuffer(GL_FRAMEBUFFER, fb);
		if (k == -1 || k == 'q' || k == 0xff1b) { show_close(); exit(0); }
		return;
	}
	glGetIntegerv(GL_CURRENT_PROGRAM, &prog); glGetIntegerv(GL_ACTIVE_TEXTURE, &unit); glGetIntegerv(GL_VIEWPORT, vp);
	glPushAttrib(GL_ALL_ATTRIB_BITS); glPushClientAttrib(GL_CLIENT_ALL_ATTRIB_BITS);
	glActiveTexture(GL_TEXTURE0); glGetIntegerv(GL_TEXTURE_BINDING_2D, &tex);
	glDisable(GL_DEPTH_TEST); glDisable(GL_CULL_FACE); glDisable(GL_BLEND); glDisable(GL_LIGHTING); glDisable(GL_SCISSOR_TEST); glDisable(GL_STENCIL_TEST);
	glColorMask(1, 1, 1, 1);
	glBindFramebuffer(GL_FRAMEBUFFER, show_fb); glViewport(0, 0, w, h);
	glUseProgram(swap_prog); glUniform1i(glGetUniformLocation(swap_prog, "s"), 0); glBindTexture(GL_TEXTURE_2D, color);
	glBegin(GL_TRIANGLE_STRIP); glVertex2f(-1, -1); glVertex2f(1, -1); glVertex2f(-1, 1); glVertex2f(1, 1); glEnd();
	int key = show_frame();                         /* (show.c binds its next buffer) */
	glBindTexture(GL_TEXTURE_2D, tex); glActiveTexture(unit); glUseProgram(prog);
	glPopClientAttrib(); glPopAttrib();
	glBindFramebuffer(GL_FRAMEBUFFER, fb); glViewport(vp[0], vp[1], vp[2], vp[3]);
	if (key == -1 || key == 'q' || key == 0xff1b) { show_close(); exit(0); }
	if (key >= 0xff51 && key <= 0xff54 && special_f) special_f(key == 0xff51 ? GLUT_KEY_LEFT : key == 0xff52 ? GLUT_KEY_UP : key == 0xff53 ? GLUT_KEY_RIGHT : GLUT_KEY_DOWN, 0, 0);
	else if (key > 0 && key < 256 && key_f) key_f((unsigned char)key, 0, 0);
}

/* SHOW_RECORD with GLUT_SECONDS: the movie ends after that much of the program's time */
void glutMainLoop(void)
{
	double end = getenv("GLUT_SECONDS") ? atof(getenv("GLUT_SECONDS")) : 0;
	if (!opened) return;
	glBindFramebuffer(GL_FRAMEBUFFER, fb);
	if (reshape_f) reshape_f(w, h); else glViewport(0, 0, w, h);
	for (;;) {
		double now = show_now();
		for (int i = 0; i < TIMERS; i++) if (timers[i].f && timers[i].when <= now) { void (*f)(int) = timers[i].f; timers[i].f = 0; f(timers[i].value); }
		if (idle_f) idle_f();
		if (redisplay && display_f) { redisplay = 0; display_f(); }
		else if (getenv("SHOW_RECORD")) glutSwapBuffers(); /* time only moves with frames when recording */
		if (end > 0 && now - t_start >= end) { show_close(); exit(0); }
	}
}

static void quadric(GLdouble r, GLint slices, GLint stacks, GLenum style)
{
	GLUquadric *q = gluNewQuadric(); gluQuadricNormals(q, GLU_SMOOTH); gluQuadricDrawStyle(q, style); gluSphere(q, r, slices, stacks); gluDeleteQuadric(q);
}
void glutSolidSphere(GLdouble r, GLint slices, GLint stacks) { quadric(r, slices, stacks, GLU_FILL); }
void glutWireSphere(GLdouble r, GLint slices, GLint stacks) { quadric(r, slices, stacks, 100011 /* GLU_LINE */); }
void glutSolidCone(GLdouble base, GLdouble height, GLint slices, GLint stacks)
{
	GLUquadric *q = gluNewQuadric(); gluQuadricNormals(q, GLU_SMOOTH); gluCylinder(q, base, 0, height, slices, stacks);
	glPushMatrix(); glRotatef(180, 1, 0, 0); gluDisk(q, 0, base, slices, 1); glPopMatrix(); gluDeleteQuadric(q);
}
void glutSolidCube(GLdouble size)
{
	static const GLfloat n[6][3] = { { -1, 0, 0 }, { 0, 1, 0 }, { 1, 0, 0 }, { 0, -1, 0 }, { 0, 0, 1 }, { 0, 0, -1 } };
	static const int f[6][4] = { { 0, 1, 2, 3 }, { 3, 2, 6, 7 }, { 7, 6, 5, 4 }, { 4, 5, 1, 0 }, { 5, 6, 2, 1 }, { 7, 4, 0, 3 } };
	GLfloat v[8][3], s = (GLfloat)size / 2;
	for (int i = 0; i < 8; i++) { v[i][0] = (i == 0 || i == 1 || i == 2 || i == 3) ? -s : s; v[i][1] = (i == 0 || i == 1 || i == 4 || i == 5) ? -s : s; v[i][2] = (i == 0 || i == 3 || i == 4 || i == 7) ? -s : s; }
	glBegin(GL_QUADS);
	for (int i = 5; i >= 0; i--) { glNormal3fv(n[i]); for (int k = 0; k < 4; k++) glVertex3fv(v[f[i][k]]); }
	glEnd();
}
void glutSolidTorus(GLdouble inner, GLdouble outer, GLint sides, GLint rings)
{
	for (int i = 0; i < rings; i++) {
		glBegin(GL_QUAD_STRIP);
		for (int j = 0; j <= sides; j++)
			for (int k = 1; k >= 0; k--) {
				double a = (i + k) * 2 * M_PI / rings, b = j * 2 * M_PI / sides, c = cos(b), x = cos(a), y = sin(a);
				glNormal3d(x * c, y * c, sin(b)); glVertex3d(x * (outer + inner * c), y * (outer + inner * c), inner * sin(b));
			}
		glEnd();
	}
}
