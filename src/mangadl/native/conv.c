/*
 * Manga Downloads for GlyphexOS - making comics fit the reader
 * (lib/comicconv.so, require("comicconv")).
 *
 * What Kindle Comic Converter does on a computer, done here for a 1072 x 1448
 * gray screen: cropping margins and page numbers, splitting or turning double
 * pages (right half first for manga), cutting long strips into screens,
 * closing the gaps between panels, scaling to the screen, smoothing
 * screentones, gamma and contrast, then a CBZ or a fixed-layout EPUB.
 *
 *   conv.start{ pages = { path, ... }, out = path, title =, series =, number =,
 *               volume =, author =, language =, rtl = bool, options... } -> job
 *   conv.status(job) -> "running"|"done"|"failed", done, total, error, pages made
 *   conv.cancel(job), conv.keep_awake()
 *
 * A job runs on its own low-priority thread; an "async" event with key
 * "comicconv" arrives when it ends.
 */
#define _GNU_SOURCE 1
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

#include "lua.h"
#include "lauxlib.h"
#include <glyphex/native.h>
#include <glyphex/gfx.h>
#include <glyphex/zip.h>
#include <glyphex/grayscale.h>
#include <glyphex/runtime.h>
#include <glyphex/time.h>

#ifdef GLYPHEX_SIM
#include <pthread.h>
#include <unistd.h>
#else
#include "FreeRTOS.h"
#include "task.h"
#endif

unsigned char *png_encode_gray(const unsigned char *pix, int w, int h, int stride, int comp, int *out_len);
void session_note_activity(void);

enum { SPREAD_KEEP, SPREAD_SPLIT, SPREAD_ROTATE, SPREAD_BOTH };
enum { FIT_UPSCALE, FIT_KEEP, FIT_STRETCH };

struct opts {
    int w, h;               /* the screen */
    int crop;               /* 0 none, 1 margins, 2 margins and page numbers */
    int crop_power;         /* how dark a speck may be and still count as margin: 1..5 */
    int spread;
    bool rtl;
    int fit;
    int panel_gaps;         /* 0 leave, 1 rows, 2 rows and columns */
    bool strips;            /* cut pages much taller than the screen */
    double gamma;           /* 1 = as it is; more = darker middle tones */
    bool contrast;
    bool smooth;            /* screentones: a light blur before shrinking, against moire */
    bool sharpen;
    bool png;
    int quality;
    bool epub;
    int borders;            /* 0 none, 1 white, 2 black, 3 like the page */
};

struct job {
    struct job *next;
    int id;
    volatile int state;     /* 0 running, 1 done, 2 failed */
    volatile bool cancel;
    int done, total, made;
    char err[160];
    char **pages;
    char out[400], title[160], series[160], number[24], volume[24], author[160], language[16];
    struct opts o;
};
static struct job *jobs;
static int next_id = 1;

/* ------------------------------------------------------------ pictures */

typedef struct gfx_image img;

static img *new_img(int w, int h)
{
    img *m = calloc(1, sizeof(*m));
    if (!m) return NULL;
    m->w = w; m->h = h;
    m->gray = malloc((size_t)w * (size_t)h);
    if (!m->gray) { free(m); return NULL; }
    return m;
}

static img *cut(const img *s, int x, int y, int w, int h)
{
    img *d = new_img(w, h);
    if (d) for (int r = 0; r < h; r++) memcpy(d->gray + (size_t)r * w, s->gray + (size_t)(y + r) * s->w + x, (size_t)w);
    return d;
}

/* a quarter turn to the left: a wide page is read with the reader on its side */
static img *turn(const img *s)
{
    img *d = new_img(s->h, s->w);
    if (d) for (int y = 0; y < s->h; y++) for (int x = 0; x < s->w; x++) d->gray[(size_t)(s->w - 1 - x) * d->w + y] = s->gray[(size_t)y * s->w + x];
    return d;
}

/* the colour around the drawing: black pages have black margins */
static int background(const img *m)
{
    long sum = 0, n = 0;
    for (int x = 0; x < m->w; x += 3) { sum += m->gray[x] + m->gray[(size_t)(m->h - 1) * m->w + x]; n += 2; }
    for (int y = 0; y < m->h; y += 3) { sum += m->gray[(size_t)y * m->w] + m->gray[(size_t)y * m->w + m->w - 1]; n += 2; }
    return n && sum / n < 80 ? 0 : 255;
}

