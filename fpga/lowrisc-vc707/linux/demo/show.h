/* See LICENSE for license details.
 * show.h: OpenGL ES 2 on the Lumiere GPU straight to the screen. OpenGL draws into memory that legend_gpu.c shares with
 * it; the processor's vector unit doubles the pixels along the rows (if asked), and the GPU copies the rows, doubled, to
 * the display: in the place of an X window, or of the middle of the screen without X. With SHOW_RECORD=file (- for
 * standard output), the frames go there instead, as raw RGB, w x h, at SHOW_FPS (25) of the program's time (show.c). */
#pragma once
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
int show_open(const char *title, int w, int h, int scale);      /* 0 is right; then draw, w x h (w a multiple of 4), with
                                                                   red and blue changed over: the display's order */
int show_frame(void);                                           /* shows what is drawn; a key, or 0; -1: closed */
void show_title(const char *s);
int show_save(const char *file);
void show_close(void);
double show_now(void);                                          /* seconds */
extern double show_ms[4];                                       /* of the last frame: until sent, GPU, doubling, copy */
extern GLuint show_fb;                                          /* what to draw in, after drawing somewhere else */
extern int show_x, show_y;                                      /* where, if not the middle */
extern int show_shared;                                         /* 0: by glReadPixels */
