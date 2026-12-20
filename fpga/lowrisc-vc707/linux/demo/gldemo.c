/* See LICENSE for license details.
 * gldemo: OpenGL scenes for a small GPU: light and haze are worked out at the triangles' corners,
 * and what covers much of the picture is cheap. gldemo [-w width] [-h height] [-1] [-t seconds] [-o directory] [-x left] [-y top] [-f] [scene ...]
 * -1: pixels not doubled; -o: a picture of each scene; -f: for ever. In the window: space, the next scene; 1-7; q or Escape. */
#define GL_GLEXT_PROTOTYPES
#include <math.h>
#include <riscv_vector.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "show.h"
typedef struct { float m[16]; } Mat;
typedef struct { float p[3], n[3], c[3]; } Vtx;
typedef struct { float *s[9]; GLuint v, i; int nv, n; } Mesh;       /* s: p, n and c, each of x y z in an array of its own */
static float aspect; static const float PI = 3.14159265f;
static float frand(void) { return random() * (1.f / 2147483647.f); }

static Mat mul(Mat a, Mat b) { Mat r; for (int c = 0; c < 4; c++) for (int i = 0; i < 4; i++) { float s = 0; for (int k = 0; k < 4; k++) s += a.m[k * 4 + i] * b.m[c * 4 + k]; r.m[c * 4 + i] = s; } return r; }
static Mat move(float x, float y, float z) { return (Mat) { { 1,0,0,0, 0,1,0,0, 0,0,1,0, x,y,z,1 } }; }
static Mat turn(int axis, float a) { float c = cosf(a), s = sinf(a); Mat r = move(0, 0, 0); int i = (axis + 1) % 3, j = (axis + 2) % 3; r.m[i * 5] = c; r.m[j * 5] = c; r.m[i * 4 + j] = s; r.m[j * 4 + i] = -s; return r; }
static Mat view(float angle, float n, float f) { float t = 1 / tanf(angle / 2); Mat r = { { t / aspect,0,0,0, 0,t,0,0, 0,0,(f + n) / (n - f),-1, 0,0,2 * f * n / (n - f),0 } }; return r; }

static GLuint program(const char *vs, const char *fs)
{
	GLuint p = glCreateProgram(); GLint ok; char log[600];
	for (int i = 0; i < 2; i++) { GLuint h = glCreateShader(i ? GL_FRAGMENT_SHADER : GL_VERTEX_SHADER); const char *s[2] = { "#version 120\n", i ? fs : vs }; glShaderSource(h, 2, s, 0); glCompileShader(h); glGetShaderiv(h, GL_COMPILE_STATUS, &ok); if (!ok) { glGetShaderInfoLog(h, sizeof log, 0, log); fprintf(stderr, "shader: %s\n", log); exit(1); } glAttachShader(p, h); }
	glBindAttribLocation(p, 0, "p"); glBindAttribLocation(p, 1, "c"); glLinkProgram(p); glGetProgramiv(p, GL_LINK_STATUS, &ok);
	if (!ok) { glGetProgramInfoLog(p, sizeof log, 0, log); fprintf(stderr, "link: %s\n", log); exit(1); }
	return p;
}
/* This GPU runs the vertex shader for each corner of each triangle, also where triangles share it, so the processor's vector
 * unit does that work, once for each corner, and the GPU gets places and colours. M: the whole way; R: the turn alone.
 * LIT: a light from the upper left and a highlight; HAZE: into the distance; GLOBE: c.z becomes the light on a texture */
