/*
 * Go for GlyphexOS - rules and the computer (lib/gocore.so, require("gocore")).
 *
 * Boards up to 19 x 19 with incremental chains and pseudo-liberties; the
 * computer searches with Monte Carlo trees (UCT with RAVE) over quick random
 * games that save and catch stones in atari and answer a few local shapes.
 *
 * A board is a string of size * size characters, row by row: "." "x" (black) "o" (white).
 *   core.play(size, board, colour, point) -> board, captured | nil, why     points from 1
 *   core.legal(size, board, colour, ko) -> { [point] = true }                ko: a board that may not come back
 *   core.think(size, board, colour, { time, playouts, komi, ko, last, noise }) -> point | 0 (pass), win rate, playouts
 *   core.score(size, board, komi, [playouts]) -> black's lead (area), owners: string of "x" "o" "."
 */
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lua.h"
#include "lauxlib.h"
#include <glyphex/native.h>
#include <glyphex/time.h>

#ifndef GLYPHEX_SIM
GX_NATIVE_LIBRARY;
#endif

#define MAXN 19
#define W (MAXN + 2)
#define PTS (W * W)
enum { E = 0, B = 1, WH = 2, OFF = 3 };
#define PASS 0

static int SZ = 9;
static int16_t pts[MAXN * MAXN];
static int np;
static const int D4[4] = { 1, -1, W, -W }, DG[4] = { W + 1, W - 1, -W + 1, -W - 1 };

typedef struct {
    uint8_t c[PTS];
    int16_t head[PTS], next[PTS];        /* chains: circular lists, head = any one of its stones */
    int16_t libs[PTS];                   /* of the head: pseudo-liberties (an empty point counts for every stone touching it) */
    int32_t sum[PTS], sq[PTS];           /* their sum and sum of squares: equal points mean one real liberty */
    int16_t size[PTS];
    int16_t empty[MAXN * MAXN], where[PTS];
    int ne;
    int ko;                              /* the point that may not be retaken at once */
    int last, last2, passes;
    int cap[3];
} bd;

static uint32_t rs = 88172645;
static uint32_t rnd(void) { rs ^= rs << 13; rs ^= rs >> 17; rs ^= rs << 5; return rs; }
#ifdef GLYPHEX_SIM                                           /* the simulator's clock stands still while a program works */
#include <time.h>
static uint32_t now_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (uint32_t)(t.tv_sec * 1000 + t.tv_nsec / 1000000); }
#else
static uint32_t now_ms(void) { return (uint32_t)(uptime_us() / 1000u); }
#endif

static void setup(int n)
{
    SZ = n; np = 0;
    for (int r = 1; r <= n; r++) for (int c = 1; c <= n; c++) pts[np++] = (int16_t)(r * W + c);
}
static void clear(bd *b)
{
    memset(b, 0, sizeof(*b));
    memset(b->c, OFF, sizeof(b->c));
    for (int i = 0; i < np; i++) { b->c[pts[i]] = E; b->empty[i] = pts[i]; b->where[pts[i]] = (int16_t)i; }
    b->ne = np;
}
static inline void lib_add(bd *b, int h, int p) { b->libs[h]++; b->sum[h] += p; b->sq[h] += p * p; }
static inline void lib_del(bd *b, int h, int p) { b->libs[h]--; b->sum[h] -= p; b->sq[h] -= p * p; }
static inline bool atari(const bd *b, int h) { return b->libs[h] > 0 && (int64_t)b->libs[h] * b->sq[h] == (int64_t)b->sum[h] * b->sum[h]; }
static inline int only_lib(const bd *b, int h) { return b->sum[h] / b->libs[h]; }

static int take_off(bd *b, int h)
{
    int n = 0, p = h, col = b->c[h];
    do {
        int nx = b->next[p];
        b->c[p] = E;
        b->where[p] = (int16_t)b->ne;
        b->empty[b->ne++] = (int16_t)p;
        n++;
        for (int d = 0; d < 4; d++) { int q = p + D4[d]; if ((b->c[q] == B || b->c[q] == WH) && b->c[q] != col) lib_add(b, b->head[q], p); }
        p = nx;
    } while (p != h);
    return n;
}

