/*
 * Reversi for GlyphexOS - rules and the computer (lib/revcore.so, require("revcore")).
 *
 * Bitboards, bit 0 = a1. Alpha-beta with a transposition table and iterative
 * deepening; the last moves are played out exactly. Checked by perft
 * (4, 12, 56, 244, 1396, 8200, 55092).
 *
 *   core.legal(own, other) -> { square, ... }         boards are 16-digit hex strings
 *   core.play(own, other, square) -> own, other (after the move, not swapped), { flipped }
 *   core.think(own, other, { depth, time (ms), noise, exact }) -> square, score, depth | nil
 *   core.perft(depth)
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

typedef uint64_t bb;
#define NOT_A 0xfefefefefefefefeull
#define NOT_H 0x7f7f7f7f7f7f7f7full
#define CORNERS 0x8100000000000081ull
#define LSB(x) __builtin_ctzll(x)
static inline int pop32(uint32_t v) { v -= (v >> 1) & 0x55555555u; v = (v & 0x33333333u) + ((v >> 2) & 0x33333333u); return (int)((((v + (v >> 4)) & 0x0F0F0F0Fu) * 0x01010101u) >> 24); }
static inline int POP(bb x) { return pop32((uint32_t)x) + pop32((uint32_t)(x >> 32)); }

static bb shift(bb x, int d)
{
    switch (d) {
    case 0: return x << 8;
    case 1: return x >> 8;
    case 2: return (x & NOT_H) << 1;
    case 3: return (x & NOT_A) >> 1;
    case 4: return (x & NOT_H) << 9;
    case 5: return (x & NOT_A) << 7;
    case 6: return (x & NOT_H) >> 7;
    default: return (x & NOT_A) >> 9;
    }
}
static bb moves(bb p, bb o)
{
    bb e = ~(p | o), m = 0;
    for (int d = 0; d < 8; d++) {
        bb x = shift(p, d) & o;
        for (int i = 0; i < 5; i++) x |= shift(x, d) & o;
        m |= shift(x, d) & e;
    }
    return m;
}
static bb flips(bb p, bb o, int sq)
{
    bb f = 0, s = 1ull << sq;
    for (int d = 0; d < 8; d++) {
        bb l = 0, x = shift(s, d);
        while (x & o) { l |= x; x = shift(x, d); }
        if (x & p) f |= l;
    }
    return f;
}

/* the worth of squares: corners, and how bad it is to stand next to an empty one */
static int edges(bb p, bb o)
{
    static const uint8_t C[4] = { 0, 7, 56, 63 }, X[4] = { 9, 14, 49, 54 }, N[4][2] = { { 1, 8 }, { 6, 15 }, { 48, 57 }, { 55, 62 } };
    int s = 0;
    for (int i = 0; i < 4; i++) {
        bb c = 1ull << C[i];
        if (p & c) s += 100; else if (o & c) s -= 100;
        else {
            if (p & (1ull << X[i])) s -= 45; else if (o & (1ull << X[i])) s += 45;
            for (int k = 0; k < 2; k++) { bb n = 1ull << N[i][k]; if (p & n) s -= 20; else if (o & n) s += 20; }
        }
    }
    /* discs along an edge from an own corner can never be turned */
    static const int8_t DIR[4][2] = { { 1, 8 }, { -1, 8 }, { 1, -8 }, { -1, -8 } };
    for (int i = 0; i < 4; i++) for (int k = 0; k < 2; k++) {
        bb c = 1ull << C[i], own = p & c ? p : o & c ? o : 0;
        int q = C[i];
        if (own) for (int n = 0; n < 6; n++) { q += DIR[i][k]; if (!(own & (1ull << q))) break; s += own == p ? 14 : -14; }
    }
    return s;
}
static int eval(bb p, bb o)
{
    bb pm = moves(p, o), om = moves(o, p), e = ~(p | o), near = 0;
    for (int d = 0; d < 8; d++) near |= shift(e, d);
    int empties = POP(e);
    int s = edges(p, o) + 8 * (POP(pm) - POP(om)) - 5 * (POP(p & near) - POP(o & near));
    if (!pm) s -= 25;
    if (!om) s += 25;
    if (empties < 18) s += (18 - empties) * (POP(p) - POP(o)) / 4;
    return s;
}