enum { PLAIN, LIT, HAZE, GLOBE }; static GLuint flat;
static Mesh mesh(const Vtx *v, int nv, const uint16_t *ix, int ni)
{
	Mesh m = { .n = ni, .nv = nv }; float *f = malloc(nv * 9 * sizeof *f); for (int k = 0; k < 9; k++) { m.s[k] = f + k * nv; for (int i = 0; v && i < nv; i++) m.s[k][i] = v[i].p[k]; }
	glGenBuffers(1, &m.v); glGenBuffers(1, &m.i); glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, m.i); glBufferData(GL_ELEMENT_ARRAY_BUFFER, ni * 2, ix, GL_STATIC_DRAW); return m;
}
static void attribs(void) { for (int i = 0; i < 2; i++) { glEnableVertexAttribArray(i); glVertexAttribPointer(i, i ? 3 : 4, GL_FLOAT, 0, 28, (const char *)0 + i * 16); } }
static int put(const Mesh *m, Mat M, Mat R, int how, float *out) /* 7 floats a corner */
{
	const float *a = M.m, *b = R.m;
	for (size_t i = 0, v; i < m->nv; i += v) {
		v = __riscv_vsetvl_e32m1(m->nv - i);
#define GET(K) __riscv_vle32_v_f32m1(m->s[K] + i, v)
#define DOT(f, x, y, z) __riscv_vfmacc(__riscv_vfmacc(__riscv_vfmul(x, (f)[0], v), (f)[1], y, v), (f)[2], z, v)
		vfloat32m1_t x = GET(0), y = GET(1), z = GET(2), q0, q1, q2, q3, c0, c1, c2, d, s;
#define ROW(K) __extension__ ({ float f[3] = { a[K], a[4 + K], a[8 + K] }; __riscv_vfadd(DOT(f, x, y, z), a[12 + K], v); })
		q0 = ROW(0); q1 = ROW(1); q2 = ROW(2); q3 = ROW(3);
		c0 = GET(6); c1 = GET(7); c2 = GET(8);
		if (how == LIT || how == GLOBE) {
			static const float L[2][3] = { { -.45f, .55f, .70f }, { -.66f, .42f, .62f } }, H[3] = { -.24f, .30f, .92f }; const float *l = L[how == GLOBE]; float f[3], g[3];
			for (int k = 0; k < 3; k++) { f[k] = b[4 * k] * l[0] + b[4 * k + 1] * l[1] + b[4 * k + 2] * l[2]; g[k] = b[4 * k] * H[0] + b[4 * k + 1] * H[1] + b[4 * k + 2] * H[2]; }  /* the light, turned the other way */
			x = GET(3); y = GET(4); z = GET(5); d = __riscv_vfmax(DOT(f, x, y, z), 0.f, v);
			if (how == GLOBE) c2 = __riscv_vfadd(__riscv_vfmul(d, 1.05f, v), .05f, v);
			else {
				s = __riscv_vfmax(DOT(g, x, y, z), 0.f, v); for (int k = 0; k < 4; k++) s = __riscv_vfmul(s, s, v);
				d = __riscv_vfadd(__riscv_vfmul(d, .84f, v), .16f, v); s = __riscv_vfmul(s, .75f, v);
				c0 = __riscv_vfmadd(c0, d, s, v); c1 = __riscv_vfmadd(c1, d, s, v); c2 = __riscv_vfmadd(c2, d, s, v);
			}
		} else if (how == HAZE) {
			d = __riscv_vfmin(__riscv_vfmax(__riscv_vfsub(__riscv_vfmul(q3, .040f, v), .30f, v), 0.f, v), 1.f, v); d = __riscv_vfmul(d, __riscv_vfrsub(d, 2.f, v), v);      /* c + (haze - c) d */
			c0 = __riscv_vfmacc(c0, d, __riscv_vfrsub(c0, .62f, v), v); c1 = __riscv_vfmacc(c1, d, __riscv_vfrsub(c1, .76f, v), v); c2 = __riscv_vfmacc(c2, d, __riscv_vfrsub(c2, .92f, v), v);
		}
		__riscv_vsseg7e32(out + 7 * i, __riscv_vcreate_v_f32m1x7(q0, q1, q2, q3, c0, c1, c2), v);
	}
	return m->nv * 28;
}
static void send(const Mesh *m, Mat M, Mat R, int how)
{
	static float out[7 * 8192]; int n = put(m, M, R, how, out);
	glBindBuffer(GL_ARRAY_BUFFER, m->v); glBufferData(GL_ARRAY_BUFFER, n, out, GL_STREAM_DRAW); glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, m->i); attribs(); glDrawElements(GL_TRIANGLES, m->n, GL_UNSIGNED_SHORT, 0);
}
static void draw(const Mesh *m, Mat P, Mat R, Mat T) { glUseProgram(flat); send(m, mul(P, mul(T, R)), R, LIT); }
static void hue(float h, float *c) { for (int i = 0; i < 3; i++) c[i] = .5f + .5f * cosf(2 * PI * (h + i / 3.f)); }
static void norm(float *v) { float l = 1 / sqrtf(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]); v[0] *= l; v[1] *= l; v[2] *= l; }
static int grid(uint16_t *ix, int a, int b, int wrap) /* the triangles of a x b squares; wrap: the last row meets the first */
{
	int n = 0, w = b + 1;
	for (int i = 0; i < a; i++) for (int j = 0; j < b; j++) { int r = i * w + j, s = ((wrap && i == a - 1) ? 0 : i + 1) * w + j; uint16_t q[6] = { r, s, r + 1, r + 1, s, s + 1 }; memcpy(ix + n, q, 12); n += 6; }
	return n;
}

/* 1: a torus knot */
static Mesh knot;
static void knot_at(float t, float *p) { float r = 1.f + .42f * cosf(3 * t); p[0] = r * cosf(2 * t); p[1] = r * sinf(2 * t); p[2] = .55f * sinf(3 * t); }
static void knot_init(void)
{
	enum { A = 120, B = 9 }; static Vtx v[A * (B + 1)]; static uint16_t ix[A * B * 6];
	for (int i = 0; i < A; i++) {
		float t = 2 * PI * i / A, p[3], q[3], d[3], u[3], w[3], l, c[3]; knot_at(t, p); knot_at(t + .01f, q); for (int k = 0; k < 3; k++) d[k] = q[k] - p[k]; norm(d);
		for (int k = 0; k < 3; k++) u[k] = p[k];
		l = u[0] * d[0] + u[1] * d[1] + u[2] * d[2]; for (int k = 0; k < 3; k++) u[k] -= l * d[k]; norm(u);
		w[0] = d[1] * u[2] - d[2] * u[1]; w[1] = d[2] * u[0] - d[0] * u[2]; w[2] = d[0] * u[1] - d[1] * u[0]; hue(i * 2.f / A, c);
		for (int j = 0; j <= B; j++) { float a = -2 * PI * j / B; Vtx *x = &v[i * (B + 1) + j]; for (int k = 0; k < 3; k++) { x->n[k] = cosf(a) * u[k] + sinf(a) * w[k]; x->p[k] = p[k] + .27f * x->n[k]; x->c[k] = .12f + .88f * c[k]; } }
	}
	knot = mesh(v, A * (B + 1), ix, grid(ix, A, B, 1));
}
static void knot_draw(float t) { glClearColor(.10f, .04f, .05f, 1); glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT); draw(&knot, view(.75f, 1, 20), mul(turn(0, t * .7f), turn(1, t * .9f)), move(0, 0, -4.9f)); }

