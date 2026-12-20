/* See LICENSE for license details.
 * legend_drv.c: an X server's display driver for the frame buffer of legend64 on the VC707 with the Lumiere GPU.
 *
 * X draws in a picture of the screen in ordinary, cached memory (the shadow), and what has changed is copied to the
 * display's memory, which is slow for the processor, by the GPU. The larger fills and copies (windows moved, text
 * scrolled, pixmaps shown) are the GPU's too, by EXA; all else, and what is too small to be worth asking the GPU for,
 * the processor does. Without the GPU, or after an error of it, the processor does everything.
 * The mode and the console are the frame buffer device's (fbdevhw), as in xf86-video-fbdev, which this follows. */
#include <string.h>
#include <xorg-server.h>
#include <xf86.h>
#include <xf86_OSproc.h>
#include <xf86Module.h>
#include <fbdevhw.h>
#include <fb.h>
#include <fbpict.h>
#include <glyphstr.h>
#include <micmap.h>
#include <mipointer.h>
#include <damage.h>
#include <exa.h>
#include "legend_gpu.h"

enum { SHOW_MS = 16, SMALL = 12000, TINY = 1024, MAXBOX = 24 };  /* pixels from which the GPU is the faster; boxes shown one by one */

/* a pixmap's memory: in the arena, where the GPU reaches it too, or the C library's */
typedef struct { uint8_t *p; int pitch; Bool gpu, own; uint32_t mark; } Pix;
/* the arena's memory, in a list by address; mark: the GPU may be using it until then */
typedef struct Block { struct Block *next; uint8_t *p; size_t n; Bool used; uint32_t mark; } Block;

typedef struct {
	EntityInfoPtr ent;
	CloseScreenProcPtr CloseScreen;
	CreateScreenResourcesProcPtr CreateScreenResources;
	ScreenBlockHandlerProcPtr BlockHandler;
	GlyphsProcPtr Glyphs;
	OptionInfoPtr options;
	uint8_t *fb, *shadow;
	int pitch, fbpitch, w, h;
	Bool gpu;
	Block *blocks;
	DamagePtr damage;
	uint32_t shown; CARD32 when; Bool showing;
	ExaDriverPtr exa;
	uint32_t pixel;
	Pix *src;
	unsigned long n[6];                             /* fills, copies: by the GPU, by the processor; shown: likewise */
} Rec;
#define REC(s) ((Rec *)(s)->driverPrivate)
#define RECP(p) REC(xf86ScreenToScrn((p)->drawable.pScreen))

enum { OPT_FBDEV, OPT_GPU, OPT_ACCEL, OPT_POOL };
static const OptionInfoRec Options[] = {
	{ OPT_FBDEV, "fbdev", OPTV_STRING, { 0 }, FALSE },
	{ OPT_GPU, "gpu", OPTV_STRING, { 0 }, FALSE },
	{ OPT_ACCEL, "Accel", OPTV_BOOLEAN, { 0 }, FALSE },
	{ OPT_POOL, "PixmapMB", OPTV_INTEGER, { 0 }, FALSE },
	{ -1, NULL, OPTV_NONE, { 0 }, FALSE } };

/* ---- memory for pixmaps ---- */
static Block *take(Rec *r, size_t n)
{
	n = (n + 4095) & ~(size_t)4095;
	for (Block *b = r->blocks; b; b = b->next) if (!b->used && b->n >= n) {
		if (b->n > n) { Block *c = calloc(1, sizeof *c); if (!c) return NULL; *c = *b; c->p += n; c->n -= n; b->next = c; b->n = n; }
		b->used = TRUE;
		return b;
	}
	return NULL;
}
static void give(Rec *r, uint8_t *p, uint32_t mark)
{
	Block *q = NULL, *b = r->blocks, *c;
	while (b && b->p != p) { q = b; b = b->next; }
	if (!b) return;
	b->used = FALSE; b->mark = mark;
	if ((c = b->next) && !c->used) { if ((int32_t)(c->mark - b->mark) > 0) b->mark = c->mark; b->n += c->n; b->next = c->next; free(c); }
	if (q && !q->used) { if ((int32_t)(b->mark - q->mark) > 0) q->mark = b->mark; q->n += b->n; q->next = b->next; free(b); }
}

