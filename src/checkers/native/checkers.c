/*
 * Checkers for GlyphexOS - rules and the computer (lib/checkcore.so, require("checkcore")).
 *
 * One board and move generator for the families of draughts:
 *   english        8 x 8, short kings, men take forwards, any capture may be chosen
 *   international  10 x 10, flying kings, men take backwards too, the longest capture counts
 *   brazilian      international rules on 8 x 8
 *   russian        8 x 8, flying kings, any capture, a man reaching the last row goes on as a king
 * Checked by perft against the published counts.
 *
 * A board is a string, one character per square, row by row from the top:
 * "." empty, "w"/"W" white man/king, "b"/"B" black. White moves up.
 *   core.moves(rules, board, side) -> { { from, to, path = {...}, caps = {...}, board }, ... }   squares from 1
 *   core.think(rules, board, side, { depth, time, noise }) -> index of the move, score, depth
 *   core.perft(rules, depth), core.start(rules) -> board, size
 */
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

struct rules { const char *name; int size, rows; bool flying, back, longest, go_on; };
static const struct rules RULES[] = {
    { "english", 8, 3, false, false, false, false }, { "international", 10, 4, true, true, true, false },
    { "brazilian", 8, 3, true, true, true, false }, { "russian", 8, 3, true, true, false, true } };
static const struct rules *R = &RULES[0];
static int N;

enum { EMPTY = 0, MAN = 1, KING = 2 };
typedef struct { int8_t s[100]; } pos;                       /* > 0 white, < 0 black */
#define MAXPATH 22
typedef struct { uint8_t from, to, n, np; uint8_t cap[MAXPATH], path[MAXPATH]; } mv;
#define MAXMOVES 128

static const int DR[4] = { -1, -1, 1, 1 }, DC[4] = { -1, 1, -1, 1 };

static bool last_row(int sq, int side) { return side > 0 ? sq / N == 0 : sq / N == N - 1; }

static void put(mv *l, int *n, const mv *m) { if (*n < MAXMOVES) l[(*n)++] = *m; }

static void captures(pos *p, int side, int at, bool king, mv *m, mv *l, int *n)
{
    bool any = false;
    int r0 = at / N, c0 = at % N;
    for (int d = 0; d < 4; d++) {
        if (!king && !R->back && DR[d] != -side) continue;
        int r = r0 + DR[d], c = c0 + DC[d];
        if (king && R->flying) while (r >= 0 && r < N && c >= 0 && c < N && p->s[r * N + c] == 0) { r += DR[d]; c += DC[d]; }
        if (r < 0 || r >= N || c < 0 || c >= N) continue;
        int v = r * N + c;
        if (p->s[v] * side >= 0) continue;
        bool twice = false;
        for (int i = 0; i < m->n; i++) if (m->cap[i] == v) twice = true;
        if (twice || m->n >= MAXPATH - 1) continue;
        int tr = r + DR[d], tc = c + DC[d];
        while (tr >= 0 && tr < N && tc >= 0 && tc < N && p->s[tr * N + tc] == 0) {
            int t = tr * N + tc;
            any = true;
            mv k = *m;
            k.cap[k.n++] = (uint8_t)v;
            k.path[k.np++] = (uint8_t)t;
            k.to = (uint8_t)t;
            bool becomes = !king && last_row(t, side);
            if (becomes && !R->go_on && !R->flying) put(l, n, &k);              /* english: promotion ends the move */
            else captures(p, side, t, king || (becomes && R->go_on), &k, l, n);
            if (!king || !R->flying) break;
            tr += DR[d]; tc += DC[d];
        }
    }
    if (!any && m->n) put(l, n, m);
}

static bool same(const mv *a, const mv *b)
{
    if (a->from != b->from || a->to != b->to || a->n != b->n) return false;
    for (int i = 0; i < a->n; i++) { bool f = false; for (int j = 0; j < b->n; j++) if (a->cap[i] == b->cap[j]) f = true; if (!f) return false; }
    if (R->go_on) {                                          /* russian: one way round may crown the man, the other not */
        bool ka = false, kb = false;
        for (int i = 1; i < a->np; i++) if (a->path[i] / N == 0 || a->path[i] / N == N - 1) ka = true;
        for (int i = 1; i < b->np; i++) if (b->path[i] / N == 0 || b->path[i] / N == N - 1) kb = true;
        if (ka != kb) return false;
    }
    return true;
}