/* pixels of each row / column that are not background */
static void profiles(const img *m, int bg, int tol, int *rows, int *cols)
{
    memset(rows, 0, sizeof(int) * (size_t)m->h);
    memset(cols, 0, sizeof(int) * (size_t)m->w);
    for (int y = 0; y < m->h; y++) {
        const uint8_t *p = m->gray + (size_t)y * m->w;
        for (int x = 0; x < m->w; x++) if (abs(p[x] - bg) > tol) { rows[y]++; cols[x]++; }
    }
}

static void crop_box(const img *m, const struct opts *o, int *bx, int *by, int *bw, int *bh)
{
    *bx = 0; *by = 0; *bw = m->w; *bh = m->h;
    if (!o->crop) return;
    int *rows = malloc(sizeof(int) * (size_t)m->h), *cols = malloc(sizeof(int) * (size_t)m->w);
    if (rows && cols) {
        int bg = background(m), tol = 24 + o->crop_power * 12;
        profiles(m, bg, tol, rows, cols);
        int rmin = 1 + m->w * o->crop_power / 900, cmin = 1 + m->h * o->crop_power / 900;      /* specks of dust */
        int y0 = 0, y1 = m->h - 1, x0 = 0, x1 = m->w - 1;
        while (y0 < y1 && rows[y0] <= rmin) y0++;
        while (y1 > y0 && rows[y1] <= rmin) y1--;
        if (o->crop == 2) {
            /* a page number: a low, narrow band of ink alone at the foot, with a clear gap over it */
            for (int pass = 0; pass < 2; pass++) {
                int e = y1;
                while (e > y0 && rows[e] > rmin) e--;                     /* over the last band */
                int band = y1 - e, g = e;
                while (g > y0 && rows[g] <= rmin) g--;                    /* over the gap */
                if (band <= 0 || band > m->h / 28 || e - g < m->h / 130 || g < m->h / 2) break;
                int l = m->w, r = 0;
                for (int y = e + 1; y <= y1; y++) for (int x = 0; x < m->w; x++)
                    if (abs(m->gray[(size_t)y * m->w + x] - bg) > tol) { if (x < l) l = x; if (x > r) r = x; }
                if (r - l > m->w / 7) break;
                y1 = g;
            }
        }
        memset(cols, 0, sizeof(int) * (size_t)m->w);
        for (int y = y0; y <= y1; y++) for (int x = 0; x < m->w; x++) if (abs(m->gray[(size_t)y * m->w + x] - bg) > tol) cols[x]++;
        while (x0 < x1 && cols[x0] <= cmin) x0++;
        while (x1 > x0 && cols[x1] <= cmin) x1--;
        int pad = m->w / 200 + 2;                                          /* leave a little air */
        x0 = x0 > pad ? x0 - pad : 0; y0 = y0 > pad ? y0 - pad : 0;
        x1 = x1 + pad < m->w ? x1 + pad : m->w - 1; y1 = y1 + pad < m->h ? y1 + pad : m->h - 1;
        /* an almost empty page (a chapter title) stays as it is */
        if ((x1 - x0) * 4 > m->w && (y1 - y0) * 5 > m->h) { *bx = x0; *by = y0; *bw = x1 - x0 + 1; *bh = y1 - y0 + 1; }
    }
    free(rows); free(cols);
}

/* wide empty bands between panels are narrowed to a small gap */
static img *close_gaps(img *m, bool rows_too, bool cols_too)
{
    for (int dir = 0; dir < 2; dir++) {
        if (dir == 0 ? !rows_too : !cols_too) continue;
        int n = dir == 0 ? m->h : m->w, across = dir == 0 ? m->w : m->h;
        int *prof = calloc((size_t)n, sizeof(int)), *keep = malloc(sizeof(int) * (size_t)n);
        if (!prof || !keep) { free(prof); free(keep); return m; }
        int bg = background(m);
        for (int y = 0; y < m->h; y++) for (int x = 0; x < m->w; x++)
            if (abs(m->gray[(size_t)y * m->w + x] - bg) > 40) prof[dir == 0 ? y : x]++;
        int gap = n / 90 + 4, k = 0;
        for (int i = 0; i < n;) {
            if (prof[i] > across / 400) { keep[k++] = i++; continue; }
            int j = i;
            while (j < n && prof[j] <= across / 400) j++;
            int len = j - i, take = len > gap ? gap : len;
            for (int t = 0; t < take; t++) keep[k++] = t < take / 2 ? i + t : j - (take - t);
            i = j;
        }
        if (k < n - n / 50) {
            img *d = dir == 0 ? new_img(m->w, k) : new_img(k, m->h);
            if (d) {
                if (dir == 0) for (int y = 0; y < k; y++) memcpy(d->gray + (size_t)y * d->w, m->gray + (size_t)keep[y] * m->w, (size_t)m->w);
                else for (int y = 0; y < m->h; y++) for (int x = 0; x < k; x++) d->gray[(size_t)y * k + x] = m->gray[(size_t)y * m->w + keep[x]];
                gfx_image_free(m);
                m = d;
            }
        }
        free(prof); free(keep);
    }
    return m;
}