/* 2: gears, after Brian Paul's */
static Mesh gear[3];
static Mesh make_gear(float r0, float r1, float width, int n, float td, const float *c)
{
	static Vtx v[6000]; static uint16_t ix[9000]; int nv = 0, ni = 0; float a = r1 - td / 2, b = r1 + td / 2, z = width / 2, st = 2 * PI / n / 4;
#define Q(P0, P1, P2, P3, N) do { float pp[4][3] = { P0, P1, P2, P3 }, nn[3] = N; int k0 = nv; for (int q = 0; q < 4; q++, nv++) { memcpy(v[nv].p, pp[q], 12); memcpy(v[nv].n, nn, 12); memcpy(v[nv].c, c, 12); } uint16_t o[6] = { k0, k0 + 1, k0 + 2, k0, k0 + 2, k0 + 3 }; memcpy(ix + ni, o, 12); ni += 6; } while (0)
#define V(...) { __VA_ARGS__ }
#define AT(r, k, zz) { (r) * cosf(g + (k) * st), (r) * sinf(g + (k) * st), zz }
	for (int i = 0; i < n; i++) {
		float g = 2 * PI * i / n;
		for (int s = 1; s >= -1; s -= 2) {              /* the two faces: the ring in two pieces, and the tooth */
			float y = s * z;
			if (s > 0) { Q(V(r0 * cosf(g), r0 * sinf(g), y), V(a * cosf(g), a * sinf(g), y), V(a * cosf(g + 3 * st), a * sinf(g + 3 * st), y), V(r0 * cosf(g + 4 * st), r0 * sinf(g + 4 * st), y), V(0, 0, 1));
				Q(V(r0 * cosf(g + 4 * st), r0 * sinf(g + 4 * st), y), V(a * cosf(g + 3 * st), a * sinf(g + 3 * st), y), V(a * cosf(g + 4 * st), a * sinf(g + 4 * st), y), V(r0 * cosf(g + 4 * st), r0 * sinf(g + 4 * st), y), V(0, 0, 1));
				Q(V(a * cosf(g), a * sinf(g), y), V(b * cosf(g + st), b * sinf(g + st), y), V(b * cosf(g + 2 * st), b * sinf(g + 2 * st), y), V(a * cosf(g + 3 * st), a * sinf(g + 3 * st), y), V(0, 0, 1)); }
			else { Q(V(r0 * cosf(g + 4 * st), r0 * sinf(g + 4 * st), y), V(a * cosf(g + 4 * st), a * sinf(g + 4 * st), y), V(a * cosf(g), a * sinf(g), y), V(r0 * cosf(g), r0 * sinf(g), y), V(0, 0, -1));
				Q(V(a * cosf(g + 3 * st), a * sinf(g + 3 * st), y), V(b * cosf(g + 2 * st), b * sinf(g + 2 * st), y), V(b * cosf(g + st), b * sinf(g + st), y), V(a * cosf(g), a * sinf(g), y), V(0, 0, -1)); }
		}
		float rr[5] = { a, b, b, a, a };
		for (int k = 0; k < 4; k++) {                   /* round the tooth */
			float x0 = rr[k] * cosf(g + k * st), y0 = rr[k] * sinf(g + k * st), x1 = rr[k + 1] * cosf(g + (k + 1) * st), y1 = rr[k + 1] * sinf(g + (k + 1) * st), m[3] = { y1 - y0, x0 - x1, 0 }; norm(m);
			Q(V(x0, y0, z), V(x0, y0, -z), V(x1, y1, -z), V(x1, y1, z), V(m[0], m[1], 0));
		}
		for (int k = 0; k < 4; k += 2) {                /* the hole */
			float g0 = g + k * st, g1 = g0 + 2 * st, gm = g0 + st;
			Q(V(r0 * cosf(g1), r0 * sinf(g1), z), V(r0 * cosf(g1), r0 * sinf(g1), -z), V(r0 * cosf(g0), r0 * sinf(g0), -z), V(r0 * cosf(g0), r0 * sinf(g0), z), V(-cosf(gm), -sinf(gm), 0));
		}
	}
	return mesh(v, nv, ix, ni);
}
static void gears_init(void)
{
	static const float c[3][3] = { { .85f, .12f, .05f }, { .05f, .75f, .18f }, { .18f, .28f, .95f } };
	gear[0] = make_gear(1, 4, 1, 20, .7f, c[0]); gear[1] = make_gear(.5f, 2, 2, 10, .7f, c[1]); gear[2] = make_gear(1.3f, 2, .5f, 10, .7f, c[2]);
}
static void gears_draw(float t)
{
	static const float at[3][2] = { { -3, -2 }, { 3.1f, -2 }, { -3.1f, 4.2f } }; float a = t * 1.2f, an[3] = { a, -2 * a - 9 * PI / 180, -2 * a - 25 * PI / 180 };
	Mat V = mul(turn(0, .35f), turn(1, .52f + .35f * sinf(t * .5f))), P = view(.62f, 5, 60);
	glClearColor(.12f, .10f, .08f, 1); glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
	for (int i = 0; i < 3; i++) { Mat o = mul(V, move(at[i][0], at[i][1], 0)), R = mul(V, turn(2, an[i])); draw(&gear[i], P, R, move(o.m[12], o.m[13], o.m[14] - 24)); }
}