static int gen(pos *p, int side, mv *l, bool all_paths)
{
    int n = 0;
    for (int s = 0; s < N * N; s++) if (p->s[s] * side > 0) {
        mv m = { .from = (uint8_t)s, .to = (uint8_t)s };
        m.path[m.np++] = (uint8_t)s;
        int8_t v = p->s[s];
        p->s[s] = 0;
        captures(p, side, s, abs(v) == KING, &m, l, &n);
        p->s[s] = v;
    }
    if (n) {
        if (R->longest) {
            int best = 0, k = 0;
            for (int i = 0; i < n; i++) if (l[i].n > best) best = l[i].n;
            for (int i = 0; i < n; i++) if (l[i].n == best) l[k++] = l[i];
            n = k;
        }
        if (!all_paths) {                                    /* the same capture by another way round is one move */
            int k = 0;
            for (int i = 0; i < n; i++) { bool dup = false; for (int j = 0; j < k && !dup; j++) dup = same(&l[i], &l[j]); if (!dup) l[k++] = l[i]; }
            n = k;
        }
        return n;
    }
    for (int s = 0; s < N * N; s++) if (p->s[s] * side > 0) {
        bool king = abs(p->s[s]) == KING;
        for (int d = 0; d < 4; d++) {
            if (!king && DR[d] != -side) continue;
            int r = s / N + DR[d], c = s % N + DC[d];
            while (r >= 0 && r < N && c >= 0 && c < N && p->s[r * N + c] == 0) {
                mv m = { .from = (uint8_t)s, .to = (uint8_t)(r * N + c), .np = 2 };
                m.path[0] = m.from; m.path[1] = m.to;
                put(l, &n, &m);
                if (!king || !R->flying) break;
                r += DR[d]; c += DC[d];
            }
        }
    }
    return n;
}

static void make(pos *p, const mv *m, int side)
{
    int8_t v = p->s[m->from];
    p->s[m->from] = 0;
    for (int i = 0; i < m->n; i++) p->s[m->cap[i]] = 0;
    if (abs(v) == MAN) {
        bool k = last_row(m->to, side);
        if (R->go_on) for (int i = 1; i < m->np; i++) if (last_row(m->path[i], side)) k = true;
        if (k) v = (int8_t)(KING * side);
    }
    p->s[m->to] = v;
}

static int eval(const pos *p, int side)
{
    int s = 0, wm = 0, bm = 0, wk = 0, bk = 0;
    for (int q = 0; q < N * N; q++) {
        int v = p->s[q];
        if (!v) continue;
        int r = q / N, c = q % N, sd = v > 0 ? 1 : -1;
        int x;
        if (abs(v) == MAN) {
            int adv = v > 0 ? N - 1 - r : r;
            if (v > 0) wm++; else bm++;
            x = 100 + adv * 3 + (adv >= N - 3 ? 12 : 0);
            if (adv == 0) x += 10;                                             /* the back row keeps kings out */
            if (c == 0 || c == N - 1) x -= 4; else if (c >= N / 2 - 2 && c <= N / 2 + 1) x += 4;
        } else {
            if (v > 0) wk++; else bk++;
            x = R->flying ? 290 : 150;
            if (r > 0 && r < N - 1 && c > 0 && c < N - 1) x += 8;
            if (R->flying && r + c == N - 1) x += 12;                          /* the long diagonal */
        }
        s += sd * x;
    }
    int tw = wm + 2 * wk, tb = bm + 2 * bk;
    if (tw + tb < 14 && tw != tb) s += (tw > tb ? 1 : -1) * (20 - tw - tb) * 2;  /* ahead: trade pieces */
    return s * side;
}

struct tt { uint32_t key; int16_t score; int8_t depth, flag; uint8_t from, to; };
#define TT_N (1 << 16)
static struct tt *TT;
static uint32_t Z[100][5], t_end;
static bool stop;
static long nodes;
#ifdef GLYPHEX_SIM                                           /* the simulator's clock stands still while a program works */
#include <time.h>
static uint32_t now_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (uint32_t)(t.tv_sec * 1000 + t.tv_nsec / 1000000); }
#else
static uint32_t now_ms(void) { return (uint32_t)(uptime_us() / 1000u); }
#endif
static uint32_t hash(const pos *p, int side) { uint32_t h = side > 0 ? 0x1234567u : 0; for (int i = 0; i < N * N; i++) if (p->s[i]) h ^= Z[i][p->s[i] + 2]; return h; }