/* [1 2 1] both ways: takes the dots out of screentones before they beat with the pixels */
static void soften(img *m)
{
    uint8_t *row = malloc((size_t)(m->w > m->h ? m->w : m->h));
    if (!row) return;
    for (int y = 0; y < m->h; y++) {
        uint8_t *p = m->gray + (size_t)y * m->w;
        memcpy(row, p, (size_t)m->w);
        for (int x = 1; x < m->w - 1; x++) p[x] = (uint8_t)((row[x - 1] + 2 * row[x] + row[x + 1] + 2) >> 2);
    }
    uint8_t *prev = malloc((size_t)m->w), *cur = malloc((size_t)m->w);
    if (prev && cur) {
        memcpy(prev, m->gray, (size_t)m->w);
        for (int y = 1; y < m->h - 1; y++) {
            uint8_t *p = m->gray + (size_t)y * m->w;
            memcpy(cur, p, (size_t)m->w);
            for (int x = 0; x < m->w; x++) p[x] = (uint8_t)((prev[x] + 2 * cur[x] + p[x + m->w] + 2) >> 2);
            uint8_t *t = prev; prev = cur; cur = t;
        }
    }
    free(prev); free(cur); free(row);
}

/* enlarging: cubic (Catmull-Rom), so lines stay clean; gfx_image_scale averages areas */
static img *enlarge(const img *s, int w, int h)
{
    img *t = new_img(w, s->h), *d = t ? new_img(w, h) : NULL;
    if (!d) { if (t) gfx_image_free(t); return NULL; }
    for (int pass = 0; pass < 2; pass++) {
        int n = pass == 0 ? w : h, from = pass == 0 ? s->w : s->h;
        for (int i = 0; i < n; i++) {
            float c = ((float)i + 0.5f) * (float)from / (float)n - 0.5f;
            int b = (int)floorf(c);
            float f = c - (float)b;
            int k[4] = { (int)(256 * (-0.5f * f + f * f - 0.5f * f * f * f)), (int)(256 * (1 - 2.5f * f * f + 1.5f * f * f * f)), (int)(256 * (0.5f * f + 2 * f * f - 1.5f * f * f * f)), 0 };
            k[3] = 256 - k[0] - k[1] - k[2];
            int at[4];
            for (int q = 0; q < 4; q++) { at[q] = b - 1 + q; if (at[q] < 0) at[q] = 0; if (at[q] >= from) at[q] = from - 1; }
            if (pass == 0) for (int y = 0; y < s->h; y++) {
                const uint8_t *p = s->gray + (size_t)y * s->w;
                int v = (p[at[0]] * k[0] + p[at[1]] * k[1] + p[at[2]] * k[2] + p[at[3]] * k[3] + 128) >> 8;
                t->gray[(size_t)y * w + i] = (uint8_t)(v < 0 ? 0 : v > 255 ? 255 : v);
            } else {
                const uint8_t *r0 = t->gray + (size_t)at[0] * w, *r1 = t->gray + (size_t)at[1] * w, *r2 = t->gray + (size_t)at[2] * w, *r3 = t->gray + (size_t)at[3] * w;
                uint8_t *o = d->gray + (size_t)i * w;
                for (int x = 0; x < w; x++) {
                    int v = (r0[x] * k[0] + r1[x] * k[1] + r2[x] * k[2] + r3[x] * k[3] + 128) >> 8;
                    o[x] = (uint8_t)(v < 0 ? 0 : v > 255 ? 255 : v);
                }
            }
        }
    }
    gfx_image_free(t);
    return d;
}

static img *fit(img *m, const struct opts *o)
{
    int w = o->w, h = o->h;
    double sx = (double)w / m->w, sy = (double)h / m->h, s = sx < sy ? sx : sy;
    if (o->fit == FIT_KEEP && s > 1) return m;
    int tw = (int)(m->w * s + 0.5), th = (int)(m->h * s + 0.5);
    /* stretching: only as much as nobody notices (6 %), to fill the screen */
    if (o->fit == FIT_STRETCH) {
        if (tw < w) tw = w <= tw * 1.06 ? w : (int)(tw * 1.06);
        if (th < h) th = h <= th * 1.06 ? h : (int)(th * 1.06);
    }
    if (tw < 1) tw = 1;
    if (th < 1) th = 1;
    if (tw == m->w && th == m->h) return m;
    if (s < 1 && o->smooth) soften(m);
    img *d = s > 1 ? enlarge(m, tw, th) : gfx_image_scale(m, tw, th);
    if (!d) return m;
    gfx_image_free(m);
    return d;
}