struct tt { bb p, o; int16_t score; int8_t depth, flag, move; };
#define TT_N (1 << 16)
static struct tt *TT;
static uint32_t t_end;
static bool stop;
static long nodes;
#ifdef GLYPHEX_SIM                                           /* the simulator's clock stands still while a program works */
#include <time.h>
static uint32_t now_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (uint32_t)(t.tv_sec * 1000 + t.tv_nsec / 1000000); }
#else
static uint32_t now_ms(void) { return (uint32_t)(uptime_us() / 1000u); }
#endif
static const int8_t ORDER[64] = {
    9, 1, 6, 5, 5, 6, 1, 9, 1, 0, 3, 3, 3, 3, 0, 1, 6, 3, 5, 4, 4, 5, 3, 6, 5, 3, 4, 4, 4, 4, 3, 5,
    5, 3, 4, 4, 4, 4, 3, 5, 6, 3, 5, 4, 4, 5, 3, 6, 1, 0, 3, 3, 3, 3, 0, 1, 9, 1, 6, 5, 5, 6, 1, 9 };

static int search(bb p, bb o, int depth, int a, int b, bool passed, bool exact)
{
    if ((++nodes & 1023) == 0 && (int32_t)(now_ms() - t_end) > 0) stop = true;
    if (stop) return 0;
    bb m = moves(p, o);
    if (!m) {
        if (passed || !moves(o, p)) { int d = POP(p) - POP(o); return d > 0 ? 20000 + d * 10 : d < 0 ? -20000 + d * 10 : 0; }
        return -search(o, p, depth, -b, -a, true, exact);
    }
    if (depth <= 0 && !exact) return eval(p, o);
    struct tt *t = &TT[((p * 0x9E3779B97F4A7C15ull) ^ (o * 0xC2B2AE3D27D4EB4Full)) >> 48];
    int best_m = -1;
    if (t->p == p && t->o == o) {
        best_m = t->move;
        if (t->depth >= depth) {
            if (t->flag == 0) return t->score;
            if (t->flag == 1 && t->score >= b) return t->score;
            if (t->flag == 2 && t->score <= a) return t->score;
        }
    }
    int list[34], val[34], n = 0;
    for (bb x = m; x; x &= x - 1) {
        int s = LSB(x), v = ORDER[s] * 8;
        if (s == best_m) v = 10000;
        else if (depth >= 3) { bb f = flips(p, o, s); v -= 6 * POP(moves(o ^ f, p | f | (1ull << s))); }
        int i = n++;
        while (i > 0 && val[i - 1] < v) { val[i] = val[i - 1]; list[i] = list[i - 1]; i--; }
        val[i] = v; list[i] = s;
    }
    int best = -32000, a0 = a;
    for (int i = 0; i < n; i++) {
        bb f = flips(p, o, list[i]), np = o ^ f, no = p | f | (1ull << list[i]);
        int v;
        if (i == 0) v = -search(np, no, depth - 1, -b, -a, false, exact);
        else { v = -search(np, no, depth - 1, -a - 1, -a, false, exact); if (v > a && v < b && !stop) v = -search(np, no, depth - 1, -b, -a, false, exact); }
        if (stop) return 0;
        if (v > best) { best = v; best_m = list[i]; }
        if (v > a) a = v;
        if (a >= b) break;
    }
    *t = (struct tt){ p, o, (int16_t)best, (int8_t)(depth > 120 ? 120 : depth), (int8_t)(best >= b ? 1 : best <= a0 ? 2 : 0), (int8_t)best_m };
    return best;
}

