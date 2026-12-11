/*
 * Chess - the engine (lib/chesscore.so): rules and a computer opponent.
 *
 * Board: 0x88 (128 squares, a1 = 0, h8 = 119). Rules: castling, en passant,
 * promotion, check, mate, stalemate, the 50-move rule, threefold repetition,
 * insufficient material, FEN in and out, SAN.
 *
 * Search: iterative deepening, negamax alpha-beta with principal variation
 * search, a transposition table (Zobrist keys), quiescence search on captures
 * and promotions, check extension, null-move pruning, late-move reductions,
 * move ordering (hash move, captures by MVV-LVA, killers, history).
 * Evaluation: PeSTO piece-square tables tapered between middle game and end
 * game, mobility, pawn structure (doubled, isolated, passed), bishop pair,
 * rooks on open files, king shelter. The difficulty is a set of knobs (depth,
 * time, noise, mistakes, contempt and style weights) set from Lua.
 */
#include "lua.h"
#include "lauxlib.h"
#include <glyphex/native.h>

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <stdbool.h>

#ifndef GXSIM_APPS
GX_NATIVE_LIBRARY;
#endif

uint64_t uptime_us(void);                  /* the kernel's clock (exported) */
static uint32_t ms_now(void) { return (uint32_t)(uptime_us() / 1000u); }

enum { EMPTY = 0, PAWN = 1, KNIGHT, BISHOP, ROOK, QUEEN, KING };
#define WHITE 8
#define BLACK 16
#define COLOR(p) ((p) & 24)
#define TYPE(p) ((p) & 7)
#define OFFB(s) ((s) & 0x88)
#define SQ(f, r) ((r) * 16 + (f))
#define FILE_OF(s) ((s) & 7)
#define RANK_OF(s) ((s) >> 4)

typedef struct { uint8_t from, to, promo, flags; int16_t score; } move_t;
enum { MF_CAPTURE = 1, MF_EP = 2, MF_CASTLE = 4, MF_DOUBLE = 8, MF_PROMO = 16 };

typedef struct {
    uint8_t b[128];
    int side;                  /* WHITE or BLACK to move */
    int castle;                /* 1 K, 2 Q, 4 k, 8 q */
    int ep;                    /* en-passant target square or -1 */
    int half, full;
    int king[2];
    uint64_t key;
} pos_t;

typedef struct { move_t m; uint8_t captured; int castle, ep, half; uint64_t key; } undo_t;

#define MAXPLY 128
#define HIST 1024

static pos_t P;
static undo_t U[HIST];
static uint64_t keys_hist[HIST];
static int hply;

/* ------------------------------------------------------------ Zobrist */

static uint64_t zpiece[32][128], zside, zcastle[16], zep[128];
static uint64_t rng_state = 0x9E3779B97F4A7C15ull;
static uint64_t rnd64(void) { uint64_t x = rng_state; x ^= x << 13; x ^= x >> 7; x ^= x << 17; return rng_state = x; }

static void zinit(void)
{
    static bool done;
    if (done) return;
    done = true;
    for (int p = 0; p < 32; p++) for (int s = 0; s < 128; s++) zpiece[p][s] = rnd64();
    zside = rnd64();
    for (int i = 0; i < 16; i++) zcastle[i] = rnd64();
    for (int i = 0; i < 128; i++) zep[i] = rnd64();
}

static uint64_t compute_key(void)
{
    uint64_t k = 0;
    for (int s = 0; s < 128; s++) if (!OFFB(s) && P.b[s]) k ^= zpiece[P.b[s]][s];
    if (P.side == BLACK) k ^= zside;
    k ^= zcastle[P.castle];
    if (P.ep >= 0) k ^= zep[P.ep];
    return k;
}

static int cidx(int c) { return c == WHITE ? 0 : 1; }

/* ------------------------------------------------------------ attacks and moves */

static const int KN[8] = { 33, 31, 18, 14, -33, -31, -18, -14 };
static const int KG[8] = { 1, -1, 16, -16, 17, 15, -17, -15 };
static const int BI[4] = { 17, 15, -17, -15 };
static const int RO[4] = { 1, -1, 16, -16 };

static bool attacked(int sq, int by)
{
    int dir = by == WHITE ? -16 : 16;                 /* where an attacking pawn stands */
    int p1 = sq + dir - 1, p2 = sq + dir + 1;
    if (!OFFB(p1) && P.b[p1] == (by | PAWN)) return true;
    if (!OFFB(p2) && P.b[p2] == (by | PAWN)) return true;
    for (int i = 0; i < 8; i++) { int t = sq + KN[i]; if (!OFFB(t) && P.b[t] == (by | KNIGHT)) return true; }
    for (int i = 0; i < 8; i++) { int t = sq + KG[i]; if (!OFFB(t) && P.b[t] == (by | KING)) return true; }
    for (int i = 0; i < 4; i++) {
        for (int t = sq + BI[i]; !OFFB(t); t += BI[i]) {
            int p = P.b[t];
            if (p) { if (COLOR(p) == by && (TYPE(p) == BISHOP || TYPE(p) == QUEEN)) return true; break; }
        }
        for (int t = sq + RO[i]; !OFFB(t); t += RO[i]) {
            int p = P.b[t];
            if (p) { if (COLOR(p) == by && (TYPE(p) == ROOK || TYPE(p) == QUEEN)) return true; break; }
        }
    }
    return false;
}

static bool in_check(int c) { return attacked(P.king[cidx(c)], c ^ 24); }

static void add(move_t *l, int *n, int f, int t, int promo, int flags) { l[*n] = (move_t){ (uint8_t)f, (uint8_t)t, (uint8_t)promo, (uint8_t)flags, 0 }; (*n)++; }