static void levels(img *m, const struct opts *o)
{
    size_t n = (size_t)m->w * (size_t)m->h;
    int lo = 0, hi = 255;
    if (o->contrast) {
        size_t hist[256] = { 0 }, clip = n / 200, s;
        for (size_t i = 0; i < n; i++) hist[m->gray[i]]++;
        for (s = 0; lo < 90 && (s += hist[lo]) <= clip; lo++) {}
        for (s = 0; hi > 165 && (s += hist[hi]) <= clip; hi--) {}
    }
    if (lo == 0 && hi == 255 && fabs(o->gamma - 1) < 0.01) return;
    uint8_t map[256];
    for (int i = 0; i < 256; i++) {
        double v = (double)(i - lo) / (hi - lo);
        v = v < 0 ? 0 : v > 1 ? 1 : v;
        map[i] = (uint8_t)(pow(v, o->gamma) * 255 + 0.5);
    }
    for (size_t i = 0; i < n; i++) m->gray[i] = map[m->gray[i]];
}

static void sharpen(img *m)
{
    uint8_t *a = malloc((size_t)m->w * 3);
    if (!a) return;
    uint8_t *prev = a, *cur = a + m->w, *t;
    memcpy(prev, m->gray, (size_t)m->w);
    for (int y = 1; y < m->h - 1; y++) {
        uint8_t *p = m->gray + (size_t)y * m->w;
        memcpy(cur, p, (size_t)m->w);
        for (int x = 1; x < m->w - 1; x++) {
            int v = cur[x] + (4 * cur[x] - prev[x] - p[x + m->w] - cur[x - 1] - cur[x + 1]) / 5;
            p[x] = (uint8_t)(v < 0 ? 0 : v > 255 ? 255 : v);
        }
        t = prev; prev = cur; cur = t;
    }
    free(a);
}

/* 16 levels for the screen, the rounding error spread to the neighbours */
static void sixteen(img *m)
{
    int *e0 = calloc((size_t)m->w + 2, sizeof(int)), *e1 = calloc((size_t)m->w + 2, sizeof(int));
    if (e0 && e1) for (int y = 0; y < m->h; y++) {
        uint8_t *p = m->gray + (size_t)y * m->w;
        for (int x = 0; x < m->w; x++) {
            int v = p[x] + e0[x + 1] / 16;
            v = v < 0 ? 0 : v > 255 ? 255 : v;
            int q = (v + 8) / 17 * 17;
            int e = v - q;
            if (p[x] == 0 || p[x] == 255) { q = p[x]; e = 0; }              /* paper and ink stay clean */
            p[x] = (uint8_t)q;
            e0[x + 2] += e * 7; e1[x] += e * 3; e1[x + 1] += e * 5; e1[x + 2] += e;
        }
        int *t = e0; e0 = e1; e1 = t;
        memset(e1, 0, sizeof(int) * ((size_t)m->w + 2));
    }
    free(e0); free(e1);
}

static img *border(img *m, const struct opts *o)
{
    if (!o->borders || (m->w >= o->w && m->h >= o->h)) return m;
    img *d = new_img(o->w, o->h);
    if (!d) return m;
    int c = o->borders == 1 ? 255 : o->borders == 2 ? 0 : background(m);
    memset(d->gray, c, (size_t)d->w * (size_t)d->h);
    int ox = (d->w - m->w) / 2, oy = (d->h - m->h) / 2;
    if (ox < 0) ox = 0;
    if (oy < 0) oy = 0;
    for (int y = 0; y < m->h && y + oy < d->h; y++) memcpy(d->gray + (size_t)(y + oy) * d->w + ox, m->gray + (size_t)y * m->w, (size_t)(m->w < d->w ? m->w : d->w));
    gfx_image_free(m);
    return d;
}

/* ------------------------------------------------------------ the book */

struct book { struct zip_writer *z; struct job *j; int n; int *dims; int cap; };

