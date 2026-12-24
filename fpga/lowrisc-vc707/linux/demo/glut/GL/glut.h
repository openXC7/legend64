/* See LICENSE for license details.
 * glut.h: enough of GLUT for small programs, drawn by the Lumiere GPU through show.c (OpenGL in shared memory, copied to the
 * display: an X window, or the middle of the screen without X; SHOW_RECORD makes a movie instead, see show.h). One window;
 * the display, reshape, idle, keyboard and timer callbacks; glutSolid/WireSphere, Cube, Torus, Cone and Teapot-less shapes
 * through GLU. The window's size is its pixels on the screen; GLUT_SCALE=2 draws a quarter of them, each shown twice over. */
#pragma once
#include <GL/gl.h>
#include <GL/glu.h>
#ifdef __cplusplus
extern "C" {
#endif
#define GLUT_RGB 0
#define GLUT_RGBA 0
#define GLUT_SINGLE 0
#define GLUT_DOUBLE 2
#define GLUT_DEPTH 16
#define GLUT_ALPHA 8
#define GLUT_STENCIL 32
#define GLUT_MULTISAMPLE 128
#define GLUT_ELAPSED_TIME 700
#define GLUT_WINDOW_WIDTH 102
#define GLUT_WINDOW_HEIGHT 103
#define GLUT_KEY_LEFT 100
#define GLUT_KEY_UP 101
#define GLUT_KEY_RIGHT 102
#define GLUT_KEY_DOWN 103
void glutInit(int *argc, char **argv);
void glutInitDisplayMode(unsigned int mode);
void glutInitWindowSize(int w, int h);
void glutInitWindowPosition(int x, int y);
int glutCreateWindow(const char *title);
void glutSetWindowTitle(const char *title);
void glutDisplayFunc(void (*f)(void));
void glutReshapeFunc(void (*f)(int, int));
void glutIdleFunc(void (*f)(void));
void glutKeyboardFunc(void (*f)(unsigned char, int, int));
void glutSpecialFunc(void (*f)(int, int, int));
void glutTimerFunc(unsigned int ms, void (*f)(int), int value);
void glutPostRedisplay(void);
void glutSwapBuffers(void);
void glutMainLoop(void);
int glutGet(GLenum what);
void glutSolidSphere(GLdouble radius, GLint slices, GLint stacks);
void glutWireSphere(GLdouble radius, GLint slices, GLint stacks);
void glutSolidCone(GLdouble base, GLdouble height, GLint slices, GLint stacks);
void glutSolidCube(GLdouble size);
void glutSolidTorus(GLdouble inner, GLdouble outer, GLint sides, GLint rings);
#ifdef __cplusplus
}
#endif