static void *CreatePixmap2(ScreenPtr s, int w, int h, int depth, int usage, int bpp, int *pitch)
{
	Rec *r = REC(xf86ScreenToScrn(s)); Pix *x = calloc(1, sizeof *x); Block *b;
	if (!x) return NULL;
	x->pitch = *pitch = (int)((((size_t)w * bpp + 7) / 8 + 63) & ~(size_t)63);
	if (!w || !h) return x;                         /* (the screen's own: ModifyPixmapHeader says where) */
	x->own = TRUE;
	if (r->gpu && bpp == 32 && w >= GPU_COPY_MIN && w <= 8192 && h <= 8192 && w * h >= SMALL && (b = take(r, (size_t)x->pitch * h))) { x->gpu = TRUE; x->p = b->p; x->mark = b->mark; }
	else if (!(x->p = malloc((size_t)x->pitch * h))) { free(x); return NULL; }
	return x;
}
static void DestroyPixmap(ScreenPtr s, void *v)
{
	Pix *x = v;
	if (x && x->own) { if (x->gpu) give(REC(xf86ScreenToScrn(s)), x->p, x->mark); else free(x->p); }
	free(x);
}
static Bool ModifyPixmapHeader(PixmapPtr p, int w, int h, int depth, int bpp, int kind, void *data)
{
	Rec *r = RECP(p); Pix *x = exaGetPixmapDriverPrivate(p);
	if (!x || !data) return FALSE;                  /* (the server's own does it) */
	miModifyPixmapHeader(p, w, h, depth, bpp, kind, NULL);
	if (x->own) { if (x->gpu) give(r, x->p, x->mark); else free(x->p); }
	x->own = FALSE; x->p = data; x->gpu = r->gpu && data == r->shadow; x->mark = gpu_mark();
	if (kind > 0) x->pitch = kind;
	return TRUE;
}
static Bool IsOffscreen(PixmapPtr p) { return exaGetPixmapDriverPrivate(p) != NULL; }
static Bool PrepareAccess(PixmapPtr p, int index)
{
	Pix *x = exaGetPixmapDriverPrivate(p);
	if (!x) return FALSE;
	if (x->gpu) gpu_wait(x->mark);
	p->devPrivate.ptr = x->p;
	return TRUE;
}
static void FinishAccess(PixmapPtr p, int index) { p->devPrivate.ptr = NULL; }

/* ---- fills and copies ---- */
static Bool fit(PixmapPtr p, int alu, Pixel mask)
{
	Pix *x = exaGetPixmapDriverPrivate(p);
	return x && x->gpu && !gpu_failed() && p->drawable.bitsPerPixel == 32 && alu == GXcopy && EXA_PM_IS_SOLID(&p->drawable, mask);
}
static Bool PrepareSolid(PixmapPtr p, int alu, Pixel mask, Pixel fg) { RECP(p)->pixel = fg; return fit(p, alu, mask); }
static void Solid(PixmapPtr p, int x1, int y1, int x2, int y2)
{
	Rec *r = RECP(p); Pix *x = exaGetPixmapDriverPrivate(p); int w = x2 - x1, h = y2 - y1;
	if (w <= 0 || h <= 0) return;
	if (w * h >= SMALL && !gpu_failed()) {
		gpu_fill(gpu_arena(x->p), x->pitch, p->drawable.height, x1, y1, w, h, r->pixel);
		x->mark = gpu_mark(); r->n[0]++;
	} else {
		gpu_wait(x->mark); r->n[1]++;
		pixman_fill((uint32_t *)x->p, x->pitch / 4, 32, x1, y1, w, h, r->pixel);
	}
}
static Bool PrepareCopy(PixmapPtr s, PixmapPtr d, int dx, int dy, int alu, Pixel mask)
{
	RECP(d)->src = exaGetPixmapDriverPrivate(s);
	return fit(d, alu, mask) && fit(s, alu, FB_ALLONES);
}
static void Copy(PixmapPtr d, int sx, int sy, int dx, int dy, int w, int h)
{
	Rec *r = RECP(d); Pix *x = exaGetPixmapDriverPrivate(d), *s = r->src;
	if (w <= 0 || h <= 0) return;
	if (w * h >= SMALL && w >= GPU_COPY_MIN && !gpu_failed()) {
		gpu_copy(gpu_arena(s->p), s->pitch, sx, sy, gpu_arena(x->p), x->pitch, dx, dy, w, h);
		x->mark = s->mark = gpu_mark(); r->n[2]++;
	} else {
		uint8_t *a = s->p + (size_t)sy * s->pitch + sx * 4, *b = x->p + (size_t)dy * x->pitch + dx * 4;
		gpu_wait(x->mark); gpu_wait(s->mark); r->n[3]++;
		if (b <= a) for (int i = 0; i < h; i++) memmove(b + (size_t)i * x->pitch, a + (size_t)i * s->pitch, w * 4);
		else for (int i = h; i--;) memmove(b + (size_t)i * x->pitch, a + (size_t)i * s->pitch, w * 4);
	}
}
static void Done(PixmapPtr p) { if (!gpu_failed()) gpu_flush(); }
static void WaitMarker(ScreenPtr s, int marker) { gpu_sync(); }