static int put_page(struct book *b, img *m)
{
    const struct opts *o = &b->j->o;
    m = fit(m, o);
    levels(m, o);
    if (o->sharpen) sharpen(m);
    m = border(m, o);
    size_t len = 0;
    uint8_t *data;
    if (o->png) { int l = 0; sixteen(m); data = png_encode_gray(m->gray, m->w, m->h, m->w, 1, &l); len = (size_t)l; }
    else data = jpeg_encode_gray(m->gray, m->w, m->h, o->quality, &len);
    int r = -1;
    if (data) {
        char name[64];
        b->n++;
        snprintf(name, sizeof(name), o->epub ? "OEBPS/images/%04d.%s" : "%04d.%s", b->n, o->png ? "png" : "jpg");
        r = zip_writer_add(b->z, name, data, len);
        free(data);
        if (o->epub) {
            if (b->n * 2 > b->cap) { b->cap = b->cap ? b->cap * 2 : 256; int *d = realloc(b->dims, sizeof(int) * (size_t)b->cap); if (d) b->dims = d; else r = -1; }
            if (r == 0) { b->dims[(b->n - 1) * 2] = m->w; b->dims[(b->n - 1) * 2 + 1] = m->h; }
        }
    } else snprintf(b->j->err, sizeof(b->j->err), "out of memory");
    gfx_image_free(m);
    return r;
}

static int put_cropped(struct book *b, img *m)
{
    int x, y, w, h;
    crop_box(m, &b->j->o, &x, &y, &w, &h);
    if (w != m->w || h != m->h) { img *c = cut(m, x, y, w, h); if (c) { gfx_image_free(m); m = c; } }
    if (b->j->o.panel_gaps) m = close_gaps(m, true, b->j->o.panel_gaps == 2);
    return put_page(b, m);
}

/* long strips (webtoons): screens cut where the picture is calm */
static int put_strip(struct book *b, img *m)
{
    const struct opts *o = &b->j->o;
    int page = (int)((double)m->w * o->h / o->w), y = 0;
    while (y < m->h) {
        int end = y + page;
        if (end >= m->h - page / 8) end = m->h;
        else {
            /* look up to a third of a screen back for a row of one colour */
            for (int e = end; e > end - page / 3; e--) {
                const uint8_t *p = m->gray + (size_t)e * m->w;
                int lo = 255, hi = 0;
                for (int x = 0; x < m->w; x += 2) { if (p[x] < lo) lo = p[x]; if (p[x] > hi) hi = p[x]; }
                if (hi - lo < 14) { end = e; break; }
            }
        }
        /* bands without anything on them are skipped */
        int lo = 255, hi = 0;
        for (size_t i = (size_t)y * m->w; i < (size_t)end * m->w; i += 7) { if (m->gray[i] < lo) lo = m->gray[i]; if (m->gray[i] > hi) hi = m->gray[i]; }
        if (hi - lo > 14) { img *c = cut(m, 0, y, m->w, end - y); if (!c || put_page(b, c) < 0) { gfx_image_free(m); return -1; } }
        y = end;
    }
    gfx_image_free(m);
    return 0;
}

static int add_source(struct book *b, const char *path)
{
    struct job *j = b->j;
    const struct opts *o = &j->o;
    char err[96] = "";
    img *m = gfx_image_load(path, err, sizeof(err));
    if (!m) {                                   /* one broken picture does not spoil the chapter: a white page with nothing on it would, so it is left out */
        snprintf(j->err, sizeof(j->err), "a page could not be read (%s)", err);
        return 0;
    }
    if (m->alpha) {                             /* transparency on white */
        size_t n = (size_t)m->w * (size_t)m->h;
        for (size_t i = 0; i < n; i++) m->gray[i] = (uint8_t)((m->gray[i] * m->alpha[i] + 255 * (255 - m->alpha[i])) / 255);
        free(m->alpha);
        m->alpha = NULL;
    }
    if (o->strips && m->h > m->w * 2.6) return put_strip(b, m);
    if (m->w > m->h && o->spread != SPREAD_KEEP) {
        if (o->spread == SPREAD_ROTATE || o->spread == SPREAD_BOTH) {
            int x, y, w, h;
            crop_box(m, o, &x, &y, &w, &h);
            img *c = cut(m, x, y, w, h), *t = c ? turn(c) : NULL;
            if (c) gfx_image_free(c);
            if (!t || put_page(b, t) < 0) { gfx_image_free(m); return -1; }
        }
        if (o->spread == SPREAD_SPLIT || o->spread == SPREAD_BOTH) {
            int half = m->w / 2;
            img *l = cut(m, 0, 0, half, m->h), *r = cut(m, m->w - half, 0, half, m->h);
            gfx_image_free(m);
            if (!l || !r) { if (l) gfx_image_free(l); if (r) gfx_image_free(r); return -1; }
            if (put_cropped(b, o->rtl ? r : l) < 0) { gfx_image_free(o->rtl ? l : r); return -1; }
            return put_cropped(b, o->rtl ? l : r);
        }
        gfx_image_free(m);
        return 0;
    }
    return put_cropped(b, m);
}