static int gen(move_t *l, bool caps_only)
{
    int n = 0, us = P.side, them = us ^ 24;
    int fwd = us == WHITE ? 16 : -16, start = us == WHITE ? 1 : 6, last = us == WHITE ? 7 : 0;
    for (int s = 0; s < 128; s++) {
        if (OFFB(s)) { s += 7; continue; }
        int p = P.b[s];
        if (!p || COLOR(p) != us) continue;
        int ty = TYPE(p);
        if (ty == PAWN) {
            int t = s + fwd;
            if (!OFFB(t) && !P.b[t]) {
                if (RANK_OF(t) == last) { for (int pr = QUEEN; pr >= KNIGHT; pr--) add(l, &n, s, t, pr, MF_PROMO); }
                else if (!caps_only) {
                    add(l, &n, s, t, 0, 0);
                    if (RANK_OF(s) == start && !P.b[t + fwd]) add(l, &n, s, t + fwd, 0, MF_DOUBLE);
                }
            }
            for (int d = -1; d <= 1; d += 2) {
                int c = s + fwd + d;
                if (OFFB(c)) continue;
                if (P.b[c] && COLOR(P.b[c]) == them) {
                    if (RANK_OF(c) == last) { for (int pr = QUEEN; pr >= KNIGHT; pr--) add(l, &n, s, c, pr, MF_PROMO | MF_CAPTURE); }
                    else add(l, &n, s, c, 0, MF_CAPTURE);
                } else if (c == P.ep) add(l, &n, s, c, 0, MF_CAPTURE | MF_EP);
            }
        } else if (ty == KNIGHT || ty == KING) {
            const int *d = ty == KNIGHT ? KN : KG;
            for (int i = 0; i < 8; i++) {
                int t = s + d[i];
                if (OFFB(t)) continue;
                if (!P.b[t]) { if (!caps_only) add(l, &n, s, t, 0, 0); }
                else if (COLOR(P.b[t]) == them) add(l, &n, s, t, 0, MF_CAPTURE);
            }
            if (ty == KING && !caps_only) {
                if (us == WHITE && s == SQ(4, 0)) {
                    if ((P.castle & 1) && !P.b[5] && !P.b[6] && P.b[7] == (WHITE | ROOK) && !attacked(4, BLACK) && !attacked(5, BLACK) && !attacked(6, BLACK))
                        add(l, &n, s, 6, 0, MF_CASTLE);
                    if ((P.castle & 2) && !P.b[3] && !P.b[2] && !P.b[1] && P.b[0] == (WHITE | ROOK) && !attacked(4, BLACK) && !attacked(3, BLACK) && !attacked(2, BLACK))
                        add(l, &n, s, 2, 0, MF_CASTLE);
                }
                if (us == BLACK && s == SQ(4, 7)) {
                    if ((P.castle & 4) && !P.b[117] && !P.b[118] && P.b[119] == (BLACK | ROOK) && !attacked(116, WHITE) && !attacked(117, WHITE) && !attacked(118, WHITE))
                        add(l, &n, s, 118, 0, MF_CASTLE);
                    if ((P.castle & 8) && !P.b[115] && !P.b[114] && !P.b[113] && P.b[112] == (BLACK | ROOK) && !attacked(116, WHITE) && !attacked(115, WHITE) && !attacked(114, WHITE))
                        add(l, &n, s, 114, 0, MF_CASTLE);
                }
            }
        } else {
            const int *d = ty == BISHOP ? BI : RO;
            int nd = ty == QUEEN ? 8 : 4;
            for (int i = 0; i < nd; i++) {
                int dd = ty == QUEEN ? (i < 4 ? BI[i] : RO[i - 4]) : d[i];
                for (int t = s + dd; !OFFB(t); t += dd) {
                    if (!P.b[t]) { if (!caps_only) add(l, &n, s, t, 0, 0); continue; }
                    if (COLOR(P.b[t]) == them) add(l, &n, s, t, 0, MF_CAPTURE);
                    break;
                }
            }
        }
    }
    return n;
}

static const int CASTLE_MASK_FROM[128] = {
    [0] = ~2, [4] = ~3, [7] = ~1, [112] = ~8, [116] = ~12, [119] = ~4,
};
static int cmask(int s) { int m = CASTLE_MASK_FROM[s]; return m ? m : ~0; }

static bool make(move_t m)
{
    undo_t *u = &U[hply];
    u->m = m; u->castle = P.castle; u->ep = P.ep; u->half = P.half; u->key = P.key;
    keys_hist[hply] = P.key;
    int us = P.side, p = P.b[m.from];
    u->captured = P.b[m.to];
    P.key ^= zcastle[P.castle];
    if (P.ep >= 0) P.key ^= zep[P.ep];
    if (m.flags & MF_EP) {
        int cs = m.to + (us == WHITE ? -16 : 16);
        u->captured = P.b[cs];
        P.key ^= zpiece[P.b[cs]][cs];
        P.b[cs] = 0;
    } else if (u->captured) P.key ^= zpiece[u->captured][m.to];
    P.key ^= zpiece[p][m.from];
    P.b[m.from] = 0;
    int np = m.promo ? (us | m.promo) : p;
    P.b[m.to] = (uint8_t)np;
    P.key ^= zpiece[np][m.to];
    if (m.flags & MF_CASTLE) {
        int rf, rt;
        if (m.to == 6) { rf = 7; rt = 5; } else if (m.to == 2) { rf = 0; rt = 3; }
        else if (m.to == 118) { rf = 119; rt = 117; } else { rf = 112; rt = 115; }
        int r = P.b[rf];
        P.key ^= zpiece[r][rf] ^ zpiece[r][rt];
        P.b[rt] = (uint8_t)r; P.b[rf] = 0;
    }
    if (TYPE(p) == KING) P.king[cidx(us)] = m.to;
    P.castle &= cmask(m.from) & cmask(m.to);
    P.ep = (m.flags & MF_DOUBLE) ? (m.from + m.to) / 2 : -1;
    P.key ^= zcastle[P.castle];
    if (P.ep >= 0) P.key ^= zep[P.ep];
    P.half = (TYPE(p) == PAWN || u->captured) ? 0 : P.half + 1;
    if (us == BLACK) P.full++;
    P.side ^= 24;
    P.key ^= zside;
    hply++;
    if (in_check(us)) {                                  /* illegal: undo */
        hply--;
        P.side = us;
        P.b[m.from] = (uint8_t)p;
        P.b[m.to] = (m.flags & MF_EP) ? 0 : u->captured;
        if (m.flags & MF_EP) P.b[m.to + (us == WHITE ? -16 : 16)] = u->captured;
        if (m.flags & MF_CASTLE) {
            int rf, rt;
            if (m.to == 6) { rf = 7; rt = 5; } else if (m.to == 2) { rf = 0; rt = 3; }
            else if (m.to == 118) { rf = 119; rt = 117; } else { rf = 112; rt = 115; }
            P.b[rf] = P.b[rt]; P.b[rt] = 0;
        }
        if (TYPE(p) == KING) P.king[cidx(us)] = m.from;
        P.castle = u->castle; P.ep = u->ep; P.half = u->half; P.key = u->key;
        if (us == BLACK) P.full--;
        return false;
    }
    return true;
}