/* 3: a ringed planet */
enum { PT = 128 }; static Mesh ball, ring; static GLuint ptex, pprog; static Mesh stars; enum { NSTAR = 220 };
static float lattice(int x, int y, int w, int s) { uint32_t h = (((x % w) + w) % w) * 374761393u + y * 668265263u + s * 2246822519u; h = (h ^ h >> 13) * 1274126177u; return ((h ^ h >> 16) & 0xffff) / 65535.f; }
static float noise(float x, float y, int w, int s) { int i = floorf(x), j = floorf(y); float f = x - i, g = y - j; f *= f * (3 - 2 * f); g *= g * (3 - 2 * g); return (lattice(i, j, w, s) * (1 - f) + lattice(i + 1, j, w, s) * f) * (1 - g) + (lattice(i, j + 1, w, s) * (1 - f) + lattice(i + 1, j + 1, w, s) * f) * g; }
static float fractal(float x, float y, int w, int s, int o) { float a = .5f, r = 0; for (int i = 0; i < o; i++) { r += a * noise(x, y, w, s + i); x *= 2; y *= 2; w *= 2; a *= .5f; } return r; }
static void planet_init(void)
{
	enum { A = 28, B = 14, RN = 48 }; static Vtx v[(A + 1) * (B + 1) + 4 * (RN + 1)]; static uint16_t ix[A * B * 6]; static uint32_t px[PT][2 * PT]; int n = 0;
	for (int i = 0; i <= A; i++) for (int j = 0; j <= B; j++) { float u = 2 * PI * i / A, w = PI * j / B; Vtx *x = &v[n++]; x->n[0] = sinf(w) * cosf(u); x->n[1] = cosf(w); x->n[2] = -sinf(w) * sinf(u); memcpy(x->p, x->n, 12); x->c[0] = (float)i / A; x->c[1] = (float)j / B; x->c[2] = 0; }
	ball = mesh(v, n, ix, grid(ix, A, B, 0));
	for (int y = 0; y < PT; y++) for (int x = 0; x < 2 * PT; x++) {
		float h = fractal(x * 8.f / (2 * PT), y * 4.f / PT, 8, 3, 5), lat = fabsf(y - PT / 2.f) / (PT / 2.f), cl = fractal(x * 8.f / (2 * PT) + 3, y * 7.f / PT, 8, 40, 3), c[3];
		if (h > .53f) { float k = (h - .53f) * 5; if (k > 1) k = 1; c[0] = .16f + .45f * k; c[1] = .46f - .08f * k; c[2] = .12f + .14f * k; } else { float k = h / .53f; c[0] = .02f; c[1] = .10f + .20f * k * k; c[2] = .30f + .38f * k; }
		if (lat + .25f * (h - .5f) > .84f) c[0] = c[1] = c[2] = .95f;
		cl = (cl - .50f) * 6; cl = cl < 0 ? 0 : cl > .9f ? .9f : cl; uint32_t o = 0xff000000; for (int k = 0; k < 3; k++) o |= (uint32_t)(255 * (c[k] * (1 - cl) + cl)) << 8 * k; px[y][x] = o;
	}
	glGenTextures(1, &ptex); glBindTexture(GL_TEXTURE_2D, ptex); glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, 2 * PT, PT, 0, GL_RGBA, GL_UNSIGNED_BYTE, px); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
	glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
	pprog = program("attribute vec4 p; attribute vec3 c; varying vec3 v; void main() { gl_Position = p; v = c; }", "uniform sampler2D s; varying vec3 v; void main() { gl_FragColor = vec4(texture2D(s, v.xy).bgr * v.z, 1.); }");
	static uint16_t rx[3 * RN * 6]; n = 0; int m = 0; static const float rr[4] = { 1.42f, 1.72f, 1.78f, 2.2f }, rc[4][3] = { { .30f, .26f, .20f }, { .85f, .72f, .52f }, { .10f, .09f, .08f }, { .62f, .56f, .50f } };
	for (int i = 0; i <= RN; i++) for (int k = 0; k < 4; k++) { float a = 2 * PI * i / RN; Vtx *x = &v[n++]; *x = (Vtx) { { rr[k] * cosf(a), 0, rr[k] * sinf(a) }, { 0, 1, 0 }, { rc[k][0], rc[k][1], rc[k][2] } }; }
	for (int i = 0; i < RN; i++) for (int k = 0; k < 3; k++) { int r = i * 4 + k; uint16_t q[6] = { r, r + 4, r + 1, r + 1, r + 4, r + 5 }; memcpy(rx + m, q, 12); m += 6; }
	ring = mesh(v, n, rx, m);
	static Vtx st[NSTAR * 3]; for (int i = 0; i < NSTAR; i++) { float x = 2 * frand() - 1, y = 2 * frand() - 1, b = .25f + .75f * frand(), s = b > .9f ? .008f : .0048f, c[3] = { b, b * (.8f + .2f * frand()), b * (.75f + .25f * frand()) }; float o[3][2] = { { 0, 0 }, { 2 * s, 0 }, { 0, 2 * s * aspect } }; for (int k = 0; k < 3; k++) { Vtx *q = &st[3 * i + k]; q->p[0] = x + o[k][0]; q->p[1] = y + o[k][1]; q->p[2] = .999f; memcpy(q->c, c, 12); } }
	static uint16_t sx[NSTAR * 3]; for (int i = 0; i < NSTAR * 3; i++) sx[i] = i;
	stars = mesh(st, NSTAR * 3, sx, NSTAR * 3);
}
static void planet_draw(float t)
{
	Mat P = view(.75f, 1, 20), T = move(.12f * sinf(t * .4f), 0, -5.3f), tilt = mul(turn(2, .38f), turn(0, .30f + .16f * sinf(t * .33f))), R = mul(tilt, turn(1, t * .45f)), a = mul(P, mul(T, R)), b = mul(P, mul(T, tilt));
	glClearColor(.03f, .005f, .01f, 1); glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);
	glUseProgram(flat); glDisable(GL_CULL_FACE); send(&stars, move(0, 0, 0), R, PLAIN); send(&ring, b, R, PLAIN); glEnable(GL_CULL_FACE);
	glUseProgram(pprog); glBindTexture(GL_TEXTURE_2D, ptex); send(&ball, a, R, GLOBE);
}

