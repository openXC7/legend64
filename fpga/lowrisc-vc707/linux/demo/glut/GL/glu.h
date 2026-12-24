/* See LICENSE for license details.
 * glu.h: the part of GLU's interface that GLUT programs use, for the board's libGLU.so.1 (its header is not installed there) */
#pragma once
#include <GL/gl.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct GLUquadric GLUquadric;
typedef GLUquadric GLUquadricObj;
#define GLU_SMOOTH 100000
#define GLU_FLAT 100001
#define GLU_FILL 100012
#define GLU_OUTSIDE 100020
#define GLU_INSIDE 100021
void gluPerspective(GLdouble fovy, GLdouble aspect, GLdouble zNear, GLdouble zFar);
void gluOrtho2D(GLdouble left, GLdouble right, GLdouble bottom, GLdouble top);
void gluLookAt(GLdouble eyeX, GLdouble eyeY, GLdouble eyeZ, GLdouble centerX, GLdouble centerY, GLdouble centerZ, GLdouble upX, GLdouble upY, GLdouble upZ);
GLUquadric *gluNewQuadric(void);
void gluDeleteQuadric(GLUquadric *q);
void gluQuadricNormals(GLUquadric *q, GLenum normal);
void gluQuadricDrawStyle(GLUquadric *q, GLenum draw);
void gluQuadricOrientation(GLUquadric *q, GLenum orientation);
void gluQuadricTexture(GLUquadric *q, GLboolean texture);
void gluCylinder(GLUquadric *q, GLdouble base, GLdouble top, GLdouble height, GLint slices, GLint stacks);
void gluDisk(GLUquadric *q, GLdouble inner, GLdouble outer, GLint slices, GLint loops);
void gluPartialDisk(GLUquadric *q, GLdouble inner, GLdouble outer, GLint slices, GLint loops, GLdouble start, GLdouble sweep);
void gluSphere(GLUquadric *q, GLdouble radius, GLint slices, GLint stacks);
const GLubyte *gluErrorString(GLenum error);
#ifdef __cplusplus
}
#endif