static void unmake(void)
{
    hply--;
    undo_t *u = &U[hply];
    move_t m = u->m;
    P.side ^= 24;
    int us = P.side;
    int moved = P.b[m.to];
    int p = m.promo ? (us | PAWN) : moved;
    P.b[m.from] = (uint8_t)p;
    if (m.flags & MF_EP) { P.b[m.to] = 0; P.b[m.to + (us == WHITE ? -16 : 16)] = u->captured; }
    else P.b[m.to] = u->captured;
    if (m.flags & MF_CASTLE) {
        int rf, rt;
        if (m.to == 6) { rf = 7; rt = 5; } else if (m.to == 2) { rf = 0; rt = 3; }
        else if (m.to == 118) { rf = 119; rt = 117; } else { rf = 112; rt = 115; }
        P.b[rf] = P.b[rt]; P.b[rt] = 0;
    }
    if (TYPE(p) == KING) P.king[cidx(us)] = m.from;
    P.castle = u->castle; P.ep = u->ep; P.half = u->half; P.key = u->key;
    if (us == BLACK) P.full--;
}

static int legal_moves(move_t *out)
{
    move_t l[256];
    int n = gen(l, false), k = 0;
    for (int i = 0; i < n; i++) if (make(l[i])) { unmake(); out[k++] = l[i]; }
    return k;
}

static void make_null(void)
{
    undo_t *u = &U[hply];
    u->m = (move_t){ 0, 0, 0, 0, 0 }; u->ep = P.ep; u->key = P.key; u->castle = P.castle; u->half = P.half; u->captured = 0;
    keys_hist[hply] = P.key;
    if (P.ep >= 0) P.key ^= zep[P.ep];
    P.ep = -1;
    P.side ^= 24; P.key ^= zside;
    hply++;
}
static void unmake_null(void) { hply--; undo_t *u = &U[hply]; P.side ^= 24; P.ep = u->ep; P.key = u->key; }

/* ------------------------------------------------------------ evaluation (PeSTO tables, a8..h1 order) */

static const int MG_VAL[7] = { 0, 82, 337, 365, 477, 1025, 0 }, EG_VAL[7] = { 0, 94, 281, 297, 512, 936, 0 };
static const int PHASE[7] = { 0, 0, 1, 1, 2, 4, 0 };
static const int16_t MG_T[7][64] = { {0}, {
      0,   0,   0,   0,   0,   0,  0,   0, 98, 134,  61,  95,  68, 126, 34, -11, -6,   7,  26,  31,  65,  56, 25, -20,
    -14,  13,   6,  21,  23,  12, 17, -23,-27,  -2,  -5,  12,  17,   6, 10, -25,-26,  -4,  -4, -10,   3,   3, 33, -12,
    -35,  -1, -20, -23, -15,  24, 38, -22,  0,   0,   0,   0,   0,   0,  0,   0 }, {
   -167, -89, -34, -49,  61, -97, -15,-107, -73, -41,  72,  36,  23,  62,   7, -17, -47,  60,  37,  65,  84, 129,  73,  44,
     -9,  17,  19,  53,  37,  69,  18,  22, -13,   4,  16,  13,  28,  19,  21,  -8, -23,  -9,  12,  10,  19,  17,  25, -16,
    -29, -53, -12,  -3,  -1,  18, -14, -19,-105, -21, -58, -33, -17, -28, -19, -23 }, {
    -29,   4, -82, -37, -25, -42,   7,  -8, -26,  16, -18, -13,  30,  59,  18, -47, -16,  37,  43,  40,  35,  50,  37,  -2,
     -4,   5,  19,  50,  37,  37,   7,  -2, -6,  13,  13,  26,  34,  12,  10,   4,  0,  15,  15,  15,  14,  27,  18,  10,
      4,  15,  16,   0,   7,  21,  33,   1,-33,  -3, -14, -21, -13, -12, -39, -21 }, {
     32,  42,  32,  51, 63,  9,  31,  43, 27,  32,  58,  62, 80, 67,  26,  44, -5,  19,  26,  36, 17, 45,  61,  16,
    -24, -11,   7,  26, 24, 35,  -8, -20,-36, -26, -12,  -1,  9, -7,   6, -23,-45, -25, -16, -17,  3,  0,  -5, -33,
    -44, -16, -20,  -9, -1, 11,  -6, -71,-19, -13,   1,  17, 16,  7, -37, -26 }, {
    -28,   0,  29,  12,  59,  44,  43,  45, -24, -39,  -5,   1, -16,  57,  28,  54, -13, -17,   7,   8,  29,  56,  47,  57,
    -27, -27, -16, -16,  -1,  17,  -2,   1, -9, -26,  -9, -10,  -2,  -4,   3,  -3,-14,   2, -11,  -2,  -5,   2,  14,   5,
    -35,  -8,  11,   2,   8,  15,  -3,   1, -1, -18,  -9,  10, -15, -25, -31, -50 }, {
    -65,  23,  16, -15, -56, -34,   2,  13, 29,  -1, -20,  -7,  -8,  -4, -38, -29, -9,  24,   2, -16, -20,   6,  22, -22,
    -17, -20, -12, -27, -30, -25, -14, -36,-49,  -1, -27, -39, -46, -44, -33, -51,-14, -14, -22, -46, -44, -30, -15, -27,
      1,   7,  -8, -64, -43, -16,   9,   8,-15,  36,  12, -54,   8, -28,  24,  14 } };