/* 4: flying over an island sea; what the ground is made of is worked out once */
enum { LM = 128, LX = 34, LZ = 30 }; static float *lh; static float (*lc)[3]; static Mesh land;
static void land_init(void)
{
	lh = malloc(LM * LM * sizeof *lh); lc = malloc(LM * LM * sizeof *lc); static uint16_t ix[LX * LZ * 6];
	for (int z = 0; z < LM; z++) for (int x = 0; x < LM; x++) { float a = 0, g = .5f, fx = x / 16.f, fz = z / 16.f; int w = LM / 16; for (int o = 0; o < 5; o++) { int i = fx, j = fz; float f = fx - i, h = fz - j; f *= f * (3 - 2 * f); h *= h * (3 - 2 * h); a += g * ((lattice(i, j % w, w, o) * (1 - f) + lattice(i + 1, j % w, w, o) * f) * (1 - h) + (lattice(i, (j + 1) % w, w, o) * (1 - f) + lattice(i + 1, (j + 1) % w, w, o) * f) * h); fx *= 2; fz *= 2; w *= 2; g *= .5f; } a = (a - .46f) * 9; lh[z * LM + x] = a < 0 ? 0 : a * (1 + .35f * a); }
	for (int z = 0; z < LM; z++) for (int x = 0; x < LM; x++) {
		float h = lh[z * LM + x], *c = lc[z * LM + x], n[3] = { h - lh[z * LM + (x + 1) % LM], .9f, h - lh[(z + 1) % LM * LM + x] }; norm(n); float l = .25f + .95f * fmaxf(0, n[0] * .55f + n[1] * .6f + n[2] * .3f);
		static const float k[5][4] = { { 0, .05f, .22f, .48f }, { .05f, .80f, .72f, .48f }, { .6f, .22f, .52f, .14f }, { 2.4f, .42f, .36f, .30f }, { 3.6f, .97f, .97f, 1.f } }; int q = h <= 0 ? 0 : h < .25f ? 1 : h < 1.7f ? 2 : h < 3.1f ? 3 : 4;
		if (!q) l = 1;
		for (int i = 0; i < 3; i++) c[i] = k[q][i + 1] * l;
	}
	land = mesh(0, (LX + 1) * (LZ + 1), ix, grid(ix, LZ, LX, 0));
}
static void land_draw(float t)
{
	float **q = land.s, z0 = t * 5.5f, x0 = 128 + 40 * sinf(t * .13f), bank = -.22f * cosf(t * .13f); int iz = z0, ix0 = floorf(x0), n = 0; static float eye = 4;
	for (int j = 0; j <= LZ; j++) for (int i = 0; i <= LX; i++) {
		int x = (ix0 + i - LX / 2) & (LM - 1), z = (iz + j) & (LM - 1), k = z * LM + x; float h = lh[k]; q[0][n] = i - LX / 2 - (x0 - ix0); q[1][n] = h; q[2][n] = -(j - (z0 - iz)) + 1; for (int c = 0; c < 3; c++) q[6 + c][n] = lc[k][c];
		if (!h) { float s = .05f * sinf(t * 3 + x * 1.9f + z * 1.1f) + .04f * sinf(t * 2.1f - x * .8f + z * 2.3f); q[1][n] = s; q[7][n] += .9f * s; q[8][n] += 1.1f * s; }
		n++;
	}
	float under = 0; for (int j = 0; j < 7; j++) for (int i = -1; i <= 1; i++) under = fmaxf(under, lh[((iz + j) & (LM - 1)) * LM + ((ix0 + i) & (LM - 1))]); eye += (under + 2.6f - eye) * .06f;
	Mat M = mul(view(1.0f, .5f, 60), mul(turn(2, bank), mul(turn(0, .24f), move(0, -eye, 0))));
	glClearColor(.92f, .76f, .62f, 1); glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT); glDisable(GL_CULL_FACE); glUseProgram(flat); send(&land, M, M, HAZE); glEnable(GL_CULL_FACE);
}