static bool suicide(const bd *b, int p, int col)
{
    for (int d = 0; d < 4; d++) {
        int q = p + D4[d], v = b->c[q];
        if (v == E) return false;
        if (v == OFF) continue;
        bool at = atari(b, b->head[q]);
        if (v == col ? !at : at) return false;
    }
    return true;
}
static inline bool legal(const bd *b, int p, int col) { return b->c[p] == E && p != b->ko && !suicide(b, p, col); }

/* p must be legal */
static void play(bd *b, int p, int col)
{
    b->last2 = b->last; b->last = p;
    if (p == PASS) { b->passes++; b->ko = 0; return; }
    b->passes = 0;
    int opp = 3 - col;
    b->c[p] = (uint8_t)col;
    int w = b->where[p], l = b->empty[--b->ne];
    b->empty[w] = (int16_t)l; b->where[l] = (int16_t)w;
    b->head[p] = (int16_t)p; b->next[p] = (int16_t)p; b->size[p] = 1;
    b->libs[p] = 0; b->sum[p] = 0; b->sq[p] = 0;
    int h = p, taken = 0, at = 0;
    for (int d = 0; d < 4; d++) {
        int q = p + D4[d], v = b->c[q];
        if (v == E) lib_add(b, b->head[p], q);
        else if (v != OFF) lib_del(b, b->head[q], p);
    }
    for (int d = 0; d < 4; d++) {
        int q = p + D4[d];
        if (b->c[q] != col || b->head[q] == h) continue;
        int o = b->head[q];
        if (b->size[o] > b->size[h]) { int t = o; o = h; h = t; }
        b->libs[h] += b->libs[o]; b->sum[h] += b->sum[o]; b->sq[h] += b->sq[o]; b->size[h] += b->size[o];
        int s = o;
        do { b->head[s] = (int16_t)h; s = b->next[s]; } while (s != o);
        int t = b->next[h]; b->next[h] = b->next[o]; b->next[o] = (int16_t)t;
    }
    for (int d = 0; d < 4; d++) {
        int q = p + D4[d];
        if (b->c[q] == opp && b->libs[b->head[q]] == 0) { int n = take_off(b, b->head[q]); taken += n; at = q; }
    }
    b->cap[col] += taken;
    b->ko = taken == 1 && b->size[b->head[p]] == 1 && b->libs[b->head[p]] == 1 ? at : 0;
}

static bool eye(const bd *b, int p, int col)
{
    for (int d = 0; d < 4; d++) { int v = b->c[p + D4[d]]; if (v != col && v != OFF) return false; }
    int bad = 0, edge = 0;
    for (int d = 0; d < 4; d++) { int v = b->c[p + DG[d]]; if (v == OFF) edge = 1; else if (v == 3 - col) bad++; }
    return bad + edge < 2;
}

/* is it worth running: does the point give the chain (or a friend) some air */
static bool breathes(const bd *b, int p, int col)
{
    int e = 0;
    for (int d = 0; d < 4; d++) {
        int q = p + D4[d], v = b->c[q];
        if (v == E) e++;
        else if (v == col && !atari(b, b->head[q])) e += 2;
        else if (v == 3 - col && atari(b, b->head[q])) e += 2;
    }
    return e >= 2;
}

/* a move in answer to the last one: catch, save, or play close by */
static int reply(bd *b, int col)
{
    int l = b->last;
    if (l == PASS) return 0;
    if (b->c[l] == 3 - col && atari(b, b->head[l])) { int p = only_lib(b, b->head[l]); if (legal(b, p, col)) return p; }
    for (int d = 0; d < 4; d++) {
        int q = l + D4[d];
        if (b->c[q] != col || !atari(b, b->head[q])) continue;
        int h = b->head[q], s = h;
        do {                                               /* take one of the stones around it */
            for (int k = 0; k < 4; k++) { int r = s + D4[k]; if (b->c[r] == 3 - col && atari(b, b->head[r])) { int p = only_lib(b, b->head[r]); if (legal(b, p, col)) return p; } }
            s = b->next[s];
        } while (s != h);
        int p = only_lib(b, h);
        if (legal(b, p, col) && breathes(b, p, col)) return p;
    }
    if (rnd() % 100 < 60) {
        /* cuts, hanes and the like next to the last stone */
        int cand[8], n = 0;
        for (int k = 0; k < 8; k++) {
            int p = l + (k < 4 ? D4[k] : DG[k - 4]);
            if (b->c[p] != E || !legal(b, p, col) || eye(b, p, col)) continue;
            int own = 0, opp = 0, off = 0;
            for (int d = 0; d < 4; d++) { int v = b->c[p + D4[d]]; if (v == col) own++; else if (v == OFF) off++; else if (v != E) opp++; }
            int dg = 0;
            for (int d = 0; d < 4; d++) if (b->c[p + DG[d]] == 3 - col) dg++;
            if ((opp == 1 && own == 1) || (opp >= 1 && dg >= 1 && own <= 1) || (own == 2 && opp == 2) || (off && opp == 1 && own)) cand[n++] = p;
        }
        if (n) return cand[rnd() % (unsigned)n];
    }
    return 0;
}