static const int16_t EG_T[7][64] = { {0}, {
      0,   0,   0,   0,   0,   0,   0,   0,178, 173, 158, 134, 147, 132, 165, 187, 94, 100,  85,  67,  56,  53,  82,  84,
     32,  24,  13,   5,  -2,   4,  17,  17, 13,   9,  -3,  -7,  -7,  -8,   3,  -1,  4,   7,  -6,   1,   0,  -5,  -1,  -8,
     13,   8,   8,  10,  13,   0,   2,  -7,  0,   0,   0,   0,   0,   0,   0,   0 }, {
    -58, -38, -13, -28, -31, -27, -63, -99,-25,  -8, -25,  -2,  -9, -25, -24, -52,-24, -20,  10,   9,  -1,  -9, -19, -41,
    -17,   3,  22,  22,  22,  11,   8, -18,-18,  -6,  16,  25,  16,  17,   4, -18,-23,  -3,  -1,  15,  10,  -3, -20, -22,
    -42, -20, -10,  -5,  -2, -20, -23, -44,-29, -51, -23, -15, -22, -18, -50, -64 }, {
    -14, -21, -11,  -8, -7,  -9, -17, -24, -8,  -4,   7, -12, -3, -13,  -4, -14,  2,  -8,   0,  -1, -2,   6,   0,   4,
     -3,   9,  12,   9, 14,  10,   3,   2, -6,   3,  13,  19,  7,  10,  -3,  -9,-12,  -3,   8,  10, 13,   3,  -7, -15,
    -14, -18,  -7,  -1,  4,  -9, -15, -27,-23,  -9, -23,  -5, -9, -16,  -5, -17 }, {
     13, 10, 18, 15, 12,  12,   8,   5, 11, 13, 13, 11, -3,   3,   8,   3,  7,  7,  7,  5,  4,  -3,  -5,  -3,
      4,  3, 13,  1,  2,   1,  -1,   2,  3,  5,  8,  4, -5,  -6,  -8, -11, -4,  0, -5, -1, -7, -12,  -8, -16,
     -6, -6,  0,  2, -9,  -9, -11,  -3, -9,  2,  3, -1, -5, -13,   4, -20 }, {
     -9,  22,  22,  27,  27,  19,  10,  20,-17,  20,  32,  41,  58,  25,  30,   0,-20,   6,   9,  49,  47,  35,  19,   9,
      3,  22,  24,  45,  57,  40,  57,  36,-18,  28,  19,  47,  31,  34,  39,  23,-16, -27,  15,   6,   9,  17,  10,   5,
    -22, -23, -30, -16, -16, -23, -36, -32,-33, -28, -22, -43,  -5, -32, -20, -41 }, {
    -74, -35, -18, -18, -11,  15,   4, -17,-12,  17,  14,  17,  17,  38,  23,  11, 10,  17,  23,  15,  20,  45,  44,  13,
     -8,  22,  24,  27,  26,  33,  26,   3,-18,  -4,  21,  24,  27,  23,   9, -11,-19,  -3,  11,  21,  23,  16,   7,  -9,
    -27, -11,   4,  13,  14,   4,  -5, -17,-53, -34, -21, -11, -28, -14, -24, -43 } };

/* the knobs (set_options) */
static struct {
    int depth, time_ms, noise, blunder, contempt, mobility, king_safety, pawns, aggression;
    bool book;
} O = { 64, 3000, 0, 0, 10, 100, 100, 100, 100, true };

static int tidx(int s, int color) { int f = FILE_OF(s), r = RANK_OF(s); return color == WHITE ? (7 - r) * 8 + f : r * 8 + f; }

static int evaluate(void)
{
    int mg[2] = { 0, 0 }, eg[2] = { 0, 0 }, phase = 0;
    int pawns_file[2][8] = { { 0 } }, bishops[2] = { 0, 0 };
    int pawn_min_rank[2][8], pawn_max_rank[2][8];
    for (int c = 0; c < 2; c++) for (int f = 0; f < 8; f++) { pawn_min_rank[c][f] = 8; pawn_max_rank[c][f] = -1; }
    for (int s = 0; s < 128; s++) {
        if (OFFB(s)) { s += 7; continue; }
        int p = P.b[s];
        if (!p) continue;
        int c = cidx(COLOR(p)), t = TYPE(p), i = tidx(s, COLOR(p));
        mg[c] += MG_VAL[t] + MG_T[t][i];
        eg[c] += EG_VAL[t] + EG_T[t][i];
        phase += PHASE[t];
        if (t == PAWN) {
            int f = FILE_OF(s), r = RANK_OF(s);
            pawns_file[c][f]++;
            if (r < pawn_min_rank[c][f]) pawn_min_rank[c][f] = r;
            if (r > pawn_max_rank[c][f]) pawn_max_rank[c][f] = r;
        }
        if (t == BISHOP) bishops[c]++;
    }
    /* pawn structure, rooks, mobility, king shelter */
    int extra[2] = { 0, 0 }, extra_eg[2] = { 0, 0 };
    for (int s = 0; s < 128; s++) {
        if (OFFB(s)) { s += 7; continue; }
        int p = P.b[s];
        if (!p) continue;
        int c = cidx(COLOR(p)), o = c ^ 1, t = TYPE(p), f = FILE_OF(s), r = RANK_OF(s);
        if (t == PAWN) {
            bool isolated = (f == 0 || !pawns_file[c][f - 1]) && (f == 7 || !pawns_file[c][f + 1]);
            if (isolated) { extra[c] -= 12 * O.pawns / 100; extra_eg[c] -= 18 * O.pawns / 100; }
            bool passed = true;
            for (int df = -1; df <= 1 && passed; df++) {
                int ff = f + df;
                if (ff < 0 || ff > 7 || !pawns_file[o][ff]) continue;
                if (c == 0 ? pawn_max_rank[o][ff] > r : pawn_min_rank[o][ff] < r) passed = false;
            }
            if (passed) {
                int adv = c == 0 ? r : 7 - r;
                extra[c] += adv * 5 * O.pawns / 100;
                extra_eg[c] += adv * adv * 4 * O.pawns / 100;
            }
        } else if (t != KING) {
            int mob = 0;
            const int *d = t == KNIGHT ? KN : t == BISHOP ? BI : RO;
            int nd = t == KNIGHT ? 8 : t == QUEEN ? 8 : 4;
            for (int i = 0; i < nd; i++) {
                int dd = t == QUEEN ? (i < 4 ? BI[i] : RO[i - 4]) : d[i];
                for (int q = s + dd; !OFFB(q); q += dd) {
                    if (P.b[q] && COLOR(P.b[q]) == (c == 0 ? WHITE : BLACK)) break;
                    mob++;
                    if (P.b[q] || t == KNIGHT) break;
                }
            }
            int w = t == KNIGHT ? 4 : t == BISHOP ? 4 : t == ROOK ? 2 : 1;
            extra[c] += mob * w * O.mobility / 100;
            extra_eg[c] += mob * w * O.mobility / 100;
            if (t == ROOK && !pawns_file[c][f]) extra[c] += (pawns_file[o][f] ? 10 : 20);
        } else {
            /* king shelter: own pawns in front, only while there is material */
            int shelter = 0;
            int fwd = c == 0 ? 16 : -16;
            for (int df = -1; df <= 1; df++) {
                int q = s + fwd + df;
                if (!OFFB(q) && P.b[q] == ((c == 0 ? WHITE : BLACK) | PAWN)) shelter += 12;
                else if (!OFFB(q + fwd) && P.b[q + fwd] == ((c == 0 ? WHITE : BLACK) | PAWN)) shelter += 6;
                else shelter -= 8;
            }
            extra[c] += shelter * O.king_safety / 100;
        }
    }
    for (int c = 0; c < 2; c++) if (bishops[c] >= 2) { extra[c] += 30; extra_eg[c] += 50; }
    if (phase > 24) phase = 24;
    int mgs = (mg[0] + extra[0]) - (mg[1] + extra[1]);
    int egs = (eg[0] + extra_eg[0]) - (eg[1] + extra_eg[1]);
    int score = (mgs * phase + egs * (24 - phase)) / 24;
    score = score * O.aggression / 100 + (100 - O.aggression) * 0;      /* style: scale positional differences */
    score += 12 * (P.side == WHITE ? 1 : -1);                          /* side to move */
    return P.side == WHITE ? score : -score;
}