/* 5: fireworks: light added to light */
enum { NP = 700 }; static struct { float x, y, vx, vy, life, c[3]; } part[NP]; static GLuint pbuf;
static void fire_init(void) { glGenBuffers(1, &pbuf); }
static void fire_draw(float t)
{
	static float last, next; static struct { float p[4], c[3]; } v[NP * 6]; float dt = t - last; int n = 0; last = t; if (dt > 1 || dt < 0) { dt = .1f; next = t; }
	if (t >= next) {
		next = t + .45f + .5f * frand(); float x = 1.5f * frand() - .75f, y = .75f * frand(), h = frand(), c[3], sp = .5f + .35f * frand(); int k = 0, want = 130; hue(h, c);
		for (int i = 0; i < NP && k < want; i++) if (part[i].life <= 0) { float a = 2 * PI * frand(), u = 2 * frand() - 1, r = sp * sqrtf(1 - u * u) * (.9f + .1f * frand()); part[i].x = x; part[i].y = y; part[i].vx = r * cosf(a) / aspect; part[i].vy = r * sinf(a) + .12f; part[i].life = 1.2f + .8f * frand(); for (int q = 0; q < 3; q++) part[i].c[q] = .2f + .8f * (k % 5 ? c[q] : 1); k++; }
	}
	for (int i = 0; i < NP; i++) if (part[i].life > 0) {
		float d = 1 - .9f * dt; part[i].life -= dt; part[i].vx *= d; part[i].vy = part[i].vy * d - .42f * dt; part[i].x += part[i].vx * dt; part[i].y += part[i].vy * dt;
		float b = fminf(1, part[i].life * 1.1f), dx = -part[i].vx * .10f, dy = -part[i].vy * .10f, l = sqrtf(dx * dx * aspect * aspect + dy * dy) + 1e-4f, wx = dy / l * .013f / aspect, wy = -dx * aspect / l * .013f; if (b <= 0) continue;
		float q[6][3] = { { wx, wy, 1 }, { -wx, -wy, 1 }, { dx * 1.2f, dy * 1.2f, 0 }, { wx, wy, 1 }, { -wx, -wy, 1 }, { -dx * .12f, -dy * .12f, .8f } };      /* a bright head, and a tail that fades */
		for (int k = 0; k < 6; k++) { v[n].p[0] = part[i].x + q[k][0]; v[n].p[1] = part[i].y + q[k][1]; v[n].p[2] = 0; v[n].p[3] = 1; for (int j = 0; j < 3; j++) v[n].c[j] = part[i].c[j] * b * q[k][2]; n++; }
	}
	glClearColor(.07f, .02f, .02f, 1); glClear(GL_COLOR_BUFFER_BIT); glDisable(GL_DEPTH_TEST); glDisable(GL_CULL_FACE); glEnable(GL_BLEND); glBlendFunc(GL_ONE, GL_ONE); glUseProgram(flat);
	if (n) { glBindBuffer(GL_ARRAY_BUFFER, pbuf); glBufferData(GL_ARRAY_BUFFER, n * sizeof *v, v, GL_STREAM_DRAW); attribs(); glDrawArrays(GL_TRIANGLES, 0, n); }
	glDisable(GL_BLEND); glEnable(GL_CULL_FACE); glEnable(GL_DEPTH_TEST);
}