static int random_move(bd *b, int col)
{
    int s = b->ne ? (int)(rnd() % (unsigned)b->ne) : 0;
    for (int i = 0; i < b->ne; i++) {
        int p = b->empty[(s + i) % b->ne];
        if (!legal(b, p, col) || eye(b, p, col)) continue;
        /* do not fill oneself in: a big own chain put into atari */
        if (i < 4 && !breathes(b, p, col)) { bool air = false; for (int d = 0; d < 4; d++) if (b->c[p + D4[d]] == E) air = true; if (!air && rnd() % 4) continue; }
        return p;
    }
    return PASS;
}

/* > 0: black leads (area, without komi) */
static int area(const bd *b, int8_t *own)
{
    int s = 0;
    for (int i = 0; i < np; i++) {
        int p = pts[i], v = b->c[p], o = 0;
        if (v == E) {
            int bl = 0, wl = 0;
            for (int d = 0; d < 4; d++) { int q = b->c[p + D4[d]]; if (q == B) bl++; else if (q == WH) wl++; }
            o = bl && !wl ? 1 : wl && !bl ? -1 : 0;
        } else o = v == B ? 1 : -1;
        s += o;
        if (own) own[p] = (int8_t)o;
    }
    return s;
}

static int playout(bd *b, int col, int8_t *first, int max)
{
    for (int n = 0; n < max && b->passes < 2; n++) {
        int p = reply(b, col);
        if (!p) p = random_move(b, col);
        if (p && first && !first[p]) first[p] = (int8_t)col;
        play(b, p, col);
        col = 3 - col;
    }
    return area(b, NULL);
}

/* ------------------------------------------------------------ the tree */

typedef struct { int32_t child; int16_t nchild, move; int32_t n, rn; float w, rw; } node;
static node *T;
static int tn, tmax;

static void expand(int t, const bd *b, int col)
{
    if (T[t].nchild || tn + b->ne + 1 >= tmax) return;
    int c0 = tn, cnt = 0;
    for (int i = 0; i < b->ne; i++) {
        int p = b->empty[i];
        if (!legal(b, p, col) || eye(b, p, col)) continue;
        node *c = &T[tn++];
        *c = (node){ .move = (int16_t)p, .rn = 10, .rw = 5 };
        /* a first opinion: near the last stone, not on the edge while the board is empty, stones in danger */
        int r = p / W, q = p % W, edge = r < q ? r : q, e2 = SZ + 1 - r, e3 = SZ + 1 - q;
        if (e2 < edge) edge = e2;
        if (e3 < edge) edge = e3;
        bool lonely = true;
        for (int y = -2; y <= 2 && lonely; y++) for (int x = -2; x <= 2; x++) { int rr = r + y, cc = q + x; if (rr < 1 || cc < 1 || rr > SZ || cc > SZ) continue; int v = b->c[rr * W + cc]; if (v == B || v == WH) { lonely = false; break; } }
        if (lonely && edge == 1) { c->rn += 12; } else if (lonely && edge == 2) { c->rn += 8; c->rw += 2; } else if (lonely && (edge == 3 || edge == 4)) { c->rn += 8; c->rw += 6; }
        if (b->last) { int dr = abs(r - b->last / W), dc = abs(q - b->last % W), m = dr > dc ? dr : dc; if (m <= 2) { c->rn += 8; c->rw += 6; } }
        for (int d = 0; d < 4; d++) { int z = p + D4[d], v = b->c[z]; if ((v == B || v == WH) && atari(b, b->head[z])) { int sz = b->size[b->head[z]]; int k = v == col ? (breathes(b, p, col) ? 10 : 0) : 14; k += sz > 4 ? 10 : sz * 2; c->rn += k; c->rw += (float)k * 0.95f; } }
        if (suicide(b, p, 3 - col) && !breathes(b, p, col)) { c->rn += 4; c->rw += 1; }
        cnt++;
    }
    T[t].child = c0;
    T[t].nchild = (int16_t)cnt;
}