struct text { char *p; size_t len, cap; };
static void add(struct text *t, const char *s)
{
    size_t n = strlen(s);
    if (t->len + n + 1 > t->cap) { t->cap = (t->cap ? t->cap * 2 : 4096) + n; char *q = realloc(t->p, t->cap); if (!q) return; t->p = q; }
    memcpy(t->p + t->len, s, n + 1);
    t->len += n;
}
static void addx(struct text *t, const char *s)                             /* XML-safe */
{
    char b[2] = { 0, 0 };
    for (; *s; s++) if (*s == '&') add(t, "&amp;"); else if (*s == '<') add(t, "&lt;"); else if (*s == '"') add(t, "&quot;"); else { b[0] = *s; add(t, b); }
}

static int finish_cbz(struct book *b)
{
    struct job *j = b->j;
    struct text t = { 0 };
    add(&t, "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<ComicInfo>\n");
    const struct { const char *tag, *v; } f[] = { { "Title", j->title }, { "Series", j->series }, { "Number", j->number }, { "Volume", j->volume }, { "Writer", j->author }, { "LanguageISO", j->language } };
    for (size_t i = 0; i < sizeof(f) / sizeof(f[0]); i++) if (f[i].v[0]) { add(&t, "  <"); add(&t, f[i].tag); add(&t, ">"); addx(&t, f[i].v); add(&t, "</"); add(&t, f[i].tag); add(&t, ">\n"); }
    add(&t, j->o.rtl ? "  <Manga>YesAndRightToLeft</Manga>\n" : "  <Manga>No</Manga>\n");
    char n[64];
    snprintf(n, sizeof(n), "  <PageCount>%d</PageCount>\n</ComicInfo>\n", b->n);
    add(&t, n);
    int r = t.p ? zip_writer_add(b->z, "ComicInfo.xml", t.p, t.len) : -1;
    free(t.p);
    return r;
}

static int finish_epub(struct book *b)
{
    struct job *j = b->j;
    const char *ext = j->o.png ? "png" : "jpg", *ty = j->o.png ? "image/png" : "image/jpeg";
    static const char cont[] = "<?xml version=\"1.0\"?>\n<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles>"
                               "<rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>\n";
    if (zip_writer_add(b->z, "META-INF/container.xml", cont, sizeof(cont) - 1) < 0) return -1;
    struct text t = { 0 };
    char buf[400];
    add(&t, "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<package version=\"3.0\" unique-identifier=\"id\" xmlns=\"http://www.idpf.org/2007/opf\" prefix=\"rendition: http://www.idpf.org/vocab/rendition/#\">\n<metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">\n<dc:identifier id=\"id\">glyphexos:");
    snprintf(buf, sizeof(buf), "%08lx", (unsigned long)zip_crc32(zip_crc32(0, j->series, strlen(j->series)), j->title, strlen(j->title)));
    add(&t, buf);
    add(&t, "</dc:identifier>\n<dc:title>"); if (j->series[0]) { addx(&t, j->series); add(&t, " - "); } addx(&t, j->title);
    add(&t, "</dc:title>\n<dc:language>"); addx(&t, j->language[0] ? j->language : "en"); add(&t, "</dc:language>\n");
    if (j->author[0]) { add(&t, "<dc:creator>"); addx(&t, j->author); add(&t, "</dc:creator>\n"); }
    if (j->series[0]) { add(&t, "<meta property=\"belongs-to-collection\" id=\"c1\">"); addx(&t, j->series); add(&t, "</meta>\n<meta refines=\"#c1\" property=\"collection-type\">series</meta>\n");
        if (j->number[0]) { add(&t, "<meta refines=\"#c1\" property=\"group-position\">"); addx(&t, j->number); add(&t, "</meta>\n"); } }
    add(&t, "<meta property=\"dcterms:modified\">2026-01-01T00:00:00Z</meta>\n<meta property=\"rendition:layout\">pre-paginated</meta>\n<meta property=\"rendition:orientation\">portrait</meta>\n<meta property=\"rendition:spread\">none</meta>\n<meta name=\"cover\" content=\"i1\"/>\n</metadata>\n<manifest>\n<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>\n");
    for (int i = 1; i <= b->n; i++) {
        snprintf(buf, sizeof(buf), "<item id=\"i%d\" href=\"images/%04d.%s\" media-type=\"%s\"%s/>\n<item id=\"p%d\" href=\"p%04d.xhtml\" media-type=\"application/xhtml+xml\"/>\n", i, i, ext, ty, i == 1 ? " properties=\"cover-image\"" : "", i, i);
        add(&t, buf);
    }
    add(&t, j->o.rtl ? "</manifest>\n<spine page-progression-direction=\"rtl\">\n" : "</manifest>\n<spine>\n");
    for (int i = 1; i <= b->n; i++) { snprintf(buf, sizeof(buf), "<itemref idref=\"p%d\"/>\n", i); add(&t, buf); }
    add(&t, "</spine>\n</package>\n");
    int r = t.p ? zip_writer_add(b->z, "OEBPS/content.opf", t.p, t.len) : -1;
    free(t.p);
    for (int i = 1; i <= b->n && r == 0; i++) {
        int w = b->dims[(i - 1) * 2], h = b->dims[(i - 1) * 2 + 1];
        char name[40];
        int l = snprintf(buf, sizeof(buf), "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>%d</title><meta name=\"viewport\" content=\"width=%d, height=%d\"/></head>"
                         "<body style=\"margin:0\"><img src=\"images/%04d.%s\" width=\"%d\" height=\"%d\" alt=\"\"/></body></html>\n", i, w, h, i, ext, w, h);
        snprintf(name, sizeof(name), "OEBPS/p%04d.xhtml", i);
        r = zip_writer_add(b->z, name, buf, (size_t)l);
    }
    struct text n = { 0 };
    add(&n, "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\"><head><title>");
    addx(&n, j->title);
    add(&n, "</title></head><body><nav epub:type=\"toc\"><ol><li><a href=\"p0001.xhtml\">");
    addx(&n, j->title);
    add(&n, "</a></li></ol></nav></body></html>\n");
    if (r == 0) r = n.p ? zip_writer_add(b->z, "OEBPS/nav.xhtml", n.p, n.len) : -1;
    free(n.p);
    return r;
}