static int search(pos *p, int side, int depth, int a, int b, int ply)
{
    if ((++nodes & 255) == 0 && (int32_t)(now_ms() - t_end) > 0) stop = true;
    if (stop) return 0;
    mv *l = malloc(sizeof(mv) * MAXMOVES);
    if (!l) return eval(p, side);
    int n = gen(p, side, l, false), best = -30000;
    if (!n) { free(l); return -29000 + ply; }
    if (depth <= 0 && (l[0].n == 0 || ply > 40)) { free(l); return eval(p, side); }
    if (n == 1 && ply < 40) depth++;                                          /* a forced reply is not a decision */
    uint32_t h = hash(p, side);
    struct tt *t = &TT[h >> 16];
    int hf = -1, ht = -1;
    if (t->key == h) {
        hf = t->from; ht = t->to;
        if (t->depth >= depth && ply > 0 && (t->flag == 0 || (t->flag == 1 && t->score >= b) || (t->flag == 2 && t->score <= a))) { int s = t->score; free(l); return s; }
    }
    for (int i = 1; i < n; i++) if (l[i].from == hf && l[i].to == ht) { mv x = l[0]; l[0] = l[i]; l[i] = x; break; }
    int a0 = a, bi = 0;
    for (int i = 0; i < n; i++) {
        pos q = *p;
        make(&q, &l[i], side);
        int v = -search(&q, -side, depth - 1, -b, -a, ply + 1);
        if (stop) break;
        if (v > best) { best = v; bi = i; }
        if (v > a) a = v;
        if (a >= b) break;
    }
    if (!stop) *t = (struct tt){ h, (int16_t)best, (int8_t)(depth > 100 ? 100 : depth), (int8_t)(best >= b ? 1 : best <= a0 ? 2 : 0), l[bi].from, l[bi].to };
    free(l);
    return best;
}

/* ------------------------------------------------------------ Lua */

