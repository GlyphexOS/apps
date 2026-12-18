/*
 * Browser engine: SVG pictures (browser 1.2).
 *
 * <img src="x.svg">, data:image/svg+xml and inline <svg> elements are drawn
 * with nanosvg (third_party/nanosvg, zlib licence): logos, icons, buttons
 * and charts of today's sites, which 1.1 left as empty boxes.
 *
 * Inline <svg> is written back to markup from the DOM: the HTML parser
 * lowercased its names (viewBox, linearGradient...), which are put back, and
 * currentColor becomes the element's own text colour.
 */
#include "web_internal.h"
#include <glyphex/gfx.h>
#include <strings.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* nanosvg needs acosf; the system exports acos */
static float svg_acosf(float x) { return (float)acos((double)x); }
#define acosf svg_acosf

#define NANOSVG_IMPLEMENTATION
#define NANOSVG_ALL_COLOR_KEYWORDS
#include "nanosvg.h"
#define NANOSVGRAST_IMPLEMENTATION
#include "nanosvgrast.h"

#define SVG_MAX_PIXELS (1200 * 1600)

bool svg_looks_like(const char *body, size_t len, const char *url, const char *content_type)
{
    if (content_type && strstr(content_type, "svg")) return true;
    if (url) {
        const char *q = strchr(url, '?');
        size_t n = q ? (size_t)(q - url) : strlen(url);
        if (n >= 4 && !strncasecmp(url + n - 4, ".svg", 4)) return true;
        if (!strncmp(url, "data:image/svg", 14)) return true;
    }
    for (size_t i = 0; i < len && i < 512; i++) {
        if (body[i] == '<') return !strncmp(body + i, "<svg", 4) || !strncmp(body + i, "<?xml", 5) || !strncmp(body + i, "<!--", 4) ||
                                   !strncmp(body + i, "<!DOCTYPE svg", 13);
        if (body[i] != ' ' && body[i] != '\n' && body[i] != '\r' && body[i] != '\t' && (unsigned char)body[i] != 0xEF &&
            (unsigned char)body[i] != 0xBB && (unsigned char)body[i] != 0xBF) return false;
    }
    return false;
}

/* The natural size of an SVG (CSS px), without drawing it. */
bool svg_size(const char *body, size_t len, int *w, int *h)
{
    char *t = malloc(len + 1);
    if (!t) return false;
    memcpy(t, body, len);
    t[len] = 0;
    NSVGimage *im = nsvgParse(t, "px", 96.0f);
    free(t);
    if (!im) return false;
    *w = (int)(im->width + 0.5f);
    *h = (int)(im->height + 0.5f);
    nsvgDelete(im);
    return *w > 0 && *h > 0;
}

/* Draw an SVG at want_w x want_h device px (0: from the other one, or its
 * own size times scale). nat_w/nat_h: its own size. NULL if it cannot be read. */
struct gfx_image *svg_rasterize(const char *body, size_t len, int want_w, int want_h, float scale, int *nat_w, int *nat_h)
{
    char *t = malloc(len + 1);
    if (!t) return NULL;
    memcpy(t, body, len);
    t[len] = 0;
    NSVGimage *im = nsvgParse(t, "px", 96.0f);
    free(t);
    if (!im) return NULL;
    float iw = im->width, ih = im->height;
    if (iw < 1 || ih < 1) { nsvgDelete(im); return NULL; }
    if (nat_w) *nat_w = (int)(iw + 0.5f);
    if (nat_h) *nat_h = (int)(ih + 0.5f);
    if (want_w <= 0 && want_h <= 0) { want_w = (int)(iw * scale + 0.5f); want_h = (int)(ih * scale + 0.5f); }
    else if (want_w <= 0) want_w = (int)(want_h * iw / ih + 0.5f);
    else if (want_h <= 0) want_h = (int)(want_w * ih / iw + 0.5f);
    if (want_w < 1) want_w = 1;
    if (want_h < 1) want_h = 1;
    while ((long)want_w * want_h > SVG_MAX_PIXELS) { want_w = want_w * 3 / 4 + 1; want_h = want_h * 3 / 4 + 1; }
    /* keep the aspect ratio inside the box (preserveAspectRatio="xMidYMid meet") */
    float sx = (float)want_w / iw, sy = (float)want_h / ih, s = sx < sy ? sx : sy;
    float ox = ((float)want_w - iw * s) / 2, oy = ((float)want_h - ih * s) / 2;
    unsigned char *rgba = malloc((size_t)want_w * (size_t)want_h * 4);
    NSVGrasterizer *r = nsvgCreateRasterizer();
    struct gfx_image *g = calloc(1, sizeof(*g));
    if (g) { g->gray = malloc((size_t)want_w * (size_t)want_h); g->alpha = malloc((size_t)want_w * (size_t)want_h); }
    if (!rgba || !r || !g || !g->gray || !g->alpha) {
        free(rgba);
        if (r) nsvgDeleteRasterizer(r);
        if (g) { free(g->gray); free(g->alpha); free(g); }
        nsvgDelete(im);
        return NULL;
    }
    memset(rgba, 0, (size_t)want_w * (size_t)want_h * 4);
    nsvgRasterize(r, im, ox, oy, s, rgba, want_w, want_h, want_w * 4);
    nsvgDeleteRasterizer(r);
    nsvgDelete(im);
    g->w = want_w;
    g->h = want_h;
    size_t n = (size_t)want_w * (size_t)want_h;
    bool any = false;
    for (size_t i = 0; i < n; i++) {
        const unsigned char *px = rgba + i * 4;
        unsigned a = px[3];
        /* premultiplied by nanosvg: undo it for the gray, keep the coverage */
        unsigned rr = px[0], gg = px[1], bb = px[2];
        if (a && a < 255) { rr = rr * 255 / a; gg = gg * 255 / a; bb = bb * 255 / a; }
        unsigned y = (rr * 77 + gg * 150 + bb * 29) >> 8;
        g->gray[i] = (uint8_t)(y > 255 ? 255 : y);
        g->alpha[i] = (uint8_t)a;
        any |= a != 0;
    }
    free(rgba);
    if (!any) { gfx_image_free(g); return NULL; }
    return g;
}