/* ------------------------------------------------------------ search */

typedef struct { uint64_t key; int16_t score; int8_t depth; uint8_t flag; move_t move; } tt_t;
#define TT_BITS 17
static tt_t *TT;
enum { TT_EXACT = 1, TT_LOWER = 2, TT_UPPER = 3 };
#define INF 32000
#define MATE 30000

static move_t killers[MAXPLY][2];
static int history[2][128][128];
static uint32_t t_end;
static bool stop;
static long nodes;
static int root_side;

static bool same(move_t a, move_t b) { return a.from == b.from && a.to == b.to && a.promo == b.promo; }

static bool repeated(void)
{
    for (int i = hply - 2; i >= 0 && i >= hply - P.half; i -= 2) if (keys_hist[i] == P.key) return true;
    return false;
}

static void order(move_t *l, int n, move_t hm, int ply)
{
    static const int val[7] = { 0, 100, 320, 330, 500, 900, 2000 };
    for (int i = 0; i < n; i++) {
        move_t *m = &l[i];
        int s;
        if (same(*m, hm)) s = 1000000;
        else if (m->flags & MF_CAPTURE) {
            int victim = (m->flags & MF_EP) ? PAWN : TYPE(P.b[m->to]);
            s = 100000 + val[victim] * 10 - val[TYPE(P.b[m->from])] / 10;
        } else if (m->promo) s = 90000 + m->promo;
        else if (ply < MAXPLY && same(*m, killers[ply][0])) s = 80000;
        else if (ply < MAXPLY && same(*m, killers[ply][1])) s = 79000;
        else s = history[cidx(P.side)][m->from][m->to];
        m->score = (int16_t)(s > 32000 ? 32000 : s < -32000 ? -32000 : s);
        if (s >= 100000) m->score = (int16_t)(30000 + (s - 100000) / 10 > 32000 ? 32000 : 30000 + (s - 100000) / 10);
        if (s == 1000000) m->score = 32767;
    }
    for (int i = 1; i < n; i++) { move_t x = l[i]; int j = i; while (j > 0 && l[j - 1].score < x.score) { l[j] = l[j - 1]; j--; } l[j] = x; }
}

static void check_time(void) { if ((nodes & 1023) == 0 && (int32_t)(ms_now() - t_end) > 0) stop = true; }

static int quiesce(int alpha, int beta, int ply)
{
    nodes++;
    check_time();
    if (stop) return 0;
    int stand = evaluate();
    if (stand >= beta) return beta;
    if (stand > alpha) alpha = stand;
    if (ply >= MAXPLY - 1) return stand;
    move_t l[256];
    int n = gen(l, true);
    order(l, n, (move_t){ 0, 0, 0, 0, 0 }, MAXPLY);
    for (int i = 0; i < n; i++) {
        if (!make(l[i])) continue;
        int s = -quiesce(-beta, -alpha, ply + 1);
        unmake();
        if (stop) return 0;
        if (s >= beta) return beta;
        if (s > alpha) alpha = s;
    }
    return alpha;
}

static bool has_pieces(int c)
{
    for (int s = 0; s < 128; s++) { if (OFFB(s)) { s += 7; continue; } int p = P.b[s]; if (p && COLOR(p) == c && TYPE(p) != PAWN && TYPE(p) != KING) return true; }
    return false;
}

static int search(int depth, int alpha, int beta, int ply, bool null_ok)
{
    if (ply && (P.half >= 100 || repeated())) return ply & 1 ? O.contempt : -O.contempt;    /* draws: contempt */
    bool check = in_check(P.side);
    if (check) depth++;
    if (depth <= 0) return quiesce(alpha, beta, ply);
    nodes++;
    check_time();
    if (stop) return 0;
    if (ply >= MAXPLY - 2) return evaluate();
    tt_t *e = &TT[P.key & ((1u << TT_BITS) - 1)];
    move_t hm = { 0, 0, 0, 0, 0 };
    if (e->key == P.key) {
        hm = e->move;
        if (ply && e->depth >= depth) {
            int s = e->score;
            if (s > MATE - 200) s -= ply; else if (s < -MATE + 200) s += ply;
            if (e->flag == TT_EXACT) return s;
            if (e->flag == TT_LOWER && s >= beta) return s;
            if (e->flag == TT_UPPER && s <= alpha) return s;
        }
    }
    bool pv = beta - alpha > 1;
    /* null move */
    if (null_ok && !pv && !check && depth >= 3 && has_pieces(P.side) && evaluate() >= beta) {
        make_null();
        int s = -search(depth - 3, -beta, -beta + 1, ply + 1, false);
        unmake_null();
        if (stop) return 0;
        if (s >= beta) return beta;
    }
    move_t l[256];
    int n = gen(l, false);
    order(l, n, hm, ply);
    int legal = 0, best = -INF, a0 = alpha;
    move_t bm = { 0, 0, 0, 0, 0 };
    for (int i = 0; i < n; i++) {
        move_t m = l[i];
        if (!make(m)) continue;
        legal++;
        int s;
        bool quiet = !(m.flags & MF_CAPTURE) && !m.promo;
        if (legal == 1) s = -search(depth - 1, -beta, -alpha, ply + 1, true);
        else {
            int r = 0;
            if (depth >= 3 && quiet && !check && legal > 3 && !in_check(P.side)) r = legal > 8 ? 2 : 1;
            s = -search(depth - 1 - r, -alpha - 1, -alpha, ply + 1, true);
            if (s > alpha && (r || s < beta)) s = -search(depth - 1, -beta, -alpha, ply + 1, true);
        }
        unmake();
        if (stop) return 0;
        if (s > best) { best = s; bm = m; }
        if (s > alpha) {
            alpha = s;
            if (s >= beta) {
                if (quiet && ply < MAXPLY) {
                    if (!same(killers[ply][0], m)) { killers[ply][1] = killers[ply][0]; killers[ply][0] = m; }
                    int *h = &history[cidx(P.side)][m.from][m.to];
                    *h += depth * depth;
                    if (*h > 20000) for (int c = 0; c < 2; c++) for (int x = 0; x < 128; x++) for (int y = 0; y < 128; y++) history[c][x][y] /= 2;
                }
                break;
            }
        }
    }
    if (!legal) return check ? -MATE + ply : 0;
    int ts = best;
    if (ts > MATE - 200) ts += ply; else if (ts < -MATE + 200) ts -= ply;
    e->key = P.key;
    e->score = (int16_t)ts;
    e->depth = (int8_t)depth;
    e->flag = best <= a0 ? TT_UPPER : best >= beta ? TT_LOWER : TT_EXACT;
    e->move = bm;
    return best;
}