static void set_rules(lua_State *L, int i)
{
    const char *s = luaL_checkstring(L, i);
    R = NULL;
    for (size_t k = 0; k < sizeof(RULES) / sizeof(RULES[0]); k++) if (!strcmp(RULES[k].name, s)) R = &RULES[k];
    if (!R) { R = &RULES[0]; N = R->size; luaL_error(L, "unknown rules"); }
    N = R->size;
}
static void read_board(lua_State *L, int i, pos *p)
{
    size_t n;
    const char *s = luaL_checklstring(L, i, &n);
    memset(p, 0, sizeof(*p));
    if ((int)n != N * N) luaL_error(L, "the board has the wrong size");
    for (int k = 0; k < N * N; k++) p->s[k] = s[k] == 'w' ? 1 : s[k] == 'W' ? 2 : s[k] == 'b' ? -1 : s[k] == 'B' ? -2 : 0;
}
static void push_board(lua_State *L, const pos *p)
{
    char b[101];
    for (int k = 0; k < N * N; k++) b[k] = "Bb.wW"[p->s[k] + 2];
    lua_pushlstring(L, b, (size_t)(N * N));
}
static void start(pos *p)
{
    memset(p, 0, sizeof(*p));
    for (int r = 0; r < N; r++) for (int c = 0; c < N; c++) if ((r + c) % 2 == 1) { if (r < R->rows) p->s[r * N + c] = -1; else if (r >= N - R->rows) p->s[r * N + c] = 1; }
}
static int l_start(lua_State *L) { set_rules(L, 1); pos p; start(&p); push_board(L, &p); lua_pushinteger(L, N); return 2; }
static int side_of(lua_State *L, int i) { return luaL_checkstring(L, i)[0] == 'w' ? 1 : -1; }
static int l_moves(lua_State *L)
{
    set_rules(L, 1);
    pos p;
    read_board(L, 2, &p);
    int side = side_of(L, 3);
    mv *l = malloc(sizeof(mv) * MAXMOVES);
    if (!l) return luaL_error(L, "out of memory");
    int n = gen(&p, side, l, true);
    lua_createtable(L, n, 0);
    for (int i = 0; i < n; i++) {
        lua_createtable(L, 0, 5);
        lua_pushinteger(L, l[i].from + 1); lua_setfield(L, -2, "from");
        lua_pushinteger(L, l[i].to + 1); lua_setfield(L, -2, "to");
        lua_createtable(L, l[i].np, 0);
        for (int k = 0; k < l[i].np; k++) { lua_pushinteger(L, l[i].path[k] + 1); lua_rawseti(L, -2, k + 1); }
        lua_setfield(L, -2, "path");
        lua_createtable(L, l[i].n, 0);
        for (int k = 0; k < l[i].n; k++) { lua_pushinteger(L, l[i].cap[k] + 1); lua_rawseti(L, -2, k + 1); }
        lua_setfield(L, -2, "caps");
        pos q = p;
        make(&q, &l[i], side);
        push_board(L, &q); lua_setfield(L, -2, "board");
        lua_rawseti(L, -2, i + 1);
    }
    free(l);
    return 1;
}
static int opt(lua_State *L, const char *k, int d) { lua_getfield(L, 4, k); if (lua_isnumber(L, -1)) d = (int)lua_tointeger(L, -1); lua_pop(L, 1); return d; }
static int l_think(lua_State *L)
{
    set_rules(L, 1);
    pos p;
    read_board(L, 2, &p);
    int side = side_of(L, 3), depth = opt(L, "depth", 6), time = opt(L, "time", 1500), noise = opt(L, "noise", 0);
    if (!TT) {
        TT = calloc(TT_N, sizeof(*TT));
        uint32_t x = 2463534242u;
        for (int i = 0; i < 100; i++) for (int k = 0; k < 5; k++) { x ^= x << 13; x ^= x >> 17; x ^= x << 5; Z[i][k] = x; }
    }
    if (!TT) return luaL_error(L, "out of memory");
    memset(TT, 0, TT_N * sizeof(*TT));
    mv *l = malloc(sizeof(mv) * MAXMOVES);
    if (!l) return luaL_error(L, "out of memory");
    int n = gen(&p, side, l, true);                         /* the same order as core.moves */
    if (!n) { free(l); return 0; }
    stop = false; nodes = 0;
    srand(now_ms());
    t_end = now_ms() + (uint32_t)time;
    int best = rand() % n, score = 0, reached = 0;
    for (int d = 1; d <= depth && n > 1; d++) {
        int b = -32000, bi = -1, top = -32000;
        for (int k = 0; k < n; k++) {
            int i = k == 0 && reached ? best : k <= best && reached ? k - 1 : k;         /* the best so far first */
            if (i < 0) i = k;
            pos q = p;
            make(&q, &l[i], side);
            int v = -search(&q, -side, d - 1, -32000, noise || b == -32000 ? 32000 : -b, 1);
            if (stop) break;
            if (v > top) top = v;
            if (noise) v += rand() % (noise + 1) - noise / 2;
            if (v > b) { b = v; bi = i; }
        }
        if (stop) break;
        if (bi >= 0) { best = bi; score = top; reached = d; }
        if (top > 28000 || top < -28000) break;
    }
    free(l);
    lua_pushinteger(L, best + 1);
    lua_pushinteger(L, score);
    lua_pushinteger(L, reached);
    return 3;
}
static long perft(pos *p, int side, int d)
{
    mv *l = malloc(sizeof(mv) * MAXMOVES);
    int n = gen(p, side, l, false);
    long t = 0;
    if (d == 1) t = n;
    else for (int i = 0; i < n; i++) { pos q = *p; make(&q, &l[i], side); t += perft(&q, -side, d - 1); }
    free(l);
    return t;
}
static int l_perft(lua_State *L) { set_rules(L, 1); pos p; start(&p); lua_pushinteger(L, (lua_Integer)perft(&p, 1, (int)luaL_checkinteger(L, 2))); return 1; }

GX_EXPORT int luaopen_checkcore(lua_State *L)
{
    static const luaL_Reg f[] = { { "start", l_start }, { "moves", l_moves }, { "think", l_think }, { "perft", l_perft }, { NULL, NULL } };
    luaL_newlib(L, f);
    return 1;
}