/* ---- smooth text: a line at a time by the processor (EXA would go letter by letter) ---- */
static PixmapPtr pixmap_of(PicturePtr c)
{
	if (!c || !c->pDrawable) return NULL;
	return c->pDrawable->type == DRAWABLE_WINDOW ? c->pDrawable->pScreen->GetWindowPixmap((WindowPtr)c->pDrawable) : (PixmapPtr)c->pDrawable;
}
static void Glyphs(CARD8 op, PicturePtr src, PicturePtr dst, PictFormatPtr format, INT16 sx, INT16 sy, int nlist, GlyphListPtr list, GlyphPtr *glyphs)
{
	ScreenPtr s = dst->pDrawable->pScreen; PixmapPtr d = pixmap_of(dst), c = pixmap_of(src), p; int n = 0;
	if (dst->alphaMap || src->alphaMap) { REC(xf86ScreenToScrn(s))->Glyphs(op, src, dst, format, sx, sy, nlist, list, glyphs); return; }
	for (int i = 0; i < nlist; i++) n += list[i].len;
	PrepareAccess(d, 0);
	if (c) PrepareAccess(c, 1);
	for (int i = 0; i < n; i++) if ((p = pixmap_of(GetGlyphPicture(glyphs[i], s)))) PrepareAccess(p, 2);
	fbGlyphs(op, src, dst, format, sx, sy, nlist, list, glyphs);
	for (int i = 0; i < n; i++) if ((p = pixmap_of(GetGlyphPicture(glyphs[i], s)))) FinishAccess(p, 2);
	if (c) FinishAccess(c, 1);
	FinishAccess(d, 0);
}

/* ---- showing ---- */
static void show(ScrnInfoPtr sc, ScreenPtr s, void *timeout)
{
	Rec *r = REC(sc); RegionPtr g = DamageRegion(r->damage); Pix *x; BoxPtr b; BoxRec all; int n; CARD32 now; long area = 0;
	if (!sc->vtSema || !RegionNotEmpty(g)) return;
	now = GetTimeInMillis();
	/* not oftener than the display can tell, nor while the GPU still has the last to do: what is drawn meanwhile goes at once */
	if (r->gpu && !gpu_failed() && (now - r->when < SHOW_MS || (r->showing && !gpu_done(r->shown)))) { AdjustWaitForDelay(timeout, 2); return; }
	r->when = now; r->showing = FALSE;
	x = exaGetPixmapDriverPrivate(s->GetScreenPixmap(s));
	n = RegionNumRects(g); b = RegionRects(g);
	if (n > MAXBOX) { all = *RegionExtents(g); b = &all; n = 1; }
	for (int i = 0; i < n; i++) area += (long)(b[i].x2 - b[i].x1) * (b[i].y2 - b[i].y1);
	if (r->gpu && !gpu_failed() && area > TINY) {
		for (; n--; b++) {                      /* (whole lines of 64 bytes: the copy unit's best, and never too narrow) */
			int x1 = max(b->x1, 0) & ~15, x2 = min((b->x2 + 15) & ~15, r->w), y1 = max(b->y1, 0), y2 = min(b->y2, r->h);
			if (x2 - x1 < GPU_COPY_MIN) x1 = x2 - 16;
			if (y2 > y1 && x2 > x1) gpu_copy(gpu_arena(r->shadow), r->pitch, x1, y1, gpu_screen(0), r->fbpitch, x1, y1, x2 - x1, y2 - y1);
		}
		r->shown = gpu_mark(); r->showing = TRUE; r->n[4]++;
		gpu_flush();
	} else {
		if (x && x->gpu) gpu_wait(x->mark);
		r->n[5]++;
		for (; n--; b++) for (int y = max(b->y1, 0); y < min(b->y2, r->h); y++) {
			int x1 = max(b->x1, 0) & ~1, x2 = min((b->x2 + 1) & ~1, r->w);
			if (x2 > x1) memcpy(r->fb + (size_t)y * r->fbpitch + x1 * 4, r->shadow + (size_t)y * r->pitch + x1 * 4, (x2 - x1) * 4);
		}
	}
	DamageEmpty(r->damage);
}
static void LegendBlock(ScreenPtr s, void *timeout)
{
	ScrnInfoPtr sc = xf86ScreenToScrn(s); Rec *r = REC(sc);
	s->BlockHandler = r->BlockHandler; s->BlockHandler(s, timeout); r->BlockHandler = s->BlockHandler; s->BlockHandler = LegendBlock;
	show(sc, s, timeout);
}
static void all_changed(ScrnInfoPtr sc)
{
	ScreenPtr s = xf86ScrnToScreen(sc); Rec *r = REC(sc); BoxRec b = { 0, 0, r->w, r->h }; RegionRec g;
	if (!r->damage) return;
	RegionInit(&g, &b, 1); DamageDamageRegion(&s->GetScreenPixmap(s)->drawable, &g); RegionUninit(&g);
}
static Bool CreateScreenResources(ScreenPtr s)
{
	ScrnInfoPtr sc = xf86ScreenToScrn(s); Rec *r = REC(sc); Bool ok; PixmapPtr p;
	s->CreateScreenResources = r->CreateScreenResources; ok = s->CreateScreenResources(s); s->CreateScreenResources = CreateScreenResources;
	if (!ok) return FALSE;
	p = s->GetScreenPixmap(s);
	if (!(r->damage = DamageCreate(NULL, NULL, DamageReportNone, TRUE, s, NULL))) return FALSE;
	DamageRegister(&p->drawable, r->damage);
	return TRUE;
}