/* ------------------------------------------------------------ inline <svg> */

static const char *const fix_case[] = {
    "viewBox", "preserveAspectRatio", "linearGradient", "radialGradient", "gradientUnits", "gradientTransform",
    "clipPath", "clipPathUnits", "stopColor", "stopOpacity", "patternUnits", "patternTransform", "textLength",
    "fePointLight", "markerWidth", "markerHeight", "refX", "refY", "spreadMethod", "pathLength", "maskUnits", NULL };

static const char *svg_name(const char *n)
{
    for (int i = 0; fix_case[i]; i++) if (!strcasecmp(fix_case[i], n)) return fix_case[i];
    return n;
}

static void put_attr_value(struct buf *b, const char *v, const char *color)
{
    for (const char *s = v; *s; s++) {
        if (!strncasecmp(s, "currentcolor", 12)) { buf_adds(b, color); s += 11; continue; }
        if (*s == '"') buf_adds(b, "&quot;");
        else if (*s == '&') buf_adds(b, "&amp;");
        else if (*s == '<') buf_adds(b, "&lt;");
        else buf_addc(b, *s);
    }
}

static void write_node(struct buf *b, const struct node *n, const char *color, int depth)
{
    if (depth > 60) return;
    if (n->type == N_TEXT) {
        if (n->flags & NF_COMMENT) return;
        for (uint32_t i = 0; i < n->tlen; i++) {
            char c = n->text[i];
            if (c == '<') buf_adds(b, "&lt;"); else if (c == '&') buf_adds(b, "&amp;"); else buf_addc(b, c);
        }
        return;
    }
    if (n->type != N_ELEM || !n->tag) return;
    if (!strcmp(n->tag, "script") || !strcmp(n->tag, "foreignobject")) return;
    const char *tag = svg_name(n->tag);
    buf_printf(b, "<%s", tag);
    bool has_fill = false;
    for (int i = 0; i < n->nattrs; i++) {
        const char *an = n->attrs[i].name;
        if (!an || !strncmp(an, "on", 2)) continue;
        if (!strcmp(an, "fill")) has_fill = true;
        buf_printf(b, " %s=\"", svg_name(an));
        put_attr_value(b, n->attrs[i].value ? n->attrs[i].value : "", color);
        buf_addc(b, '"');
    }
    /* the root: what CSS says the colour is */
    if (depth == 0 && !has_fill && n->st && n->st->color != 0) buf_printf(b, " color=\"%s\"", color);
    if (depth == 0 && !strcmp(tag, "svg")) {
        bool ns = false;
        for (int i = 0; i < n->nattrs; i++) if (!strcmp(n->attrs[i].name, "xmlns")) ns = true;
        if (!ns) buf_adds(b, " xmlns=\"http://www.w3.org/2000/svg\"");
    }
    buf_addc(b, '>');
    for (const struct node *c = n->first; c; c = c->next) write_node(b, c, color, depth + 1);
    buf_printf(b, "</%s>", tag);
}

/* The markup of an inline <svg>, with its colour for currentColor. Free with free(). */
char *svg_markup(const struct node *n, uint8_t gray, size_t *len)
{
    char color[16];
    snprintf(color, sizeof(color), "#%02x%02x%02x", gray, gray, gray);
    struct buf b = { 0 };
    write_node(&b, n, color, 0);
    if (!b.p) return NULL;
    *len = b.len;
    return b.p;
}