/* ------------------------------------------------------------ notation */

/* no strcpy/strcat: GCC turns them into stpcpy, which the kernel does not export */
static char *put(char *d, const char *s) { while (*s) *d++ = *s++; *d = 0; return d; }

static void sqname(int s, char *o) { o[0] = (char)('a' + FILE_OF(s)); o[1] = (char)('1' + RANK_OF(s)); o[2] = 0; }

static void uci(move_t m, char *o)
{
    sqname(m.from, o); sqname(m.to, o + 2);
    if (m.promo) { o[4] = " pnbrqk"[m.promo]; o[5] = 0; }
}

static bool parse_uci(const char *s, move_t *out)
{
    if (strlen(s) < 4) return false;
    int f = SQ(s[0] - 'a', s[1] - '1'), t = SQ(s[2] - 'a', s[3] - '1');
    int pr = 0;
    if (s[4]) { const char *x = strchr("nbrq", s[4]); if (x) pr = (int)(x - "nbrq") + KNIGHT; }
    move_t l[256];
    int n = legal_moves(l);
    for (int i = 0; i < n; i++)
        if (l[i].from == f && l[i].to == t && (!l[i].promo || l[i].promo == (pr ? pr : QUEEN))) { *out = l[i]; return true; }
    return false;
}

static void san(move_t m, char *o)
{
    int p = TYPE(P.b[m.from]);
    char *q = o;
    if (m.flags & MF_CASTLE) q = put(o, FILE_OF(m.to) == 6 ? "O-O" : "O-O-O");
    else {
        if (p != PAWN) {
            *q++ = " PNBRQK"[p];
            move_t l[256];
            int n = legal_moves(l);
            bool amb = false, samef = false, samer = false;
            for (int i = 0; i < n; i++) {
                if (l[i].to != m.to || l[i].from == m.from || TYPE(P.b[l[i].from]) != p) continue;
                amb = true;
                if (FILE_OF(l[i].from) == FILE_OF(m.from)) samef = true;
                if (RANK_OF(l[i].from) == RANK_OF(m.from)) samer = true;
            }
            if (amb) {
                if (!samef) *q++ = (char)('a' + FILE_OF(m.from));
                else if (!samer) *q++ = (char)('1' + RANK_OF(m.from));
                else { *q++ = (char)('a' + FILE_OF(m.from)); *q++ = (char)('1' + RANK_OF(m.from)); }
            }
        } else if (m.flags & MF_CAPTURE) *q++ = (char)('a' + FILE_OF(m.from));
        if (m.flags & MF_CAPTURE) *q++ = 'x';
        sqname(m.to, q); q += 2;
        if (m.promo) { *q++ = '='; *q++ = " PNBRQK"[m.promo]; }
    }
    make(m);
    if (in_check(P.side)) { move_t l[256]; *q++ = legal_moves(l) ? '+' : '#'; }
    unmake();
    *q = 0;
}

/* ------------------------------------------------------------ setup */

static int set_fen(const char *fen)
{
    zinit();
    memset(&P, 0, sizeof(P));
    hply = 0;
    int r = 7, f = 0;
    const char *s = fen;
    for (; *s && *s != ' '; s++) {
        if (*s == '/') { r--; f = 0; continue; }
        if (*s >= '1' && *s <= '8') { f += *s - '0'; continue; }
        const char *x = strchr("PNBRQKpnbrqk", *s);
        if (!x || f > 7 || r < 0) return -1;
        int i = (int)(x - "PNBRQKpnbrqk");
        int p = (i < 6 ? WHITE : BLACK) | (i % 6 + 1);
        P.b[SQ(f, r)] = (uint8_t)p;
        if (TYPE(p) == KING) P.king[cidx(COLOR(p))] = SQ(f, r);
        f++;
    }
    if (*s) s++;
    P.side = *s == 'b' ? BLACK : WHITE;
    while (*s && *s != ' ') s++;
    if (*s) s++;
    P.castle = 0;
    for (; *s && *s != ' '; s++) {
        if (*s == 'K') P.castle |= 1; else if (*s == 'Q') P.castle |= 2; else if (*s == 'k') P.castle |= 4; else if (*s == 'q') P.castle |= 8;
    }
    if (*s) s++;
    P.ep = -1;
    if (*s && *s != '-') { P.ep = SQ(s[0] - 'a', s[1] - '1'); s += 2; } else if (*s) s++;
    P.half = 0; P.full = 1;
    if (*s) sscanf(s, " %d %d", &P.half, &P.full);
    P.key = compute_key();
    return 0;
}

static void get_fen(char *o)
{
    char *q = o;
    for (int r = 7; r >= 0; r--) {
        int e = 0;
        for (int f = 0; f < 8; f++) {
            int p = P.b[SQ(f, r)];
            if (!p) { e++; continue; }
            if (e) { *q++ = (char)('0' + e); e = 0; }
            char c = " PNBRQK"[TYPE(p)];
            *q++ = COLOR(p) == WHITE ? c : (char)(c + 32);
        }
        if (e) *q++ = (char)('0' + e);
        if (r) *q++ = '/';
    }
    q += sprintf(q, " %c ", P.side == WHITE ? 'w' : 'b');
    if (!P.castle) *q++ = '-';
    if (P.castle & 1) *q++ = 'K';
    if (P.castle & 2) *q++ = 'Q';
    if (P.castle & 4) *q++ = 'k';
    if (P.castle & 8) *q++ = 'q';
    *q++ = ' ';
    if (P.ep >= 0) { sqname(P.ep, q); q += 2; } else *q++ = '-';
    sprintf(q, " %d %d", P.half, P.full);
}

static bool insufficient(void)
{
    int minors = 0, other = 0, bish_col[2] = { 0, 0 };
    for (int s = 0; s < 128; s++) {
        if (OFFB(s)) { s += 7; continue; }
        int t = TYPE(P.b[s]);
        if (!t || t == KING) continue;
        if (t == KNIGHT) minors++;
        else if (t == BISHOP) { minors++; bish_col[(FILE_OF(s) + RANK_OF(s)) & 1]++; }
        else other++;
    }
    if (other) return false;
    if (minors <= 1) return true;
    if (minors == bish_col[0] || minors == bish_col[1]) return true;     /* only same-coloured bishops */
    return false;
}