static int simulate(const bd *root, int col0, float komi)
{
    bd b = *root;
    int8_t first[PTS] = { 0 };
    int path[512], cols[512], n = 0, t = 0, col = col0;
    path[n] = 0; cols[n++] = 0;
    while (T[t].nchild && n < 500) {
        float best = -1e9f, lg = logf((float)T[t].n + 1);
        int bi = -1;
        for (int i = 0; i < T[t].nchild; i++) {
            node *c = &T[T[t].child + i];
            float beta = sqrtf(400.0f / (3.0f * (float)c->n + 400.0f));
            float v = (1 - beta) * (c->n ? c->w / (float)c->n : 0.5f) + beta * (c->rw / (float)c->rn) + 0.25f * sqrtf(lg / (float)(c->n + 1));
            if (v > best) { best = v; bi = i; }
        }
        t = T[t].child + bi;
        int p = T[t].move;
        if (!legal(&b, p, col)) { T[t].n += 1; break; }       /* cannot happen: the same position gives the same list */
        play(&b, p, col);
        if (!first[p]) first[p] = (int8_t)col;
        path[n] = t; cols[n++] = col;
        col = 3 - col;
    }
    if (T[t].n >= 8 || t == 0) expand(t, &b, col);
    int s = playout(&b, col, first, np * 3);
    bool black = (float)s - komi > 0;
    for (int i = 0; i < n; i++) {
        node *x = &T[path[i]];
        x->n++;
        if (i > 0 && (cols[i] == B) == black) x->w += 1;
        int to_move = i == 0 ? col0 : 3 - cols[i];
        if (i + 1 < n || i == n - 1) for (int k = 0; k < x->nchild; k++) {
            node *c = &T[x->child + k];
            if (first[c->move] == to_move) { c->rn++; if ((to_move == B) == black) c->rw += 1; }
        }
    }
    return s;
}

/* ------------------------------------------------------------ Lua */

static bool load(lua_State *L, bd *b, int si, int bi)
{
    int n = (int)luaL_checkinteger(L, si);
    size_t l;
    const char *s = luaL_checklstring(L, bi, &l);
    if (n < 5 || n > MAXN || (int)l != n * n) { luaL_error(L, "bad board"); return false; }
    setup(n);
    clear(b);
    for (int i = 0; i < np; i++) if (s[i] == 'x' || s[i] == 'o') { int v = s[i] == 'x' ? B : WH; play(b, pts[i], v); }
    b->last = b->last2 = b->ko = b->passes = 0;
    b->cap[B] = b->cap[WH] = 0;
    return true;
}
static int colour(lua_State *L, int i) { return luaL_checkstring(L, i)[0] == 'x' ? B : WH; }
static void push_board(lua_State *L, const bd *b)
{
    char s[MAXN * MAXN];
    for (int i = 0; i < np; i++) s[i] = ".xo"[b->c[pts[i]]];
    lua_pushlstring(L, s, (size_t)np);
}
static bool same(const bd *b, const char *s, size_t n) { if ((int)n != np) return false; for (int i = 0; i < np; i++) if (s[i] != ".xo"[b->c[pts[i]]]) return false; return true; }