static bb board(lua_State *L, int i) { return strtoull(luaL_checkstring(L, i), NULL, 16); }
static void push(lua_State *L, bb b) { char s[20]; snprintf(s, sizeof(s), "%08lx%08lx", (unsigned long)(uint32_t)(b >> 32), (unsigned long)(uint32_t)b); lua_pushstring(L, s); }

static void push_list(lua_State *L, bb m)
{
    lua_newtable(L);
    int k = 0;
    for (; m; m &= m - 1) { lua_pushinteger(L, LSB(m)); lua_rawseti(L, -2, ++k); }
}
static int l_legal(lua_State *L) { push_list(L, moves(board(L, 1), board(L, 2))); return 1; }
static int l_play(lua_State *L)
{
    bb p = board(L, 1), o = board(L, 2);
    int s = (int)luaL_checkinteger(L, 3);
    bb f = s >= 0 && s < 64 && !((p | o) >> s & 1) ? flips(p, o, s) : 0;
    if (!f) return 0;
    push(L, p | f | (1ull << s));
    push(L, o ^ f);
    push_list(L, f);
    return 3;
}
static int opt(lua_State *L, const char *k, int d) { lua_getfield(L, 3, k); if (lua_isnumber(L, -1)) d = (int)lua_tointeger(L, -1); lua_pop(L, 1); return d; }
static int l_think(lua_State *L)
{
    bb p = board(L, 1), o = board(L, 2), m = moves(p, o);
    if (!m) return 0;
    int depth = opt(L, "depth", 6), time = opt(L, "time", 1500), noise = opt(L, "noise", 0), ex = opt(L, "exact", 12);
    if (!TT) TT = calloc(TT_N, sizeof(*TT));
    if (!TT) return luaL_error(L, "out of memory");
    stop = false; nodes = 0;
    t_end = now_ms() + (uint32_t)time;
    int empties = 64 - POP(p | o), best = LSB(m), score = 0, reached = 0;
    srand(now_ms());
    bool end = empties <= ex;
    if (end) memset(TT, 0, TT_N * sizeof(*TT));                                /* guesses and exact results do not mix */
    for (int d = end ? empties : 1; d <= (end ? empties : depth); d++) {
        int b = -32000, bm = -1, top = -32000;
        for (bb x = m; x; x &= x - 1) {
            int s = LSB(x);
            bb f = flips(p, o, s);
            int v = -search(o ^ f, p | f | (1ull << s), d - 1, -32000, noise || b == -32000 ? 32000 : -b, false, end);
            if (stop) break;
            if (v > top) top = v;
            if (noise) v += rand() % (noise + 1) - noise / 2;
            if (v > b) { b = v; bm = s; }
        }
        if (stop) break;
        if (bm >= 0) { best = bm; score = top; reached = d; }
        if (d >= empties) break;
    }
    lua_pushinteger(L, best);
    lua_pushinteger(L, score);
    lua_pushinteger(L, reached);
    return 3;
}
static long perft(bb p, bb o, int d, bool passed)
{
    if (!d) return 1;
    bb m = moves(p, o);
    if (!m) return passed ? 1 : perft(o, p, d - 1, true);
    long n = 0;
    for (; m; m &= m - 1) { int s = LSB(m); bb f = flips(p, o, s); n += perft(o ^ f, p | f | (1ull << s), d - 1, false); }
    return n;
}
static int l_perft(lua_State *L) { lua_pushinteger(L, (lua_Integer)perft(0x0000000810000000ull, 0x0000001008000000ull, (int)luaL_checkinteger(L, 1), false)); return 1; }

GX_EXPORT int luaopen_revcore(lua_State *L)
{
    static const luaL_Reg f[] = { { "legal", l_legal }, { "play", l_play }, { "think", l_think }, { "perft", l_perft }, { NULL, NULL } };
    luaL_newlib(L, f);
    return 1;
}