/* ------------------------------------------------------------ opening book (a few sound lines, for variety) */

static const char *const BOOK[] = {
    "e2e4 e7e5 g1f3 b8c6 f1b5 a7a6 b5a4 g8f6 e1g1 f8e7",
    "e2e4 e7e5 g1f3 b8c6 f1c4 f8c5 c2c3 g8f6 d2d4 e5d4",
    "e2e4 c7c5 g1f3 d7d6 d2d4 c5d4 f3d4 g8f6 b1c3 a7a6",
    "e2e4 c7c5 g1f3 b8c6 d2d4 c5d4 f3d4 g8f6 b1c3 e7e5",
    "e2e4 e7e6 d2d4 d7d5 b1c3 g8f6 c1g5 f8e7 e4e5 f6d7",
    "e2e4 c7c6 d2d4 d7d5 b1c3 d5e4 c3e4 c8f5 e4g3 f5g6",
    "d2d4 d7d5 c2c4 e7e6 b1c3 g8f6 c1g5 f8e7 e2e3 e8g8",
    "d2d4 d7d5 c2c4 c7c6 g1f3 g8f6 b1c3 d5c4 a2a4 c8f5",
    "d2d4 g8f6 c2c4 e7e6 b1c3 f8b4 e2e3 e8g8 f1d3 d7d5",
    "d2d4 g8f6 c2c4 g7g6 b1c3 f8g7 e2e4 d7d6 g1f3 e8g8",
    "c2c4 e7e5 b1c3 g8f6 g1f3 b8c6 g2g3 d7d5 c4d5 f6d5",
    "g1f3 d7d5 g2g3 g8f6 f1g2 g7g6 e1g1 f8g7 d2d3 e8g8",
    "e2e4 d7d5 e4d5 d8d5 b1c3 d5a5 d2d4 g8f6 g1f3 c8f5",
    "d2d4 d7d5 g1f3 g8f6 c1f4 e7e6 e2e3 c7c5 c2c3 b8c6",
    NULL
};

static bool book_move(move_t *out)
{
    if (!O.book || hply > 9) return false;
    char line[64] = "";
    /* the moves so far must be a prefix of a book line */
    char played[120] = "";
    char *pe = played;
    for (int i = 0; i < hply; i++) { char u[8]; uci(U[i].m, u); if (i) pe = put(pe, " "); pe = put(pe, u); }
    const char *cand[16];
    int nc = 0;
    for (int i = 0; BOOK[i] && nc < 16; i++) {
        size_t pl = strlen(played);
        if (strncmp(BOOK[i], played, pl) || (pl && BOOK[i][pl] != ' ')) continue;
        const char *nx = BOOK[i] + pl + (pl ? 1 : 0);
        if (!*nx) continue;
        cand[nc++] = nx;
    }
    if (!nc) return false;
    const char *pick = cand[rnd64() % (uint64_t)nc];
    int k = 0;
    while (pick[k] && pick[k] != ' ' && k < 6) { line[k] = pick[k]; k++; }
    line[k] = 0;
    return parse_uci(line, out);
}

/* ------------------------------------------------------------ think */

static move_t think(int *score_out, int *depth_out, char *pv_out)
{
    move_t best = { 0, 0, 0, 0, 0 };
    *score_out = 0; *depth_out = 0;
    if (book_move(&best)) { put(pv_out, "book"); return best; }
    move_t root[256];
    int n = legal_moves(root);
    if (!n) return best;
    if (n == 1) return root[0];
    if (!TT) { TT = calloc(1u << TT_BITS, sizeof(tt_t)); }
    memset(killers, 0, sizeof(killers));
    memset(history, 0, sizeof(history));
    stop = false;
    nodes = 0;
    root_side = P.side;
    t_end = ms_now() + (uint32_t)O.time_ms;
    int scores[256];
    for (int depth = 1; depth <= O.depth && depth < MAXPLY - 4; depth++) {
        int alpha = -INF, beta = INF, bi = -1, bs = -INF;
        move_t hm = TT && TT[P.key & ((1u << TT_BITS) - 1)].key == P.key ? TT[P.key & ((1u << TT_BITS) - 1)].move : best;
        order(root, n, hm, 0);
        for (int i = 0; i < n; i++) {
            make(root[i]);
            int s = i == 0 ? -search(depth - 1, -beta, -alpha, 1, true) : -search(depth - 1, -alpha - 1, -alpha, 1, true);
            if (i && s > alpha && !stop) s = -search(depth - 1, -beta, -alpha, 1, true);
            unmake();
            if (stop) break;
            scores[i] = s;
            if (s > bs) { bs = s; bi = i; }
            if (s > alpha) alpha = s;
        }
        if (stop && bi < 0) break;
        if (bi >= 0) {
            best = root[bi]; *score_out = bs; *depth_out = depth;
            /* noise and mistakes (easier levels): pick among the moves near the best */
            if (O.noise > 0 || O.blunder > 0) {
                int pick = bi, ps = bs - (int)(rnd64() % (uint64_t)(O.noise + 1));
                for (int i = 0; i < n && !stop; i++) {
                    if (scores[i] <= -MATE + 200) continue;
                    int s = scores[i] + (int)(rnd64() % (uint64_t)(O.noise + 1));
                    if (s > ps) { ps = s; pick = i; }
                }
                if (O.blunder > 0 && (int)(rnd64() % 100) < O.blunder) pick = (int)(rnd64() % (uint64_t)n);
                best = root[pick];
            }
            if (bs > MATE - 200 || bs < -MATE + 200) break;      /* a mate is found */
        }
        if (stop || (int32_t)(ms_now() - t_end) > -(O.time_ms / 2)) break;   /* not enough time for another depth */
    }
    char u[8];
    uci(best, u);
    sprintf(pv_out, "%s (%ld nodes)", u, nodes);
    return best;
}

/* ------------------------------------------------------------ Lua */

static void push_move(lua_State *L, move_t m)
{
    char u[8], s[16];
    uci(m, u);
    san(m, s);
    lua_createtable(L, 0, 6);
    lua_pushstring(L, u); lua_setfield(L, -2, "uci");
    lua_pushstring(L, s); lua_setfield(L, -2, "san");
    lua_pushinteger(L, FILE_OF(m.from) + 8 * RANK_OF(m.from)); lua_setfield(L, -2, "from");
    lua_pushinteger(L, FILE_OF(m.to) + 8 * RANK_OF(m.to)); lua_setfield(L, -2, "to");
    if (m.promo) { lua_pushinteger(L, m.promo); lua_setfield(L, -2, "promo"); }
    lua_pushboolean(L, (m.flags & MF_CAPTURE) != 0); lua_setfield(L, -2, "capture");
}