/* 6: down a tunnel that bends */
enum { TA = 30, TB = 20 }; static Mesh tube; static float rainbow[256][3];
static void tube_init(void)
{
	static uint16_t ix[TA * TB * 6]; int m = 0;
	for (int k = 0; k < TA * TB * 4; k += 4) { uint16_t o[6] = { k, k + 2, k + 1, k + 1, k + 2, k + 3 }; memcpy(ix + m, o, 12); m += 6; }
	tube = mesh(0, TA * TB * 4, ix, m); for (int i = 0; i < 256; i++) hue(i / 256.f, rainbow[i]);
}
static void tube_draw(float t)
{
	float d = t * 5, **q = tube.s, at[TA + 1][3], ring[TB + 1][2]; int n = 0; d -= 2 * floorf(d / 2); Mat M = mul(view(1.25f, .2f, 40), turn(2, .35f * t));
	float wx = .012f * sinf(t * .7f), wy = .012f * cosf(t * .53f); for (int i = 0; i <= TA; i++) { float z = i - d; at[i][0] = wx * z * z; at[i][1] = wy * z * z; at[i][2] = -.62f * z; }
	for (int j = 0; j <= TB; j++) { ring[j][0] = 1.35f * cosf(2 * PI * j / TB); ring[j][1] = 1.35f * sinf(2 * PI * j / TB); }
	for (int i = 0; i < TA; i++) { float f[2]; for (int k = 0; k < 2; k++) { f[k] = 1.08f - (i + k - d) * .040f; f[k] = f[k] < 0 ? 0 : f[k] > 1 ? 1 : f[k] * f[k]; }
		for (int j = 0; j < TB; j++) { const float *c = rainbow[(int)(256 * ((i + t * 2) * .12f + j * 2.f / TB)) & 255], b = (i + j) & 1 ? 1 : .22f; for (int k = 0; k < 4; k++, n++) { const float *e = at[i + (k & 1)], *g = ring[j + (k >> 1)]; q[0][n] = e[0] + g[0]; q[1][n] = e[1] + g[1]; q[2][n] = e[2]; for (int l = 0; l < 3; l++) q[6 + l][n] = c[l] * b * f[k & 1]; } } }
	glClearColor(0, 0, 0, 1); glClear(GL_COLOR_BUFFER_BIT); glDisable(GL_DEPTH_TEST); glDisable(GL_CULL_FACE); glUseProgram(flat); send(&tube, M, M, PLAIN); glEnable(GL_CULL_FACE); glEnable(GL_DEPTH_TEST);
}

static void cube_init(void), cube_draw(float);
static const struct { const char *name; void (*init)(void), (*draw)(float); } scene[] = { { "Torus knot", knot_init, knot_draw }, { "Gears", gears_init, gears_draw }, { "Ringed planet", planet_init, planet_draw }, { "Islands", land_init, land_draw }, { "Fireworks", fire_init, fire_draw }, { "Tunnel", tube_init, tube_draw }, { "All six on a cube", cube_init, cube_draw } };
enum { NS = sizeof scene / sizeof *scene }; static int ready[NS];
static void need(int k) { if (!ready[k]) { scene[k].init(); ready[k] = 1; } }

/* 7: the other six, live, on the faces of a cube. A frame draws one of the (at most three) faces that show, the one that
 * has waited longest, and then the cube */
