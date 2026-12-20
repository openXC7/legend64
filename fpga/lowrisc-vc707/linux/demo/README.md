# OpenGL scenes on the Lumiere GPU

`gldemo` shows six scenes one after another, then all six at once, live, on the faces of a turning cube. `glwindows.sh`
runs six programs at once, each in a window of its own. Build: `make gldemo` (`ROOT`: the board's root; `UAPI`: the
changed Lumiere driver's `include/uapi/drm`). Run as root, after `. ../gpu-env.sh`, in X or without it.

`gldemo [-w width] [-h height] [-1] [-t seconds] [-o directory] [-x left] [-y top] [-f] [scene ...]`; in the window:
space, the next scene; 1 to 7; q or Escape.

The GPU is small (75 MHz), so: the vector unit of the processor turns and lights the corners (this GPU runs the vertex
shader for each corner of each triangle, also where triangles share it), and the GPU draws the triangles, with colours
between the corners, textures and depth. It draws 320 x 240 in memory that `show.c` shares with OpenGL; the processor
doubles the pixels and the GPU copies them to the display. One frame is drawn while the one before it is shown. A window
partly under another goes through X instead.

Frames a second, 320 x 240 shown at 640 x 480, the GPU at 75 MHz:

| scene | | vertex shaders, no overlap of frames |
|---|---|---|
| torus knot, 2,160 triangles | 14.7 | 8.3 |
| gears | 19.4 | 13.1 |
| ringed planet | 14.4 | 10.4 |
| islands, 2,040 triangles | 10.3 | 7.3 |
| fireworks | 28.1 (with more sparks) | 25.7 |
| tunnel | 11.0 | 5.9 |
| cube of all six | 13.8 | 9.2 |

Six programs at once, 240 x 180 each shown at 480 x 360: about 4 to 5 frames a second each. The stars and the edges of
things have steps: there is no antialiasing, and textures are not smoothed. A picture moving under the display's scan
can show a tear: the copies do not wait for the frame.