/* ---- the server's calls ---- */
static Bool EnterVT(ScrnInfoPtr sc) { if (!fbdevHWEnterVT(sc)) return FALSE; sc->vtSema = TRUE; all_changed(sc); return TRUE; }
static void LeaveVT(ScrnInfoPtr sc) { gpu_sync(); fbdevHWLeaveVT(sc); }
static void FreeScreen(ScrnInfoPtr sc) { if (sc->driverPrivate) { free(REC(sc)->options); free(sc->driverPrivate); sc->driverPrivate = NULL; } fbdevHWFreeRec(sc); }

static Bool CloseScreen(ScreenPtr s)
{
	ScrnInfoPtr sc = xf86ScreenToScrn(s); Rec *r = REC(sc); Bool ok;
	xf86DrvMsg(sc->scrnIndex, X_INFO, "fills: %lu by the GPU, %lu by the processor; copies: %lu, %lu; shown: %lu, %lu\n", r->n[0], r->n[1], r->n[2], r->n[3], r->n[4], r->n[5]);
	gpu_sync();
	if (r->damage) { DamageUnregister(r->damage); DamageDestroy(r->damage); r->damage = NULL; }
	s->BlockHandler = r->BlockHandler; s->CreateScreenResources = r->CreateScreenResources; s->CloseScreen = r->CloseScreen;
	ok = s->CloseScreen(s);                         /* (EXA frees its pixmaps in here) */
	if (sc->vtSema) fbdevHWRestore(sc);
	fbdevHWUnmapVidmem(sc);
	if (r->gpu) gpu_close(); else free(r->shadow);
	while (r->blocks) { Block *b = r->blocks; r->blocks = b->next; free(b); }
	r->gpu = FALSE; r->shadow = NULL; sc->vtSema = FALSE;
	return ok;
}