enum { FS = 128 }; static struct { GLuint tex, fb; float when; } face[6]; static GLuint cprog; static Mesh box; static int screen_w, screen_h;
static void face_draw(int k, float t)
{
	float was = aspect; aspect = 1; glBindFramebuffer(GL_FRAMEBUFFER, face[k].fb); glViewport(0, 0, FS, FS); scene[k].draw(t); face[k].when = t;
	glEnable(GL_SCISSOR_TEST); glClearColor(.80f, .74f, .70f, 1);   /* a frame round it */
	for (int i = 0; i < 4; i++) { glScissor(i == 1 ? FS - 2 : 0, i == 3 ? FS - 2 : 0, i < 2 ? 2 : FS, i < 2 ? FS : 2); glClear(GL_COLOR_BUFFER_BIT); }
	glDisable(GL_SCISSOR_TEST); aspect = was; glBindFramebuffer(GL_FRAMEBUFFER, show_fb); glViewport(0, 0, screen_w, screen_h);
}
/* face k looks along axis k / 2, up or down; its right and its up */
static void face_axes(int k, float *n, float *r, float *u)
{
	static const signed char a[6][3][3] = { { { 0,0,1 }, { 1,0,0 }, { 0,1,0 } }, { { 1,0,0 }, { 0,0,-1 }, { 0,1,0 } }, { { 0,0,-1 }, { -1,0,0 }, { 0,1,0 } }, { { -1,0,0 }, { 0,0,1 }, { 0,1,0 } }, { { 0,1,0 }, { 1,0,0 }, { 0,0,-1 } }, { { 0,-1,0 }, { 1,0,0 }, { 0,0,1 } } };
	for (int i = 0; i < 3; i++) { n[i] = a[k][0][i]; r[i] = a[k][1][i]; u[i] = a[k][2][i]; }
}
static void cube_init(void)
{
	static Vtx v[24]; GLuint rb;
	glGenRenderbuffers(1, &rb); glBindRenderbuffer(GL_RENDERBUFFER, rb); glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT16, FS, FS);
	for (int k = 0; k < 6; k++) {
		float n[3], r[3], u[3]; face_axes(k, n, r, u);
		for (int q = 0; q < 4; q++) { float a = q & 1, b = q >> 1; for (int i = 0; i < 3; i++) v[4 * k + q].p[i] = n[i] + (2 * a - 1) * r[i] + (2 * b - 1) * u[i]; v[4 * k + q].c[0] = a; v[4 * k + q].c[1] = b; }
		need(k); glGenTextures(1, &face[k].tex); glBindTexture(GL_TEXTURE_2D, face[k].tex); glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, FS, FS, 0, GL_RGBA, GL_UNSIGNED_BYTE, 0);
		glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
		glGenFramebuffers(1, &face[k].fb); glBindFramebuffer(GL_FRAMEBUFFER, face[k].fb); glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, face[k].tex, 0); glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, rb);
		if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) fprintf(stderr, "cube: frame buffer\n");
		face_draw(k, 0);
	}
	box = mesh(v, 24, 0, 0); cprog = program("attribute vec4 p; attribute vec3 c; varying vec3 v; void main() { gl_Position = p; v = c; }", "uniform sampler2D s; varying vec3 v; void main() { gl_FragColor = vec4(texture2D(s, v.xy).rgb * v.z, 1.); }");
}
static void cube_draw(float t)
{
	Mat R = mul(turn(0, .5f + .45f * sinf(t * .31f)), turn(1, t * .42f)), T = move(0, 0, -4.7f), M = mul(view(.80f, 1, 20), mul(T, R)); int shows[6], old = -1; static float out[24 * 7];
	for (int k = 0; k < 6; k++) {
		float n[3], r[3], u[3], m[3]; face_axes(k, n, r, u); for (int i = 0; i < 3; i++) m[i] = R.m[i] * n[0] + R.m[4 + i] * n[1] + R.m[8 + i] * n[2];
		shows[k] = m[2] * 4.7f > 1; for (int i = 0; i < 4; i++) box.s[8][4 * k + i] = .55f + .5f * fmaxf(0, m[0] * -.35f + m[1] * .45f + m[2] * .82f); if (t < face[k].when) face[k].when = t - 1;
		if (shows[k] && (old < 0 || face[k].when < face[old].when)) old = k;
	}
	if (old >= 0) face_draw(old, t);
	glClearColor(.16f, .07f, .05f, 1); glClear(GL_COLOR_BUFFER_BIT); glDisable(GL_DEPTH_TEST); glUseProgram(cprog); glBindBuffer(GL_ARRAY_BUFFER, box.v); glBufferData(GL_ARRAY_BUFFER, put(&box, M, M, PLAIN, out), out, GL_STREAM_DRAW); attribs();
	for (int k = 0; k < 6; k++) if (shows[k]) { glBindTexture(GL_TEXTURE_2D, face[k].tex); glDrawArrays(GL_TRIANGLE_STRIP, 4 * k, 4); }
	glEnable(GL_DEPTH_TEST);
}
int main(int argc, char **argv)
{
	int w = 320, h = 240, s = 2, o, list[32], nl = 0, key = 0, loop = 0; double secs = 12; const char *dir = 0; char name[200];
	while ((o = getopt(argc, argv, "w:h:1t:o:x:y:f")) != -1) if (o == 'w') w = atoi(optarg) & ~15; else if (o == 'h') h = atoi(optarg) & ~1; else if (o == '1') s = 1; else if (o == 't') secs = atof(optarg); else if (o == 'o') dir = optarg; else if (o == 'x') show_x = atoi(optarg); else if (o == 'y') show_y = atoi(optarg); else if (o == 'f') loop = 1; else return 2;
	for (int i = optind; i < argc && nl < 32; i++) if (atoi(argv[i]) >= 1 && atoi(argv[i]) <= NS) list[nl++] = atoi(argv[i]) - 1;
	int once = (nl || dir) && !loop; if (!nl) for (; nl < NS; nl++) list[nl] = nl;
	if (w < 64 || h < 48 || w * s > 1920 || h * s > 1080) { fprintf(stderr, "gldemo: too large, or too small\n"); return 2; }
	setvbuf(stdout, 0, _IOLBF, 0); aspect = (float)w / h; screen_w = w; screen_h = h;
	if (show_open("gldemo", w, h, s)) return 1;
	printf("%s, OpenGL %s; %d x %d, shown %d x %d\n", glGetString(GL_RENDERER), glGetString(GL_VERSION), w, h, w * s, h * s);
	flat = program("attribute vec4 p; attribute vec3 c; varying vec3 v; void main() { gl_Position = p; v = c; }", "varying vec3 v; void main() { gl_FragColor = vec4(v.bgr, 1.); }");
	glEnable(GL_DEPTH_TEST); glEnable(GL_CULL_FACE); glCullFace(GL_BACK);
	for (int at = 0; key != 'q' && key != 0xff1b && key != -1; at = (at + 1) % nl) {
		int k = list[at], n = 0; double ms[4] = { 0 }, t0, t;
		if (key >= '1' && key < '1' + NS) k = key - '1';
		need(k);
		snprintf(name, sizeof name, "%d: %s", k + 1, scene[k].name); show_title(name);
		scene[k].draw(0); key = show_frame(); t0 = show_now();
		do { scene[k].draw(show_now() - t0); if (!key) key = show_frame(); else show_frame(); n++; for (int i = 0; i < 4; i++) ms[i] += show_ms[i]; t = show_now() - t0; } while (!key && t < secs);
		printf("%-16s %5.1f frames/s; a frame: processor %.1f ms, GPU %.1f, doubling %.1f, to the screen %.1f%s\n", name, n / t, ms[0] / n, ms[1] / n, ms[2] / n, ms[3] / n, glGetError() ? "; GL ERROR" : "");
		if (dir) { snprintf(name, sizeof name, "%s/scene%d.ppm", dir, k + 1); show_save(name); }
		if (once && at == nl - 1) break;
	}
	show_close();
	return 0;
}