static int l_fen(lua_State *L)
{
    if (lua_isstring(L, 1)) {
        if (set_fen(lua_tostring(L, 1)) < 0) { lua_pushnil(L); lua_pushstring(L, "bad FEN"); return 2; }
        lua_pushboolean(L, 1);
        return 1;
    }
    char b[100];
    get_fen(b);
    lua_pushstring(L, b);
    return 1;
}

static int l_board(lua_State *L)
{
    lua_createtable(L, 64, 0);
    for (int i = 0; i < 64; i++) {
        int p = P.b[SQ(i % 8, i / 8)];
        char c[2] = { 0, 0 };
        if (p) { c[0] = " PNBRQK"[TYPE(p)]; if (COLOR(p) == BLACK) c[0] = (char)(c[0] + 32); }
        lua_pushstring(L, c);
        lua_rawseti(L, -2, i);
    }
    return 1;
}

static int l_moves(lua_State *L)
{
    move_t l[256];
    int n = legal_moves(l);
    lua_createtable(L, n, 0);
    for (int i = 0; i < n; i++) { push_move(L, l[i]); lua_rawseti(L, -2, i + 1); }
    return 1;
}

static int l_play(lua_State *L)
{
    move_t m;
    if (!parse_uci(luaL_checkstring(L, 1), &m) || hply >= HIST - 1) { lua_pushnil(L); return 1; }
    char s[16];
    san(m, s);
    make(m);
    lua_pushstring(L, s);
    return 1;
}

static int l_undo(lua_State *L) { if (hply > 0) { unmake(); lua_pushboolean(L, 1); } else lua_pushboolean(L, 0); return 1; }

static int l_status(lua_State *L)
{
    move_t l[256];
    int n = legal_moves(l);
    bool chk = in_check(P.side);
    const char *st = "play";
    if (!n) st = chk ? "checkmate" : "stalemate";
    else if (P.half >= 100) st = "fifty";
    else if (insufficient()) st = "material";
    else {
        int reps = 0;
        for (int i = hply - 2; i >= 0 && i >= hply - P.half; i -= 2) if (keys_hist[i] == P.key) reps++;
        if (reps >= 2) st = "repetition";
    }
    lua_createtable(L, 0, 4);
    lua_pushstring(L, st); lua_setfield(L, -2, "state");
    lua_pushboolean(L, chk); lua_setfield(L, -2, "check");
    lua_pushstring(L, P.side == WHITE ? "w" : "b"); lua_setfield(L, -2, "turn");
    lua_pushinteger(L, P.full); lua_setfield(L, -2, "move");
    return 1;
}

static int l_think(lua_State *L)
{
    int score, depth;
    char pv[64] = "";
    move_t m = think(&score, &depth, pv);
    if (!m.from && !m.to) return 0;
    push_move(L, m);
    lua_pushinteger(L, score); lua_setfield(L, -2, "score");
    lua_pushinteger(L, depth); lua_setfield(L, -2, "depth");
    lua_pushinteger(L, nodes); lua_setfield(L, -2, "nodes");
    lua_pushstring(L, pv); lua_setfield(L, -2, "info");
    return 1;
}

static int l_options(lua_State *L)
{
    luaL_checktype(L, 1, LUA_TTABLE);
#define OPT(name, field, lo, hi) lua_getfield(L, 1, name); if (lua_isinteger(L, -1)) { int v = (int)lua_tointeger(L, -1); O.field = v < lo ? lo : v > hi ? hi : v; } lua_pop(L, 1)
    OPT("depth", depth, 1, 64);
    OPT("time", time_ms, 50, 120000);
    OPT("noise", noise, 0, 1000);
    OPT("mistakes", blunder, 0, 100);
    OPT("contempt", contempt, -200, 200);
    OPT("mobility", mobility, 0, 300);
    OPT("king_safety", king_safety, 0, 300);
    OPT("pawns", pawns, 0, 300);
    OPT("style", aggression, 50, 200);
#undef OPT
    lua_getfield(L, 1, "book"); if (!lua_isnil(L, -1)) O.book = lua_toboolean(L, -1); lua_pop(L, 1);
    rng_state ^= (uint64_t)ms_now() * 0x9E3779B97F4A7C15ull;
    return 0;
}

static int l_eval(lua_State *L) { int e = evaluate(); lua_pushinteger(L, P.side == WHITE ? e : -e); return 1; }
static int l_history(lua_State *L)
{
    lua_createtable(L, hply, 0);
    for (int i = 0; i < hply; i++) { char u[8]; uci(U[i].m, u); lua_pushstring(L, u); lua_rawseti(L, -2, i + 1); }
    return 1;
}

GX_EXPORT int luaopen_chesscore(lua_State *L)
{
    zinit();
    if (!P.king[0] && !P.king[1]) set_fen("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1");
    static const luaL_Reg f[] = {
        { "fen", l_fen }, { "board", l_board }, { "moves", l_moves }, { "play", l_play }, { "undo", l_undo },
        { "status", l_status }, { "think", l_think }, { "options", l_options }, { "eval", l_eval },
        { "history", l_history }, { NULL, NULL } };
    luaL_newlib(L, f);
    return 1;
}

#ifdef CHESS_PERFT
/* host test: perft counts against the published numbers */
uint32_t now_ms(void); uint64_t uptime_us(void) { return (uint64_t)now_ms() * 1000u; }
static uint64_t perft(int d)
{
    if (!d) return 1;
    move_t l[256];
    int n = gen(l, false);
    uint64_t c = 0;
    for (int i = 0; i < n; i++) if (make(l[i])) { c += perft(d - 1); unmake(); }
    return c;
}
int main(void)
{
    struct { const char *fen; int d; uint64_t n; } T[] = {
        { "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", 5, 4865609 },
        { "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1", 4, 4085603 },
        { "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1", 5, 674624 },
        { "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1", 4, 422333 },
        { "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8", 4, 2103487 },
    };
    int bad = 0;
    for (unsigned i = 0; i < sizeof(T) / sizeof(T[0]); i++) {
        set_fen(T[i].fen);
        uint64_t n = perft(T[i].d);
        printf("%s perft(%d) = %llu (expected %llu)\n", n == T[i].n ? "ok  " : "FAIL", T[i].d, (unsigned long long)n, (unsigned long long)T[i].n);
        bad += n != T[i].n;
    }
    return bad;
}
#endif