static int l_play(lua_State *L)
{
    bd b;
    load(L, &b, 1, 2);
    int col = colour(L, 3), i = (int)luaL_checkinteger(L, 4) - 1;
    if (i < 0 || i >= np || b.c[pts[i]] != E) { lua_pushnil(L); lua_pushstring(L, "taken"); return 2; }
    if (suicide(&b, pts[i], col)) { lua_pushnil(L); lua_pushstring(L, "suicide"); return 2; }
    play(&b, pts[i], col);
    push_board(L, &b);
    lua_pushinteger(L, b.cap[col]);
    return 2;
}
static int l_legal(lua_State *L)
{
    bd b;
    load(L, &b, 1, 2);
    int col = colour(L, 3);
    size_t kl = 0;
    const char *ko = luaL_optlstring(L, 4, NULL, &kl);
    lua_newtable(L);
    for (int i = 0; i < np; i++) {
        if (b.c[pts[i]] != E || suicide(&b, pts[i], col)) continue;
        if (ko) { bd q = b; play(&q, pts[i], col); if (q.cap[col] && same(&q, ko, kl)) continue; }
        lua_pushboolean(L, 1);
        lua_rawseti(L, -2, i + 1);
    }
    return 1;
}
static double opt(lua_State *L, int t, const char *k, double d) { lua_getfield(L, t, k); if (lua_isnumber(L, -1)) d = lua_tonumber(L, -1); lua_pop(L, 1); return d; }
static int l_think(lua_State *L)
{
    bd b;
    load(L, &b, 1, 2);
    int col = colour(L, 3);
    int time = (int)opt(L, 4, "time", 3000), most = (int)opt(L, 4, "playouts", 1e9), last = (int)opt(L, 4, "last", 0), noise = (int)opt(L, 4, "noise", 0);
    float komi = (float)opt(L, 4, "komi", 7);
    if (last > 0 && last <= np) b.last = pts[last - 1];
    size_t kl = 0;
    lua_getfield(L, 4, "ko");
    const char *ko = lua_tolstring(L, -1, &kl);
    if (ko) for (int i = 0; i < np; i++) if (legal(&b, pts[i], col)) { bd q = b; play(&q, pts[i], col); if (q.cap[col] == 1 && same(&q, ko, kl)) { b.ko = pts[i]; break; } }
    tmax = 260000;
    if (!T) T = malloc(sizeof(node) * (size_t)tmax);
    if (!T) return luaL_error(L, "out of memory");
    tn = 1;
    T[0] = (node){ 0 };
    rs = now_ms() | 1;
    uint32_t end = now_ms() + (uint32_t)time;
    expand(0, &b, col);
    int done = 0;
    if (T[0].nchild) while (done < most) { simulate(&b, col, komi); done++; if ((done & 15) == 0 && (int32_t)(now_ms() - end) > 0) break; }
    int bi = -1;
    float bn = -1;
    for (int i = 0; i < T[0].nchild; i++) {
        node *c = &T[T[0].child + i];
        float v = (float)c->n;
        if (noise) v *= 1 + (float)(rnd() % 100) * (float)noise / 2500.0f;
        if (v > bn) { bn = v; bi = T[0].child + i; }
    }
    float rate = bi >= 0 && T[bi].n ? T[bi].w / (float)T[bi].n : 0;
    int mv = bi >= 0 ? T[bi].move : PASS, idx = 0;
    for (int i = 0; i < np; i++) if (mv != PASS && pts[i] == mv) idx = i + 1;
    lua_pushinteger(L, idx);
    lua_pushnumber(L, rate);
    lua_pushinteger(L, done);
    return 3;
}
static int l_score(lua_State *L)
{
    bd b;
    load(L, &b, 1, 2);
    float komi = (float)luaL_optnumber(L, 3, 7);
    int n = (int)luaL_optinteger(L, 4, 300);
    static int own[PTS];
    memset(own, 0, sizeof(own));
    rs = 2463534242u;
    for (int i = 0; i < n; i++) {
        bd q = b;
        int8_t o[PTS];
        playout(&q, i & 1 ? B : WH, NULL, np * 3);
        area(&q, o);
        for (int k = 0; k < np; k++) own[pts[k]] += o[pts[k]];
    }
    /* stones mostly lost in the games are dead; then the empty places go to whoever surrounds them */
    char s[MAXN * MAXN];
    int lead = 0;
    for (int k = 0; k < np; k++) { int v = own[pts[k]]; int o = v > n * 3 / 10 ? 1 : v < -n * 3 / 10 ? -1 : 0; s[k] = o > 0 ? 'x' : o < 0 ? 'o' : '.'; lead += o; }
    lua_pushnumber(L, (double)lead - (double)komi);
    lua_pushlstring(L, s, (size_t)np);
    return 2;
}

GX_EXPORT int luaopen_gocore(lua_State *L)
{
    static const luaL_Reg f[] = { { "play", l_play }, { "legal", l_legal }, { "think", l_think }, { "score", l_score }, { NULL, NULL } };
    luaL_newlib(L, f);
    return 1;
}