/* ------------------------------------------------------------ jobs */

static void run(struct job *j)
{
    struct book b = { .j = j };
    char tmp[420];
    snprintf(tmp, sizeof(tmp), "%s.part", j->out);
    b.z = zip_writer_open(tmp);
    bool ok = b.z != NULL;
    if (!ok) snprintf(j->err, sizeof(j->err), "cannot write to the card");
    if (ok && j->o.epub) ok = zip_writer_add(b.z, "mimetype", "application/epub+zip", 20) == 0;
    for (int i = 0; ok && i < j->total; i++) {
        if (j->cancel) { ok = false; snprintf(j->err, sizeof(j->err), "stopped"); break; }
        if (add_source(&b, j->pages[i]) < 0) { ok = false; if (!j->err[0]) snprintf(j->err, sizeof(j->err), "cannot write to the card (full?)"); }
        j->done = i + 1;
        j->made = b.n;
    }
    if (ok && b.n == 0) { ok = false; if (!j->err[0]) snprintf(j->err, sizeof(j->err), "no pages"); }
    if (ok) ok = (j->o.epub ? finish_epub(&b) : finish_cbz(&b)) == 0;
    if (b.z && zip_writer_close(b.z) < 0) ok = false;
    free(b.dims);
    if (ok) { unlink(j->out); if (rename(tmp, j->out) != 0) ok = false; }
    if (!ok) { unlink(tmp); if (!j->err[0]) snprintf(j->err, sizeof(j->err), "cannot write to the card (full?)"); }
    for (int i = 0; i < j->total; i++) free(j->pages[i]);
    free(j->pages);
    j->pages = NULL;
    j->state = ok ? 1 : 2;
    struct gx_event ev = { .type = GXE_ASYNC, .id = (uint32_t)j->id, .time = uptime_ms() };
    snprintf(ev.key, sizeof(ev.key), "comicconv");
    session_broadcast(&ev);
}

#ifdef GLYPHEX_SIM
static void *thread(void *a) { run(a); return NULL; }
static int start(struct job *j) { pthread_t t; if (pthread_create(&t, NULL, thread, j)) return -1; pthread_detach(t); return 0; }
#else
static void thread(void *a) { run(a); vTaskDelete(NULL); }
static int start(struct job *j) { return xTaskCreate(thread, "comicconv", 8192, j, tskIDLE_PRIORITY + 1, NULL) == pdPASS ? 0 : -1; }
#endif

static void get_s(lua_State *L, const char *k, char *b, size_t n) { lua_getfield(L, 1, k); const char *s = lua_tostring(L, -1); snprintf(b, n, "%s", s ? s : ""); lua_pop(L, 1); }
static double get_n(lua_State *L, const char *k, double d) { lua_getfield(L, 1, k); if (lua_isnumber(L, -1)) d = lua_tonumber(L, -1); lua_pop(L, 1); return d; }
static bool get_b(lua_State *L, const char *k, bool d) { lua_getfield(L, 1, k); if (!lua_isnil(L, -1)) d = lua_toboolean(L, -1); lua_pop(L, 1); return d; }
static int get_e(lua_State *L, const char *k, const char *const *names, int d)
{
    lua_getfield(L, 1, k);
    const char *s = lua_tostring(L, -1);
    for (int i = 0; s && names[i]; i++) if (!strcmp(s, names[i])) d = i;
    lua_pop(L, 1);
    return d;
}