static Bool ScreenInit(ScreenPtr s, int argc, char **argv)
{
	ScrnInfoPtr sc = xf86ScreenToScrn(s); Rec *r = REC(sc); int mb = 24; const char *dev = xf86GetOptValString(r->options, OPT_GPU);
	ExaDriverPtr e; VisualPtr v; PictureScreenPtr ps; size_t screen;
	if (!(r->fb = fbdevHWMapVidmem(sc))) return FALSE;
	r->fb += fbdevHWLinearOffset(sc); r->fbpitch = fbdevHWGetLineLength(sc);
	fbdevHWSave(sc);
	if (!fbdevHWModeInit(sc, sc->currentMode)) return FALSE;
	fbdevHWSaveScreen(s, SCREEN_SAVER_ON); fbdevHWAdjustFrame(sc, 0, 0);

	r->w = sc->virtualX; r->h = sc->virtualY; r->pitch = (r->w * 4 + 63) & ~63; screen = ((size_t)r->pitch * r->h + 4095) & ~(size_t)4095;
	xf86GetOptValInteger(r->options, OPT_POOL, &mb);
	if (mb < 0) mb = 0;
	r->blocks = NULL; r->shadow = NULL; r->showing = FALSE; r->when = 0; memset(r->n, 0, sizeof r->n);
	if (xf86ReturnOptValBool(r->options, OPT_ACCEL, TRUE) && r->w <= GPU_SCRATCH_PITCH / 4 && r->h <= GPU_SCRATCH_ROWS)
		r->shadow = gpu_open(dev ? dev : "/dev/dri/card0", screen + ((size_t)mb << 20));
	r->gpu = r->shadow != NULL;
	if (r->gpu) {
		if (mb && (r->blocks = calloc(1, sizeof(Block)))) { r->blocks->p = r->shadow + screen; r->blocks->n = (size_t)mb << 20; r->blocks->mark = gpu_mark(); }
		xf86DrvMsg(sc->scrnIndex, X_INFO, "the GPU fills, copies and shows; %d MB for pixmaps\n", mb);
	} else {
		xf86DrvMsg(sc->scrnIndex, X_WARNING, "without the GPU: the processor does everything\n");
		if (!(r->shadow = calloc(1, screen))) return FALSE;
	}
	memset(r->shadow, 0, screen);

	miClearVisualTypes();
	if (!miSetVisualTypes(sc->depth, TrueColorMask, sc->rgbBits, TrueColor) || !miSetPixmapDepths()) return FALSE;
	if (!fbScreenInit(s, r->shadow, r->w, r->h, sc->xDpi, sc->yDpi, r->pitch / 4, sc->bitsPerPixel)) return FALSE;
	for (v = s->visuals + s->numVisuals; --v >= s->visuals;) if ((v->class | DynamicClass) == DirectColor) {
		v->offsetRed = sc->offset.red; v->offsetGreen = sc->offset.green; v->offsetBlue = sc->offset.blue;
		v->redMask = sc->mask.red; v->greenMask = sc->mask.green; v->blueMask = sc->mask.blue;
	}
	if (!fbPictureInit(s, NULL, 0)) return FALSE;
	xf86SetBlackWhitePixels(s);

	if (!(e = r->exa = exaDriverAlloc())) return FALSE;
	e->exa_major = EXA_VERSION_MAJOR; e->exa_minor = EXA_VERSION_MINOR;
	e->flags = EXA_OFFSCREEN_PIXMAPS | EXA_HANDLES_PIXMAPS | EXA_SUPPORTS_PREPARE_AUX;
	e->maxX = e->maxY = 8192; e->pixmapOffsetAlign = e->pixmapPitchAlign = 64;
	e->CreatePixmap2 = CreatePixmap2; e->DestroyPixmap = DestroyPixmap; e->ModifyPixmapHeader = ModifyPixmapHeader; e->PixmapIsOffscreen = IsOffscreen;
	e->PrepareAccess = PrepareAccess; e->FinishAccess = FinishAccess; e->WaitMarker = WaitMarker;
	e->PrepareSolid = PrepareSolid; e->Solid = Solid; e->DoneSolid = Done;
	e->PrepareCopy = PrepareCopy; e->Copy = Copy; e->DoneCopy = Done;
	if (!exaDriverInit(s, e)) return FALSE;
	if ((ps = GetPictureScreenIfSet(s))) { r->Glyphs = ps->Glyphs; ps->Glyphs = Glyphs; }

	xf86SetBackingStore(s);
	miDCInitialize(s, xf86GetPointerScreenFuncs());
	if (!miCreateDefColormap(s)) return FALSE;
	xf86DPMSInit(s, fbdevHWDPMSSetWeak(), 0);
	s->SaveScreen = fbdevHWSaveScreenWeak();
	r->CreateScreenResources = s->CreateScreenResources; s->CreateScreenResources = CreateScreenResources;
	r->CloseScreen = s->CloseScreen; s->CloseScreen = CloseScreen;
	r->BlockHandler = s->BlockHandler; s->BlockHandler = LegendBlock;
	sc->vtSema = TRUE;
	return TRUE;
}

static Bool PreInit(ScrnInfoPtr sc, int flags)
{
	Rec *r; int bpp; rgb none = { 0, 0, 0 }; Gamma one = { 0, 0, 0 };
	if (flags & PROBE_DETECT) return FALSE;
	if (sc->numEntities != 1) return FALSE;
	if (!sc->driverPrivate && !(sc->driverPrivate = calloc(1, sizeof(Rec)))) return FALSE;
	r = REC(sc); r->ent = xf86GetEntityInfo(sc->entityList[0]);
	sc->monitor = sc->confScreen->monitor;
	if (!fbdevHWInit(sc, NULL, (char *)xf86FindOptionValue(r->ent->device->options, "fbdev"))) return FALSE;
	fbdevHWGetDepth(sc, &bpp);
	if (bpp != 32 || !xf86SetDepthBpp(sc, 24, 24, 32, Support32bppFb)) return FALSE;
	xf86PrintDepthBpp(sc);
	if (sc->depth != 24 || !xf86SetWeight(sc, none, none) || !xf86SetDefaultVisual(sc, TrueColor) || !xf86SetGamma(sc, one)) return FALSE;
	sc->progClock = TRUE; sc->rgbBits = 8; sc->chipset = "legend64"; sc->videoRam = fbdevHWGetVidmem(sc);
	xf86CollectOptions(sc, NULL);
	if (!(r->options = malloc(sizeof Options))) return FALSE;
	memcpy(r->options, Options, sizeof Options);
	xf86ProcessOptions(sc->scrnIndex, r->ent->device->options, r->options);
	fbdevHWUseBuildinMode(sc);
	sc->currentMode = sc->modes;
	sc->virtualX = sc->display->virtualX = sc->modes->HDisplay; sc->virtualY = sc->display->virtualY = sc->modes->VDisplay;
	sc->displayWidth = sc->virtualX;
	xf86PrintModes(sc);
	xf86SetDpi(sc, 0, 0);
	return xf86LoadSubModule(sc, "fb") && xf86LoadSubModule(sc, "exa");
}

static Bool Probe(DriverPtr drv, int flags)
{
	GDevPtr *secs; int n; Bool found = FALSE;
	if (flags & PROBE_DETECT) return FALSE;         /* (only where the configuration names it) */
	if ((n = xf86MatchDevice("legend", &secs)) <= 0) return FALSE;
	if (!xf86LoadDrvSubModule(drv, "fbdevhw")) return FALSE;
	for (int i = 0; i < n; i++) {
		char *dev = (char *)xf86FindOptionValue(secs[i]->options, "fbdev"); ScrnInfoPtr sc;
		if (!fbdevHWProbe(NULL, dev, NULL)) continue;
		if (!(sc = xf86ConfigFbEntity(NULL, 0, xf86ClaimFbSlot(drv, 0, secs[i], TRUE), NULL, NULL, NULL, NULL))) continue;
		found = TRUE;
		sc->driverVersion = 1; sc->driverName = "legend"; sc->name = "LEGEND"; sc->Probe = Probe;
		sc->PreInit = PreInit; sc->ScreenInit = ScreenInit; sc->SwitchMode = fbdevHWSwitchModeWeak(); sc->AdjustFrame = fbdevHWAdjustFrameWeak();
		sc->EnterVT = EnterVT; sc->LeaveVT = LeaveVT; sc->ValidMode = fbdevHWValidModeWeak(); sc->FreeScreen = FreeScreen;
	}
	free(secs);
	return found;
}
static const OptionInfoRec *AvailableOptions(int chip, int bus) { return Options; }
static void Identify(int flags) { xf86Msg(X_INFO, "legend: driver for legend64's frame buffer with the Lumiere GPU\n"); }
static Bool DriverFunc(ScrnInfoPtr sc, xorgDriverFuncOp op, void *p) { if (op != GET_REQUIRED_HW_INTERFACES) return FALSE; *(xorgHWFlags *)p = 0; return TRUE; }

static DriverRec LEGEND = { 1, "legend", Identify, Probe, AvailableOptions, NULL, 0, DriverFunc };
static void *Setup(void *module, void *opts, int *maj, int *min)
{
	static Bool done = FALSE;
	if (done) { if (maj) *maj = LDR_ONCEONLY; return NULL; }
	done = TRUE; xf86AddDriver(&LEGEND, module, HaveDriverFuncs);
	return (void *)1;
}
static XF86ModuleVersionInfo Vers = { "legend", "legend64", MODINFOSTRING1, MODINFOSTRING2, XORG_VERSION_CURRENT, 1, 0, 0, ABI_CLASS_VIDEODRV, ABI_VIDEODRV_VERSION, MOD_CLASS_VIDEODRV, { 0, 0, 0, 0 } };
_X_EXPORT XF86ModuleData legendModuleData = { &Vers, Setup, NULL };