static int l_start(lua_State *L)
{
    luaL_checktype(L, 1, LUA_TTABLE);
    struct job *j = calloc(1, sizeof(*j));
    if (!j) return luaL_error(L, "out of memory");
    static const char *const SPREADS[] = { "keep", "split", "rotate", "both", NULL }, *const FITS[] = { "upscale", "keep", "stretch", NULL }, *const CROPS[] = { "none", "margins", "numbers", NULL },
        *const GAPS[] = { "leave", "rows", "both", NULL }, *const BORDERS[] = { "none", "white", "black", "auto", NULL };
    struct opts *o = &j->o;
    o->w = (int)get_n(L, "width", 1072); o->h = (int)get_n(L, "height", 1448);
    o->crop = get_e(L, "crop", CROPS, 2); o->crop_power = (int)get_n(L, "crop_power", 2);
    o->spread = get_e(L, "spread", SPREADS, SPREAD_SPLIT); o->rtl = get_b(L, "rtl", true);
    o->fit = get_e(L, "fit", FITS, FIT_UPSCALE); o->panel_gaps = get_e(L, "panel_gaps", GAPS, 0);
    o->strips = get_b(L, "strips", true); o->gamma = get_n(L, "gamma", 1.0); o->contrast = get_b(L, "contrast", true);
    o->smooth = get_b(L, "smooth", false); o->sharpen = get_b(L, "sharpen", false); o->png = get_b(L, "png", false);
    o->quality = (int)get_n(L, "quality", 85); o->epub = get_b(L, "epub", false); o->borders = get_e(L, "borders", BORDERS, 0);
    if (o->gamma < 0.3 || o->gamma > 4) o->gamma = 1;
    if (o->w < 200 || o->h < 200 || o->w > 4000 || o->h > 4000) { o->w = 1072; o->h = 1448; }
    get_s(L, "out", j->out, sizeof(j->out)); get_s(L, "title", j->title, sizeof(j->title)); get_s(L, "series", j->series, sizeof(j->series));
    get_s(L, "number", j->number, sizeof(j->number)); get_s(L, "volume", j->volume, sizeof(j->volume)); get_s(L, "author", j->author, sizeof(j->author)); get_s(L, "language", j->language, sizeof(j->language));
    lua_getfield(L, 1, "pages");
    int n = lua_istable(L, -1) ? (int)lua_rawlen(L, -1) : 0;
    j->pages = calloc((size_t)n + 1, sizeof(char *));
    for (int i = 0; i < n && j->pages; i++) {
        lua_rawgeti(L, -1, i + 1);
        const char *s = lua_tostring(L, -1);
        j->pages[i] = strdup(s ? s : "");
        lua_pop(L, 1);
    }
    lua_pop(L, 1);
    j->total = n;
    j->id = next_id++;
    j->next = jobs;
    jobs = j;
    if (!j->pages || start(j) < 0) { j->state = 2; snprintf(j->err, sizeof(j->err), "out of memory"); }
    lua_pushinteger(L, j->id);
    return 1;
}

static struct job *find(lua_State *L)
{
    int id = (int)luaL_checkinteger(L, 1);
    for (struct job *j = jobs; j; j = j->next) if (j->id == id) return j;
    return NULL;
}
static int l_status(lua_State *L)
{
    struct job *j = find(L);
    if (!j) return 0;
    lua_pushstring(L, j->state == 0 ? "running" : j->state == 1 ? "done" : "failed");
    lua_pushinteger(L, j->done);
    lua_pushinteger(L, j->total);
    lua_pushstring(L, j->err);
    lua_pushinteger(L, j->made);
    return 5;
}
static int l_cancel(lua_State *L) { struct job *j = find(L); if (j) j->cancel = true; return 0; }
static int l_awake(lua_State *L) { (void)L; session_note_activity(); return 0; }

#ifndef GLYPHEX_SIM
GX_NATIVE_LIBRARY;
#endif

GX_EXPORT int luaopen_comicconv(lua_State *L)
{
    static const luaL_Reg f[] = { { "start", l_start }, { "status", l_status }, { "cancel", l_cancel }, { "keep_awake", l_awake }, { NULL, NULL } };
    luaL_newlib(L, f);
    return 1;
}
