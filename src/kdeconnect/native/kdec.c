/*
 * KDE Connect for GlyphexOS - lib/kdec.so of the KDE Connect app.
 *
 * Speaks the KDE Connect protocol (version 8, compatible with 7) so that
 * KDE Connect on a computer (Linux, Windows, macOS) or GSConnect lists the
 * reader as a device. Only what the reader needs:
 *   - discovery: UDP identity packets on port 1716 (both ways), a TCP
 *     server on the first free port of 1716-1764;
 *   - TLS with a self-signed EC P-256 certificate (CN = device id), pairing
 *     with certificate pinning;
 *   - clipboard: kdeconnect.clipboard / kdeconnect.clipboard.connect, both
 *     ways, through the system clipboard (glyphex/clipboard.h);
 *   - files: kdeconnect.share.request with a payload, both ways (also text
 *     and links sent with "Share", which go onto the clipboard);
 *   - ping (shown as a notification).
 *
 * Protocol notes (KDE Connect's own sources are the reference):
 *   - every packet is one line of JSON: {"id":ms,"type":"...","body":{...}}\n;
 *   - whoever opened the TCP connection sends its identity in plain text and
 *     then acts as the TLS SERVER; the side that accepted reads that identity
 *     and is the TLS client. Both present their certificates;
 *   - version 8: after the handshake both send their identity again inside
 *     TLS (the plain one could be forged);
 *   - a payload is offered with "payloadSize" and "payloadTransferInfo":
 *     {"port": p}; the receiver connects to p and is the TLS client.
 *
 * Threads: one "kdec" task (UDP, accepting, announcing), one task per
 * connection (it alone uses that TLS context: packets for it are queued),
 * one task per file transfer. One lock protects the shared state.
 */
#include <glyphex/native.h>
#include <glyphex/clipboard.h>
#include <glyphex/notify.h>
#include <glyphex/books.h>
#include <glyphex/runtime.h>
#include "lua.h"
#include "lauxlib.h"

#include "mbedtls/ssl.h"
#include "mbedtls/entropy.h"
#include "mbedtls/ctr_drbg.h"
#include "mbedtls/x509_crt.h"
#include "mbedtls/x509_csr.h"
#include "mbedtls/pk.h"
#include "mbedtls/ecp.h"
#include "mbedtls/sha256.h"
#include "mbedtls/error.h"
#include "mbedtls/net_sockets.h"
#include "mbedtls/platform_time.h"
#include "psa/crypto.h"

#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define APP_ID      "org.glyphex.kdeconnect"
#define APP_NAME    "KDE Connect"
#define UDP_PORT    1716
#define TCP_MIN     1716
#define TCP_MAX     1764
#define PAYLOAD_MIN 1739
#define PAYLOAD_MAX 1764
#define PROTO       8
#define MAXP        12          /* devices we know of (seen or paired) */
#define MAXT        16          /* transfers shown */
#define MAX_LINE    (1536 * 1024)

/* ================================================================ platform */

#ifdef GLYPHEX_SIM
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <sys/time.h>
static pthread_mutex_t mtx = PTHREAD_MUTEX_INITIALIZER, rng_mtx = PTHREAD_MUTEX_INITIALIZER;
static void lock(void) { pthread_mutex_lock(&mtx); }
static void unlock(void) { pthread_mutex_unlock(&mtx); }
static void rng_lock(void) { pthread_mutex_lock(&rng_mtx); }
static void rng_unlock(void) { pthread_mutex_unlock(&rng_mtx); }
static uint32_t now_ms(void) { struct timeval tv; gettimeofday(&tv, NULL); return (uint32_t)(tv.tv_sec * 1000ull + tv.tv_usec / 1000); }
static uint64_t wall_ms(void) { struct timeval tv; gettimeofday(&tv, NULL); return tv.tv_sec * 1000ull + tv.tv_usec / 1000; }
static void sleep_ms(uint32_t ms) { usleep(ms * 1000); }
struct thr { void (*fn)(void *); void *arg; };
static void *thr_main(void *p) { struct thr t = *(struct thr *)p; free(p); t.fn(t.arg); return NULL; }
static int spawn(void (*fn)(void *), const char *name, uint32_t stack, void *arg)
{
    (void)name; (void)stack;
    struct thr *t = malloc(sizeof(*t));
    if (!t) return -1;
    t->fn = fn; t->arg = arg;
    pthread_t th;
    if (pthread_create(&th, NULL, thr_main, t)) { free(t); return -1; }
    pthread_detach(th);
    return 0;
}
static void klogf(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    fprintf(stderr, "[kdeconnect] ");
    vfprintf(stderr, fmt, ap);
    fputc('\n', stderr);
    va_end(ap);
}
static int sock_close(int fd) { return close(fd); }
static int sock_nonblock(int fd, bool on)
{
    int f = fcntl(fd, F_GETFL, 0);
    return fcntl(fd, F_SETFL, on ? (f | O_NONBLOCK) : (f & ~O_NONBLOCK));
}
static int mkdirs(const char *dir)
{
    char b[512];
    snprintf(b, sizeof(b), "%s", dir);
    for (char *p = b + 1; *p; p++) if (*p == '/') { *p = 0; mkdir(b, 0755); *p = '/'; }
    return mkdir(b, 0755);
}
static void keep_awake(void) {}
/* this computer's first IPv4 address that is not loopback */
static void local_ip(uint32_t *ip, uint32_t *mask)
{
    *ip = 0; *mask = 0;
    struct ifaddrs *ifa = NULL;
    if (getifaddrs(&ifa) < 0) return;
    for (struct ifaddrs *i = ifa; i; i = i->ifa_next) {
        if (!i->ifa_addr || i->ifa_addr->sa_family != AF_INET || (i->ifa_flags & IFF_LOOPBACK)) continue;
        *ip = ((struct sockaddr_in *)i->ifa_addr)->sin_addr.s_addr;
        *mask = i->ifa_netmask ? ((struct sockaddr_in *)i->ifa_netmask)->sin_addr.s_addr : 0;
        break;
    }
    freeifaddrs(ifa);
}
#else
#include <glyphex/klog.h>
#include <glyphex/kernel.h>
#include <glyphex/time.h>
#include <glyphex/soc.h>
#include <glyphex/vfs.h>
#include <glyphex/wifi.h>
#include <glyphex/paths.h>
#include "lwip/sockets.h"
#include "lwip/inet.h"
#include "FreeRTOS.h"
#include "task.h"
static kmutex_t mtx, rng_mtx;
static bool mtx_ready;
static void init_locks(void) { if (!mtx_ready) { kmutex_init(&mtx); kmutex_init(&rng_mtx); mtx_ready = true; } }
static void lock(void) { init_locks(); kmutex_lock(&mtx); }
static void unlock(void) { kmutex_unlock(&mtx); }
static void rng_lock(void) { init_locks(); kmutex_lock(&rng_mtx); }
static void rng_unlock(void) { kmutex_unlock(&rng_mtx); }
static uint32_t now_ms(void) { return uptime_ms(); }
static uint64_t wall_ms(void)
{
    return time_wallclock_valid() ? (uint64_t)time_wallclock() * 1000u + uptime_ms() % 1000u : 0;
}
static void sleep_ms(uint32_t ms) { vTaskDelay(pdMS_TO_TICKS(ms)); }
struct thr { void (*fn)(void *); void *arg; };
static void thr_main(void *p) { struct thr t = *(struct thr *)p; free(p); t.fn(t.arg); vTaskDelete(NULL); }
static int spawn(void (*fn)(void *), const char *name, uint32_t stack, void *arg)
{
    struct thr *t = malloc(sizeof(*t));
    if (!t) return -1;
    t->fn = fn; t->arg = arg;
    if (xTaskCreate(thr_main, name, stack / 4, t, tskIDLE_PRIORITY + 2, NULL) != pdPASS) { free(t); return -1; }
    return 0;
}
static void klogf(const char *fmt, ...)
{
    char b[256];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(b, sizeof(b), fmt, ap);
    va_end(ap);
    klog(KLOG_INFO, "kdeconnect", "%s", b);
}
static int sock_close(int fd) { return lwip_close(fd); }
static int sock_nonblock(int fd, bool on) { u32_t v = on; return lwip_ioctl(fd, FIONBIO, &v); }
static int mkdirs(const char *dir) { return vfs_mkdir_p(dir, 0755); }
static void keep_awake(void) { session_note_activity(); }
static void local_ip(uint32_t *ip, uint32_t *mask)
{
    struct wifi_status st;
    wifi_status(&st);
    *ip = st.ip;
    *mask = st.netmask;
}

/* entropy: timing jitter, as in the other apps (no TRNG driver yet) */
int mbedtls_hardware_poll(void *data, unsigned char *output, size_t len, size_t *olen)
{
    (void)data;
    static uint32_t mix = 0x7f4a7c15u;
    const struct soc_info *si = soc_info();
    for (size_t i = 0; i < len; i++) {
        uint8_t b = 0;
        for (int bit = 0; bit < 8; bit++) {
            uint64_t t0 = uptime_us();
            volatile uint32_t x = mix;
            for (int k = 0; k < 40 + (int)(mix & 31); k++) x = x * 1103515245u + 12345u + (uint32_t)k;
            uint32_t d = (uint32_t)(uptime_us() - t0) ^ (uint32_t)time_runtime_counter();
            b = (uint8_t)((b << 1) | ((d ^ (d >> 1) ^ (d >> 3)) & 1));
            mix = (mix << 5 | mix >> 27) ^ d ^ x;
        }
        output[i] = b ^ (uint8_t)(si->uid[i & 1] >> ((i & 3) * 8)) ^ (uint8_t)mix;
    }
    *olen = len;
    return 0;
}
mbedtls_ms_time_t mbedtls_ms_time(void) { return (mbedtls_ms_time_t)uptime_ms(); }
#endif

/* ================================================================ small helpers */

struct sb { char *p; size_t n, cap; bool oom; };

static void sb_add(struct sb *b, const char *s, size_t n)
{
    if (b->oom) return;
    if (b->n + n + 1 > b->cap) {
        size_t cap = b->cap ? b->cap : 256;
        while (cap < b->n + n + 1) cap *= 2;
        char *np = realloc(b->p, cap);
        if (!np) { b->oom = true; return; }
        b->p = np; b->cap = cap;
    }
    memcpy(b->p + b->n, s, n);
    b->n += n;
    b->p[b->n] = 0;
}
static void sb_puts(struct sb *b, const char *s) { sb_add(b, s, strlen(s)); }
static void sb_printf(struct sb *b, const char *fmt, ...)
{
    char t[256];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(t, sizeof(t), fmt, ap);
    va_end(ap);
    if (n > 0) sb_add(b, t, (size_t)n < sizeof(t) ? (size_t)n : sizeof(t) - 1);
}
/* a JSON string, quotes included */
static void sb_jstr(struct sb *b, const char *s, size_t n)
{
    sb_add(b, "\"", 1);
    size_t run = 0;
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)s[i];
        const char *esc = NULL;
        char u[8];
        if (c == '"') esc = "\\\"";
        else if (c == '\\') esc = "\\\\";
        else if (c == '\n') esc = "\\n";
        else if (c == '\r') esc = "\\r";
        else if (c == '\t') esc = "\\t";
        else if (c < 0x20) { snprintf(u, sizeof(u), "\\u%04x", c); esc = u; }
        if (esc) {
            if (i > run) sb_add(b, s + run, i - run);
            sb_puts(b, esc);
            run = i + 1;
        }
    }
    if (n > run) sb_add(b, s + run, n - run);
    sb_add(b, "\"", 1);
}

static void hex(const uint8_t *d, size_t n, char *out)
{
    static const char h[] = "0123456789abcdef";
    for (size_t i = 0; i < n; i++) { out[2 * i] = h[d[i] >> 4]; out[2 * i + 1] = h[d[i] & 15]; }
    out[2 * n] = 0;
}
static bool unhex(const char *s, uint8_t *out, size_t n)
{
    for (size_t i = 0; i < n; i++) {
        int v = 0;
        for (int k = 0; k < 2; k++) {
            char c = s[2 * i + k];
            int d = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
            if (d < 0) return false;
            v = v * 16 + d;
        }
        out[i] = (uint8_t)v;
    }
    return true;
}

static char *read_file(const char *path, size_t *len, size_t max)
{
    int fd = open(path, O_RDONLY);
    if (fd < 0) return NULL;
    size_t cap = 4096, n = 0;
    char *b = malloc(cap + 1);
    ssize_t r;
    while (b && (r = read(fd, b + n, cap - n)) > 0) {
        n += (size_t)r;
        if (n > max) { free(b); b = NULL; break; }
        if (n == cap) { char *nb = realloc(b, cap * 2 + 1); if (!nb) { free(b); b = NULL; break; } b = nb; cap *= 2; }
    }
    close(fd);
    if (!b) return NULL;
    b[n] = 0;
    if (len) *len = n;
    return b;
}

static int write_file(const char *path, const void *d, size_t n)
{
    char tmp[600];
    snprintf(tmp, sizeof(tmp), "%s.tmp", path);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) return -1;
    bool ok = write(fd, d, n) == (ssize_t)n;
    close(fd);
    if (!ok) { unlink(tmp); return -1; }
    unlink(path);
    return rename(tmp, path);
}

/* ================================================================ JSON (just enough) */

enum { J_NULL, J_BOOL, J_NUM, J_STR, J_ARR, J_OBJ };
struct jv {
    int type;
    bool b;
    double num;
    char *s;            /* J_STR (NUL-terminated, may contain NUL: see slen) */
    size_t slen;
    char *key;          /* member name inside an object */
    struct jv *child, *next;
};

struct jp { const char *s, *e; int depth; };

static void jfree(struct jv *v)
{
    while (v) {
        struct jv *n = v->next;
        jfree(v->child);
        free(v->s);
        free(v->key);
        free(v);
        v = n;
    }
}

static void jws(struct jp *p) { while (p->s < p->e && (*p->s == ' ' || *p->s == '\t' || *p->s == '\n' || *p->s == '\r')) p->s++; }

static void put_utf8(struct sb *b, unsigned cp)
{
    char u[4];
    size_t n;
    if (cp < 0x80) { u[0] = (char)cp; n = 1; }
    else if (cp < 0x800) { u[0] = (char)(0xC0 | cp >> 6); u[1] = (char)(0x80 | (cp & 63)); n = 2; }
    else if (cp < 0x10000) { u[0] = (char)(0xE0 | cp >> 12); u[1] = (char)(0x80 | ((cp >> 6) & 63)); u[2] = (char)(0x80 | (cp & 63)); n = 3; }
    else { u[0] = (char)(0xF0 | cp >> 18); u[1] = (char)(0x80 | ((cp >> 12) & 63)); u[2] = (char)(0x80 | ((cp >> 6) & 63)); u[3] = (char)(0x80 | (cp & 63)); n = 4; }
    sb_add(b, u, n);
}

static int hex4(const char *s, const char *e)
{
    if (e - s < 4) return -1;
    int v = 0;
    for (int i = 0; i < 4; i++) {
        char c = s[i];
        int d = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
        if (d < 0) return -1;
        v = v * 16 + d;
    }
    return v;
}

static bool jstring(struct jp *p, struct sb *out)
{
    if (p->s >= p->e || *p->s != '"') return false;
    p->s++;
    while (p->s < p->e && *p->s != '"') {
        const char *run = p->s;
        while (p->s < p->e && *p->s != '"' && *p->s != '\\') p->s++;
        if (p->s > run) sb_add(out, run, (size_t)(p->s - run));
        if (p->s < p->e && *p->s == '\\') {
            p->s++;
            if (p->s >= p->e) return false;
            char c = *p->s++;
            switch (c) {
            case 'n': sb_add(out, "\n", 1); break;
            case 'r': sb_add(out, "\r", 1); break;
            case 't': sb_add(out, "\t", 1); break;
            case 'b': sb_add(out, "\b", 1); break;
            case 'f': sb_add(out, "\f", 1); break;
            case 'u': {
                int cp = hex4(p->s, p->e);
                if (cp < 0) return false;
                p->s += 4;
                if (cp >= 0xD800 && cp < 0xDC00 && p->e - p->s >= 6 && p->s[0] == '\\' && p->s[1] == 'u') {
                    int lo = hex4(p->s + 2, p->e);
                    if (lo >= 0xDC00 && lo < 0xE000) { cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00); p->s += 6; }
                }
                put_utf8(out, (unsigned)cp);
                break;
            }
            default: sb_add(out, &c, 1); break;
            }
        }
    }
    if (p->s >= p->e) return false;
    p->s++;
    return !out->oom;
}

static struct jv *jvalue(struct jp *p)
{
    jws(p);
    if (p->s >= p->e || ++p->depth > 32) return NULL;
    struct jv *v = calloc(1, sizeof(*v));
    if (!v) return NULL;
    char c = *p->s;
    if (c == '{' || c == '[') {
        bool obj = c == '{';
        v->type = obj ? J_OBJ : J_ARR;
        p->s++;
        struct jv **tail = &v->child;
        jws(p);
        if (p->s < p->e && *p->s == (obj ? '}' : ']')) { p->s++; p->depth--; return v; }
        for (;;) {
            char *key = NULL;
            if (obj) {
                jws(p);
                struct sb k = { 0 };
                if (!jstring(p, &k)) { free(k.p); jfree(v); return NULL; }
                key = k.p ? k.p : strdup("");
                jws(p);
                if (p->s >= p->e || *p->s != ':') { free(key); jfree(v); return NULL; }
                p->s++;
            }
            struct jv *m = jvalue(p);
            if (!m) { free(key); jfree(v); return NULL; }
            m->key = key;
            *tail = m;
            tail = &m->next;
            jws(p);
            if (p->s < p->e && *p->s == ',') { p->s++; continue; }
            if (p->s < p->e && *p->s == (obj ? '}' : ']')) { p->s++; break; }
            jfree(v);
            return NULL;
        }
    } else if (c == '"') {
        struct sb s = { 0 };
        if (!jstring(p, &s)) { free(s.p); free(v); return NULL; }
        v->type = J_STR;
        v->s = s.p ? s.p : strdup("");
        v->slen = s.n;
    } else if (c == 't' && p->e - p->s >= 4 && !memcmp(p->s, "true", 4)) { v->type = J_BOOL; v->b = true; p->s += 4; }
    else if (c == 'f' && p->e - p->s >= 5 && !memcmp(p->s, "false", 5)) { v->type = J_BOOL; p->s += 5; }
    else if (c == 'n' && p->e - p->s >= 4 && !memcmp(p->s, "null", 4)) { v->type = J_NULL; p->s += 4; }
    else {
        char num[40];
        size_t k = 0;
        while (p->s < p->e && k < sizeof(num) - 1 && strchr("+-0123456789.eE", *p->s)) num[k++] = *p->s++;
        if (!k) { free(v); return NULL; }
        num[k] = 0;
        v->type = J_NUM;
        v->num = strtod(num, NULL);
    }
    p->depth--;
    return v;
}

static struct jv *jparse(const char *s, size_t n)
{
    struct jp p = { s, s + n, 0 };
    return jvalue(&p);
}
static struct jv *jget(const struct jv *o, const char *key)
{
    if (!o || o->type != J_OBJ) return NULL;
    for (struct jv *m = o->child; m; m = m->next) if (m->key && !strcmp(m->key, key)) return m;
    return NULL;
}
static const char *jstr(const struct jv *o, const char *key)
{
    const struct jv *v = jget(o, key);
    return v && v->type == J_STR ? v->s : NULL;
}
static double jnum(const struct jv *o, const char *key, double def)
{
    const struct jv *v = jget(o, key);
    if (v && v->type == J_NUM) return v->num;
    if (v && v->type == J_STR && v->s[0]) return strtod(v->s, NULL);    /* some send numbers as strings */
    return def;
}
static bool jhas(const struct jv *arr, const char *s)
{
    if (!arr || arr->type != J_ARR) return false;
    for (struct jv *m = arr->child; m; m = m->next) if (m->type == J_STR && !strcmp(m->s, s)) return true;
    return false;
}

/* ================================================================ state */

enum pair_state { PAIR_NONE, PAIR_OUTGOING, PAIR_INCOMING };

struct conn;

struct outpkt { struct outpkt *next; char *data; size_t len; };

struct peer {
    bool used;
    char id[40], name[64], type[16];
    int proto;
    uint32_t ip;             /* network order */
    uint16_t port;           /* its TCP port (identity) */
    bool trusted;
    uint8_t sha[32];         /* pinned certificate (SHA-256 of the DER) */
    bool connected, connecting;
    struct conn *c;          /* the live connection */
    int pair;
    uint32_t pair_since;
    uint32_t last_seen;
    bool caps_clip, caps_share, caps_ping;
    struct outpkt *outq, **outq_tail;
    uint32_t clip_seq;       /* the clipboard change it already has */
    bool clip_sent_once;
};

struct transfer {
    int id;
    bool used, incoming;
    char peer[64], name[128], path[400], state[16], error[96];
    uint64_t size, done;
    uint32_t started, finished;
};

static struct {
    bool started;
    char dir[300], id[40], name[64];
    int udp, listen;
    uint16_t port;
    char error[160];
    uint32_t announce_at, last_ip;
    uint32_t extra[4];       /* addresses to announce to as well (no broadcast in some networks, tests) */
    int nextra;
    bool auto_accept;        /* tests only: accept every pairing request */
    struct peer peers[MAXP];
    struct transfer xfers[MAXT];
    int next_xfer;
    uint32_t event_at;
} K;

/* TLS */
static mbedtls_entropy_context entropy;
static mbedtls_ctr_drbg_context drbg;
static mbedtls_pk_context own_key;
static mbedtls_x509_crt own_crt;
static mbedtls_ssl_config srv_conf, cli_conf;
static bool tls_ok;

static void tell_app(const char *what)
{
    struct gx_event ev = { .type = GXE_ASYNC, .id = 0 };
#ifndef GLYPHEX_SIM
    ev.time = now_ms();
#endif
    snprintf(ev.key, sizeof(ev.key), "kdeconnect:%s", what);
    session_broadcast(&ev);
}

static struct peer *find_peer(const char *id)
{
    for (int i = 0; i < MAXP; i++) if (K.peers[i].used && !strcmp(K.peers[i].id, id)) return &K.peers[i];
    return NULL;
}

static struct peer *new_peer(const char *id)
{
    struct peer *p = find_peer(id);
    if (p) return p;
    int oldest = -1;
    for (int i = 0; i < MAXP; i++) {
        if (!K.peers[i].used) { oldest = i; break; }
        struct peer *q = &K.peers[i];
        if (q->trusted || q->connected || q->connecting) continue;
        if (oldest < 0 || (int32_t)(q->last_seen - K.peers[oldest].last_seen) < 0) oldest = i;
    }
    if (oldest < 0) return NULL;
    p = &K.peers[oldest];
    memset(p, 0, sizeof(*p));
    p->used = true;
    snprintf(p->id, sizeof(p->id), "%s", id);
    p->outq_tail = &p->outq;
    return p;
}

/* Device ids: KDE Connect 8 accepts [A-Za-z0-9_] with 32-38 characters. */
static bool valid_id(const char *s)
{
    size_t n = strlen(s);
    if (n < 32 || n > 38) return false;
    for (; *s; s++) if (!((*s >= '0' && *s <= '9') || (*s >= 'a' && *s <= 'z') || (*s >= 'A' && *s <= 'Z') || *s == '_')) return false;
    return true;
}

/* Names: what KDE Connect accepts (it drops other characters), at most 32. */
static void clean_name(const char *in, char *out, size_t n)
{
    size_t k = 0;
    for (const unsigned char *s = (const unsigned char *)in; *s && k + 1 < n && k < 32; s++) {
        if (strchr("\"',;:.!?()[]<>", *s) || *s < 0x20) continue;
        out[k++] = (char)*s;
    }
    while (k && out[k - 1] == ' ') k--;
    out[k] = 0;
    if (!k) snprintf(out, n, "Kobo Clara HD");
}

/* ---------------------------------------------------------------- trusted devices file */

static void trusted_path(char *b, size_t n) { snprintf(b, n, "%s/trusted.tsv", K.dir); }

static void save_trusted(void)      /* lock held */
{
    struct sb b = { 0 };
    sb_puts(&b, "# KDE Connect devices paired with this reader: id, name, type, certificate SHA-256\n");
    for (int i = 0; i < MAXP; i++) {
        struct peer *p = &K.peers[i];
        if (!p->used || !p->trusted) continue;
        char h[65];
        hex(p->sha, 32, h);
        sb_printf(&b, "%s\t%s\t%s\t%s\n", p->id, p->name, p->type, h);
    }
    char path[340];
    trusted_path(path, sizeof(path));
    if (b.p && write_file(path, b.p, b.n) < 0) klogf("cannot save %s", path);
    free(b.p);
}

static void load_trusted(void)
{
    char path[340];
    trusted_path(path, sizeof(path));
    size_t n;
    char *d = read_file(path, &n, 64 * 1024);
    if (!d) return;
    for (char *line = d; line && *line;) {
        char *nl = strchr(line, '\n');
        if (nl) *nl = 0;
        if (*line != '#') {
            char *f[4] = { line, NULL, NULL, NULL };
            for (int i = 1; i < 4 && f[i - 1]; i++) { char *t = strchr(f[i - 1], '\t'); if (t) { *t = 0; f[i] = t + 1; } }
            if (f[3] && strlen(f[3]) >= 64) {
                struct peer *p = new_peer(f[0]);
                if (p) {
                    snprintf(p->name, sizeof(p->name), "%s", f[1]);
                    snprintf(p->type, sizeof(p->type), "%s", f[2]);
                    p->trusted = unhex(f[3], p->sha, 32);
                }
            }
        }
        line = nl ? nl + 1 : NULL;
    }
    free(d);
}

/* ---------------------------------------------------------------- identity, keys */

static int drbg_locked(void *ctx, unsigned char *out, size_t n)
{
    rng_lock();
    int r = mbedtls_ctr_drbg_random(ctx, out, n);
    rng_unlock();
    return r;
}

/* KDE Connect checks certificates itself: we pin them after pairing. */
static int verify_any(void *ctx, mbedtls_x509_crt *crt, int depth, uint32_t *flags)
{
    (void)ctx; (void)crt; (void)depth;
    *flags = 0;
    return 0;
}

static bool make_identity(char *err, size_t errlen)
{
    char path[340];
    mbedtls_entropy_init(&entropy);
    mbedtls_ctr_drbg_init(&drbg);
    mbedtls_pk_init(&own_key);
    mbedtls_x509_crt_init(&own_crt);
    psa_crypto_init();
    static const char pers[] = "glyphex-kdeconnect";
    if (mbedtls_ctr_drbg_seed(&drbg, mbedtls_entropy_func, &entropy, (const unsigned char *)pers, sizeof(pers))) {
        snprintf(err, errlen, "random generator failed");
        return false;
    }
    /* device id */
    snprintf(path, sizeof(path), "%s/device_id", K.dir);
    size_t n;
    char *d = read_file(path, &n, 128);
    if (d) {
        while (n && (d[n - 1] == '\n' || d[n - 1] == ' ')) d[--n] = 0;
        snprintf(K.id, sizeof(K.id), "%s", d);
        free(d);
    }
    if (!valid_id(K.id)) {
        uint8_t r[16];
        mbedtls_ctr_drbg_random(&drbg, r, sizeof(r));
        hex(r, 16, K.id);
        write_file(path, K.id, strlen(K.id));
        klogf("new device id %s", K.id);
    }
    /* key + certificate */
    char kpath[340], cpath[340];
    snprintf(kpath, sizeof(kpath), "%s/private_key.pem", K.dir);
    snprintf(cpath, sizeof(cpath), "%s/certificate.pem", K.dir);
    char *kp = read_file(kpath, &n, 16384);
    size_t cn = 0;
    char *cp = read_file(cpath, &cn, 16384);
    bool ok = kp && cp &&
              mbedtls_pk_parse_key(&own_key, (unsigned char *)kp, n + 1, NULL, 0, mbedtls_ctr_drbg_random, &drbg) == 0 &&
              mbedtls_x509_crt_parse(&own_crt, (unsigned char *)cp, cn + 1) == 0;
    free(kp);
    free(cp);
    if (ok) {
        /* the certificate must name this device id (KDE Connect checks it) */
        char subj[200];
        mbedtls_x509_dn_gets(subj, sizeof(subj), &own_crt.subject);
        if (!strstr(subj, K.id)) { klogf("certificate is for another id (%s): making a new one", subj); ok = false; }
    }
    if (!ok) {
        mbedtls_pk_free(&own_key);
        mbedtls_x509_crt_free(&own_crt);
        mbedtls_pk_init(&own_key);
        mbedtls_x509_crt_init(&own_crt);
        uint32_t t0 = now_ms();
        unsigned char *buf = malloc(8192);
        if (!buf) { snprintf(err, errlen, "out of memory"); return false; }
        int r = mbedtls_pk_setup(&own_key, mbedtls_pk_info_from_type(MBEDTLS_PK_ECKEY));
        if (!r) r = mbedtls_ecp_gen_key(MBEDTLS_ECP_DP_SECP256R1, mbedtls_pk_ec(own_key), mbedtls_ctr_drbg_random, &drbg);
        if (!r) r = mbedtls_pk_write_key_pem(&own_key, buf, 8192);
        if (!r) r = write_file(kpath, buf, strlen((char *)buf)) < 0 ? -1 : 0;
        if (!r) {
            mbedtls_x509write_cert w;
            mbedtls_x509write_crt_init(&w);
            char dn[120];
            snprintf(dn, sizeof(dn), "CN=%s,O=KDE,OU=KDE Connect", K.id);
            unsigned char serial[8];
            mbedtls_ctr_drbg_random(&drbg, serial, sizeof(serial));
            serial[0] &= 0x7f;
            serial[0] |= 0x01;
            mbedtls_x509write_crt_set_version(&w, MBEDTLS_X509_CRT_VERSION_3);
            mbedtls_x509write_crt_set_md_alg(&w, MBEDTLS_MD_SHA256);
            mbedtls_x509write_crt_set_subject_key(&w, &own_key);
            mbedtls_x509write_crt_set_issuer_key(&w, &own_key);
            r = mbedtls_x509write_crt_set_subject_name(&w, dn);
            if (!r) r = mbedtls_x509write_crt_set_issuer_name(&w, dn);
            if (!r) r = mbedtls_x509write_crt_set_serial_raw(&w, serial, sizeof(serial));
            /* valid from a year before 2025 for ten years: the reader's clock may not be set yet */
            if (!r) r = mbedtls_x509write_crt_set_validity(&w, "20240101000000", "20350101000000");
            if (!r) r = mbedtls_x509write_crt_pem(&w, buf, 8192, mbedtls_ctr_drbg_random, &drbg);
            mbedtls_x509write_crt_free(&w);
            if (!r) r = write_file(cpath, buf, strlen((char *)buf)) < 0 ? -1 : 0;
            if (!r) r = mbedtls_x509_crt_parse(&own_crt, buf, strlen((char *)buf) + 1);
        }
        free(buf);
        if (r) {
            char e[96];
            mbedtls_strerror(r, e, sizeof(e));
            snprintf(err, errlen, "cannot make the certificate: %s", e);
            return false;
        }
        klogf("new key and certificate (EC P-256) in %lu ms", (unsigned long)(now_ms() - t0));
    }
    /* TLS: KDE Connect wants TLS 1.2 or newer; mbedTLS's server side does 1.2 */
    for (int s = 0; s < 2; s++) {
        mbedtls_ssl_config *c = s ? &srv_conf : &cli_conf;
        mbedtls_ssl_config_init(c);
        if (mbedtls_ssl_config_defaults(c, s ? MBEDTLS_SSL_IS_SERVER : MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM,
                                        MBEDTLS_SSL_PRESET_DEFAULT)) {
            snprintf(err, errlen, "TLS setup failed");
            return false;
        }
        mbedtls_ssl_conf_min_tls_version(c, MBEDTLS_SSL_VERSION_TLS1_2);
        mbedtls_ssl_conf_max_tls_version(c, MBEDTLS_SSL_VERSION_TLS1_2);
        mbedtls_ssl_conf_rng(c, drbg_locked, &drbg);
        mbedtls_ssl_conf_authmode(c, MBEDTLS_SSL_VERIFY_OPTIONAL);
        mbedtls_ssl_conf_verify(c, verify_any, NULL);
        mbedtls_ssl_conf_ca_chain(c, &own_crt, NULL);
        if (mbedtls_ssl_conf_own_cert(c, &own_crt, &own_key)) {
            snprintf(err, errlen, "TLS certificate not usable");
            return false;
        }
    }
    tls_ok = true;
    return true;
}

static void identity_json(struct sb *b, bool with_port)
{
    static const char *const caps[] = { "kdeconnect.clipboard", "kdeconnect.clipboard.connect", "kdeconnect.share.request",
                                        "kdeconnect.ping" };
    sb_printf(b, "{\"id\":%llu,\"type\":\"kdeconnect.identity\",\"body\":{\"deviceId\":\"%s\",\"deviceName\":",
              (unsigned long long)(wall_ms() ? wall_ms() : now_ms()), K.id);
    sb_jstr(b, K.name, strlen(K.name));
    sb_printf(b, ",\"deviceType\":\"tablet\",\"protocolVersion\":%d", PROTO);
    for (int k = 0; k < 2; k++) {
        sb_puts(b, k ? ",\"outgoingCapabilities\":[" : ",\"incomingCapabilities\":[");
        for (size_t i = 0; i < sizeof(caps) / sizeof(caps[0]); i++) sb_printf(b, "%s\"%s\"", i ? "," : "", caps[i]);
        sb_puts(b, "]");
    }
    if (with_port) sb_printf(b, ",\"tcpPort\":%u", (unsigned)K.port);
    sb_puts(b, "}}\n");
}

/* Take what an identity says about a device (lock held). */
static void learn_identity(struct peer *p, const struct jv *body, uint32_t ip)
{
    const char *nm = jstr(body, "deviceName"), *ty = jstr(body, "deviceType");
    if (nm && *nm) clean_name(nm, p->name, sizeof(p->name));
    if (ty) snprintf(p->type, sizeof(p->type), "%s", ty);
    p->proto = (int)jnum(body, "protocolVersion", 7);
    double port = jnum(body, "tcpPort", 0);
    if (port >= 1 && port <= 65535) p->port = (uint16_t)port;
    if (ip) p->ip = ip;
    const struct jv *in = jget(body, "incomingCapabilities");
    if (in) {
        p->caps_clip = jhas(in, "kdeconnect.clipboard");
        p->caps_share = jhas(in, "kdeconnect.share.request");
        p->caps_ping = jhas(in, "kdeconnect.ping");
    } else {
        p->caps_clip = p->caps_share = p->caps_ping = true;   /* old versions list nothing: assume */
    }
    p->last_seen = now_ms();
}

/* ================================================================ connections */

struct conn {
    int fd;
    bool outgoing;           /* we opened the TCP connection (=> TLS server) */
    uint32_t ip;
    uint16_t port;
    char peer_id[40];
    mbedtls_ssl_context ssl;
    bool ssl_init;
    uint32_t timeout_ms;
    char *line;
    size_t line_n, line_cap;
};

static int wait_fd(int fd, bool wr, uint32_t ms)
{
    fd_set s;
    FD_ZERO(&s);
    FD_SET(fd, &s);
    struct timeval tv = { .tv_sec = ms / 1000, .tv_usec = (ms % 1000) * 1000 };
    return select(fd + 1, wr ? NULL : &s, wr ? &s : NULL, NULL, &tv);
}

static int bio_send(void *ctx, const unsigned char *b, size_t n)
{
    struct conn *c = ctx;
    if (wait_fd(c->fd, true, c->timeout_ms) <= 0) return MBEDTLS_ERR_NET_SEND_FAILED;
    int r = (int)send(c->fd, b, n, 0);
    if (r < 0) return (errno == EAGAIN || errno == EWOULDBLOCK) ? MBEDTLS_ERR_SSL_WANT_WRITE : MBEDTLS_ERR_NET_SEND_FAILED;
    return r;
}

static int bio_recv(void *ctx, unsigned char *b, size_t n)
{
    struct conn *c = ctx;
    int w = wait_fd(c->fd, false, c->timeout_ms);
    if (w == 0) return MBEDTLS_ERR_SSL_TIMEOUT;
    if (w < 0) return MBEDTLS_ERR_NET_RECV_FAILED;
    int r = (int)recv(c->fd, b, n, 0);
    if (r < 0) return (errno == EAGAIN || errno == EWOULDBLOCK) ? MBEDTLS_ERR_SSL_WANT_READ : MBEDTLS_ERR_NET_RECV_FAILED;
    if (r == 0) return MBEDTLS_ERR_NET_CONN_RESET;
    return r;
}

static void conn_free(struct conn *c)
{
    if (!c) return;
    if (c->ssl_init) { mbedtls_ssl_close_notify(&c->ssl); mbedtls_ssl_free(&c->ssl); }
    if (c->fd >= 0) sock_close(c->fd);
    free(c->line);
    free(c);
}

static int tcp_connect(uint32_t ip, uint16_t port, uint32_t timeout_ms)
{
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    sock_nonblock(fd, true);
    struct sockaddr_in a;
    memset(&a, 0, sizeof(a));
    a.sin_family = AF_INET;
    a.sin_port = htons(port);
    a.sin_addr.s_addr = ip;
    int r = connect(fd, (struct sockaddr *)&a, sizeof(a));
    if (r < 0 && errno != EINPROGRESS && errno != EWOULDBLOCK && errno != EAGAIN) { sock_close(fd); return -1; }
    int e = 0;
    socklen_t l = sizeof(e);
    if (wait_fd(fd, true, timeout_ms) <= 0 || getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &l) < 0 || e) { sock_close(fd); return -1; }
    sock_nonblock(fd, false);
    return fd;
}

static void tune_socket(int fd)
{
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &one, sizeof(one));
#if defined(TCP_KEEPIDLE) && defined(TCP_KEEPINTVL) && defined(TCP_KEEPCNT)
    int idle = 30, intvl = 10, cnt = 3;
    setsockopt(fd, IPPROTO_TCP, TCP_KEEPIDLE, &idle, sizeof(idle));
    setsockopt(fd, IPPROTO_TCP, TCP_KEEPINTVL, &intvl, sizeof(intvl));
    setsockopt(fd, IPPROTO_TCP, TCP_KEEPCNT, &cnt, sizeof(cnt));
#endif
}

/* Plain text before TLS: one line (the identity), read byte by byte so
 * nothing of the TLS handshake after it is consumed. */
static char *read_plain_line(int fd, uint32_t timeout_ms)
{
    struct sb b = { 0 };
    uint32_t t0 = now_ms();
    for (;;) {
        if (now_ms() - t0 > timeout_ms || b.n > 64 * 1024 || b.oom) { free(b.p); return NULL; }
        if (wait_fd(fd, false, 1000) <= 0) continue;
        char ch;
        int r = (int)recv(fd, &ch, 1, 0);
        if (r <= 0) { free(b.p); return NULL; }
        if (ch == '\n') return b.p ? b.p : strdup("");
        sb_add(&b, &ch, 1);
    }
}

static int send_all_plain(int fd, const char *d, size_t n)
{
    while (n) {
        if (wait_fd(fd, true, 10000) <= 0) return -1;
        int r = (int)send(fd, d, n, 0);
        if (r <= 0) return -1;
        d += r; n -= (size_t)r;
    }
    return 0;
}

static int tls_write(struct conn *c, const char *d, size_t n)
{
    while (n) {
        int r = mbedtls_ssl_write(&c->ssl, (const unsigned char *)d, n);
        if (r == MBEDTLS_ERR_SSL_WANT_WRITE || r == MBEDTLS_ERR_SSL_WANT_READ) continue;
        if (r <= 0) return -1;
        d += r; n -= (size_t)r;
    }
    return 0;
}

/* Read one packet line inside TLS. 1 = line in c->line, 0 = nothing within
 * wait_ms, -1 = connection gone. */
static int tls_read_line(struct conn *c, uint32_t wait_ms)
{
    for (;;) {
        char *nl = c->line_n ? memchr(c->line, '\n', c->line_n) : NULL;
        if (nl) return 1;
        if (!mbedtls_ssl_get_bytes_avail(&c->ssl)) {
            int w = wait_fd(c->fd, false, wait_ms);
            if (w == 0) return 0;
            if (w < 0) return -1;
        }
        if (c->line_cap - c->line_n < 4096) {
            if (c->line_cap >= MAX_LINE) return -1;               /* a packet that never ends */
            size_t cap = c->line_cap ? c->line_cap * 2 : 8192;
            char *np = realloc(c->line, cap);
            if (!np) return -1;
            c->line = np;
            c->line_cap = cap;
        }
        int r = mbedtls_ssl_read(&c->ssl, (unsigned char *)c->line + c->line_n, c->line_cap - c->line_n - 1);
        if (r == MBEDTLS_ERR_SSL_WANT_READ || r == MBEDTLS_ERR_SSL_WANT_WRITE) continue;
        if (r == MBEDTLS_ERR_SSL_TIMEOUT) return 0;
        if (r <= 0) return -1;
        c->line_n += (size_t)r;
    }
}

/* Take the first line out of c->line (caller frees). */
static char *take_line(struct conn *c, size_t *len)
{
    char *nl = memchr(c->line, '\n', c->line_n);
    size_t n = (size_t)(nl - c->line);
    char *out = malloc(n + 1);
    if (!out) return NULL;
    memcpy(out, c->line, n);
    out[n] = 0;
    memmove(c->line, nl + 1, c->line_n - n - 1);
    c->line_n -= n + 1;
    *len = n;
    return out;
}

/* Queue a packet for a device (lock held). Takes ownership of data. */
static void queue_locked(struct peer *p, char *data, size_t len)
{
    struct outpkt *o = malloc(sizeof(*o));
    if (!o) { free(data); return; }
    o->next = NULL;
    o->data = data;
    o->len = len;
    if (!p->outq_tail) p->outq_tail = &p->outq;
    *p->outq_tail = o;
    p->outq_tail = &o->next;
}

static void queue_packet(struct peer *p, const char *type, const char *body_json)
{
    struct sb b = { 0 };
    sb_printf(&b, "{\"id\":%llu,\"type\":\"%s\",\"body\":%s}\n", (unsigned long long)(wall_ms() ? wall_ms() : now_ms()), type,
              body_json);
    if (b.oom || !b.p) { free(b.p); return; }
    queue_locked(p, b.p, b.n);
}

static void drop_queue(struct peer *p)
{
    while (p->outq) { struct outpkt *o = p->outq; p->outq = o->next; free(o->data); free(o); }
    p->outq_tail = &p->outq;
}

/* ---------------------------------------------------------------- payloads (files) */

static const char *const BOOK_EXT[] = { "epub", "kepub", "pdf", "mobi", "azw", "azw3", "fb2", "cbz", "cbr", "txt", NULL };

static bool is_book(const char *name)
{
    const char *dot = strrchr(name, '.');
    if (!dot) return false;
    for (int i = 0; BOOK_EXT[i]; i++) if (!strcasecmp(dot + 1, BOOK_EXT[i])) return true;
    return false;
}

static void safe_filename(const char *in, char *out, size_t n)
{
    const char *base = strrchr(in, '/');
    base = base ? base + 1 : in;
    const char *b2 = strrchr(base, '\\');
    if (b2) base = b2 + 1;
    size_t k = 0;
    for (const char *s = base; *s && k + 1 < n; s++) {
        unsigned char c = (unsigned char)*s;
        if (c < 0x20 || c == '/' || c == '\\' || c == ':' || c == '*' || c == '?' || c == '"' || c == '<' || c == '>' || c == '|') c = '_';
        out[k++] = (char)c;
    }
    out[k] = 0;
    if (!k || !strcmp(out, ".") || !strcmp(out, "..")) snprintf(out, n, "file");
    if (out[0] == '.') out[0] = '_';
}

static struct transfer *new_transfer(bool incoming, const char *peer, const char *name, uint64_t size)
{
    int slot = -1;
    for (int i = 0; i < MAXT; i++) if (!K.xfers[i].used) { slot = i; break; }
    if (slot < 0) {                                       /* reuse the oldest finished one */
        for (int i = 0; i < MAXT; i++)
            if (strcmp(K.xfers[i].state, "running") && (slot < 0 || K.xfers[i].id < K.xfers[slot].id)) slot = i;
    }
    if (slot < 0) return NULL;
    struct transfer *t = &K.xfers[slot];
    memset(t, 0, sizeof(*t));
    t->used = true;
    t->id = ++K.next_xfer;
    t->incoming = incoming;
    snprintf(t->peer, sizeof(t->peer), "%s", peer);
    snprintf(t->name, sizeof(t->name), "%s", name);
    snprintf(t->state, sizeof(t->state), "running");
    t->size = size;
    t->started = now_ms();
    return t;
}

static struct transfer *xfer_by_id(int id)
{
    for (int i = 0; i < MAXT; i++) if (K.xfers[i].used && K.xfers[i].id == id) return &K.xfers[i];
    return NULL;
}

static void xfer_end(int id, bool ok, const char *err)
{
    lock();
    struct transfer *t = xfer_by_id(id);
    if (t) {
        snprintf(t->state, sizeof(t->state), ok ? "done" : "failed");
        if (err) snprintf(t->error, sizeof(t->error), "%s", err);
        t->finished = now_ms();
    }
    unlock();
    tell_app("transfer");
}

static void xfer_progress(int id, uint64_t done)
{
    bool tell = false;
    lock();
    struct transfer *t = xfer_by_id(id);
    if (t) t->done = done;
    if (now_ms() - K.event_at > 1000) { K.event_at = now_ms(); tell = true; }
    unlock();
    if (tell) tell_app("progress");
}

/* the certificate the device showed: SHA-256 of its DER and its CN */
static bool peer_cert(mbedtls_ssl_context *ssl, uint8_t sha[32], char *cn, size_t cnlen)
{
    const mbedtls_x509_crt *pc = mbedtls_ssl_get_peer_cert(ssl);
    if (!pc) return false;
    mbedtls_sha256(pc->raw.p, pc->raw.len, sha, 0);
    if (cn) {
        char dn[256];
        cn[0] = 0;
        if (mbedtls_x509_dn_gets(dn, sizeof(dn), &pc->subject) > 0) {
            const char *s = strstr(dn, "CN=");
            if (s) {
                s += 3;
                size_t k = 0;
                while (s[k] && s[k] != ',' && k + 1 < cnlen) { cn[k] = s[k]; k++; }
                cn[k] = 0;
            }
        }
    }
    return true;
}

struct dl_job { int xfer; uint32_t ip; uint16_t port; uint64_t size; char peer_id[40], peer_name[64], path[400], shown[128]; };

static void download_task(void *arg)
{
    struct dl_job *j = arg;
    char err[96] = "";
    bool ok = false;
    struct conn *c = calloc(1, sizeof(*c));
    char part[420];
    snprintf(part, sizeof(part), "%s.part", j->path);
    int out = -1;
    if (!c) { snprintf(err, sizeof(err), "out of memory"); goto done; }
    c->fd = tcp_connect(j->ip, j->port, 10000);
    c->timeout_ms = 30000;
    if (c->fd < 0) { snprintf(err, sizeof(err), "the computer did not answer"); goto done; }
    tune_socket(c->fd);
    mbedtls_ssl_init(&c->ssl);
    c->ssl_init = true;
    mbedtls_ssl_setup(&c->ssl, &cli_conf);
    mbedtls_ssl_set_bio(&c->ssl, c, bio_send, bio_recv, NULL);
    int r;
    while ((r = mbedtls_ssl_handshake(&c->ssl)) == MBEDTLS_ERR_SSL_WANT_READ || r == MBEDTLS_ERR_SSL_WANT_WRITE) {}
    if (r) { char e[60]; mbedtls_strerror(r, e, sizeof(e)); snprintf(err, sizeof(err), "secure connection failed: %.60s", e); goto done; }
    uint8_t sha[32];
    lock();
    struct peer *p = find_peer(j->peer_id);
    bool trusted = p && p->trusted && peer_cert(&c->ssl, sha, NULL, 0) && !memcmp(sha, p->sha, 32);
    unlock();
    if (!trusted) { snprintf(err, sizeof(err), "the computer's certificate does not match"); goto done; }
    out = open(part, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (out < 0) { snprintf(err, sizeof(err), "cannot write %s", part); goto done; }
    unsigned char *buf = malloc(16384);
    uint64_t got = 0;
    while (buf && got < j->size) {
        size_t want = j->size - got < 16384 ? (size_t)(j->size - got) : 16384;
        r = mbedtls_ssl_read(&c->ssl, buf, want);
        if (r == MBEDTLS_ERR_SSL_WANT_READ || r == MBEDTLS_ERR_SSL_WANT_WRITE) continue;
        if (r <= 0) break;
        if (write(out, buf, (size_t)r) != r) { snprintf(err, sizeof(err), "the card is full?"); break; }
        got += (uint64_t)r;
        keep_awake();
        xfer_progress(j->xfer, got);
    }
    free(buf);
    close(out);
    out = -1;
    if (got == j->size && !err[0]) {
        unlink(j->path);
        ok = rename(part, j->path) == 0;
        if (!ok) snprintf(err, sizeof(err), "cannot rename the file");
    } else if (!err[0]) {
        snprintf(err, sizeof(err), "interrupted after %llu of %llu bytes", (unsigned long long)got, (unsigned long long)j->size);
    }
done:
    if (out >= 0) close(out);
    if (!ok) unlink(part);
    conn_free(c);
    klogf("receiving %s from %s: %s", j->shown, j->peer_name, ok ? "done" : err);
    xfer_end(j->xfer, ok, ok ? NULL : err);
    char body[480], action[460];
    if (ok) {
        bool book = is_book(j->path);
        snprintf(body, sizeof(body), "%s%s", j->shown, book ? " is in your library." : " is in Downloads.");
        snprintf(action, sizeof(action), "app:org.glyphex.files %.400s", j->path);
        notify_post(APP_ID, APP_NAME, "File received", body, action);
        if (book) books_notify("files");
    } else {
        snprintf(body, sizeof(body), "%.120s from %.60s: %.96s", j->shown, j->peer_name, err);
        notify_post(APP_ID, APP_NAME, "Receiving a file failed", body, "app:" APP_ID " ");
    }
    free(j);
}

static void start_download(struct peer *p, const struct jv *pkt, const struct jv *body)
{
    double size = jnum(pkt, "payloadSize", -1);
    const struct jv *pti = jget(pkt, "payloadTransferInfo");
    double port = jnum(pti, "port", 0);
    const char *fname = jstr(body, "filename");
    if (size < 0 || port < 1 || port > 65535 || !fname) { klogf("share request without a usable payload"); return; }
    struct dl_job *j = calloc(1, sizeof(*j));
    if (!j) return;
    char safe[128];
    safe_filename(fname, safe, sizeof(safe));
    snprintf(j->shown, sizeof(j->shown), "%s", safe);
    /* books into the library, everything else into Downloads */
    char dir[300];
#ifdef GLYPHEX_SIM
    snprintf(dir, sizeof(dir), "%s", is_book(safe) ? "/home/reader/Books/Received" : "/home/reader/Downloads");
#else
    snprintf(dir, sizeof(dir), "%s/%s", gx_home(), is_book(safe) ? "Books/Received" : "Downloads");
#endif
    mkdirs(dir);
    /* do not overwrite: "name (2).ext" */
    snprintf(j->path, sizeof(j->path), "%s/%s", dir, safe);
    struct stat st;
    for (int n = 2; stat(j->path, &st) == 0 && n < 1000; n++) {
        const char *dot = strrchr(safe, '.');
        int stem = dot && dot != safe ? (int)(dot - safe) : (int)strlen(safe);
        snprintf(j->path, sizeof(j->path), "%s/%.*s (%d)%s", dir, stem, safe, n, dot && dot != safe ? dot : "");
    }
    j->ip = p->ip;
    j->port = (uint16_t)port;
    j->size = (uint64_t)size;
    snprintf(j->peer_id, sizeof(j->peer_id), "%s", p->id);
    snprintf(j->peer_name, sizeof(j->peer_name), "%s", p->name);
    struct transfer *t = new_transfer(true, p->name, safe, j->size);
    if (t) snprintf(t->path, sizeof(t->path), "%s", j->path);
    j->xfer = t ? t->id : 0;
    klogf("receiving %s (%llu bytes) from %s, port %d", safe, (unsigned long long)j->size, p->name, (int)port);
    if (spawn(download_task, "kdec-rx", 24 * 1024, j) < 0) {
        if (t) { snprintf(t->state, sizeof(t->state), "failed"); snprintf(t->error, sizeof(t->error), "no memory for a task"); }
        free(j);
    }
}

struct ul_job { int xfer, lfd; uint64_t size; char peer_id[40], peer_name[64], path[400]; };

static void upload_task(void *arg)
{
    struct ul_job *j = arg;
    char err[96] = "";
    bool ok = false;
    struct conn *c = NULL;
    int in = -1;
    /* wait for the computer to come and get it (KDE Connect does so at once) */
    if (wait_fd(j->lfd, false, 60000) <= 0) { snprintf(err, sizeof(err), "the computer did not take the file"); goto done; }
    struct sockaddr_in a;
    socklen_t al = sizeof(a);
    int fd = accept(j->lfd, (struct sockaddr *)&a, &al);
    if (fd < 0) { snprintf(err, sizeof(err), "connection failed"); goto done; }
    c = calloc(1, sizeof(*c));
    if (!c) { sock_close(fd); snprintf(err, sizeof(err), "out of memory"); goto done; }
    c->fd = fd;
    c->timeout_ms = 30000;
    tune_socket(fd);
    mbedtls_ssl_init(&c->ssl);
    c->ssl_init = true;
    mbedtls_ssl_setup(&c->ssl, &srv_conf);
    mbedtls_ssl_set_bio(&c->ssl, c, bio_send, bio_recv, NULL);
    int r;
    while ((r = mbedtls_ssl_handshake(&c->ssl)) == MBEDTLS_ERR_SSL_WANT_READ || r == MBEDTLS_ERR_SSL_WANT_WRITE) {}
    if (r) { char e[60]; mbedtls_strerror(r, e, sizeof(e)); snprintf(err, sizeof(err), "secure connection failed: %.60s", e); goto done; }
    uint8_t sha[32];
    lock();
    struct peer *p = find_peer(j->peer_id);
    bool trusted = p && p->trusted && peer_cert(&c->ssl, sha, NULL, 0) && !memcmp(sha, p->sha, 32);
    unlock();
    if (!trusted) { snprintf(err, sizeof(err), "another device answered"); goto done; }
    in = open(j->path, O_RDONLY);
    if (in < 0) { snprintf(err, sizeof(err), "cannot read the file"); goto done; }
    char *buf = malloc(16384);
    uint64_t sent = 0;
    while (buf && sent < j->size) {
        ssize_t n = read(in, buf, 16384);
        if (n <= 0) { snprintf(err, sizeof(err), "cannot read the file"); break; }
        if (tls_write(c, buf, (size_t)n) < 0) { snprintf(err, sizeof(err), "the computer stopped receiving"); break; }
        sent += (uint64_t)n;
        keep_awake();
        xfer_progress(j->xfer, sent);
    }
    free(buf);
    ok = sent == j->size && !err[0];
done:
    if (in >= 0) close(in);
    conn_free(c);
    sock_close(j->lfd);
    klogf("sending %s to %s: %s", j->path, j->peer_name, ok ? "done" : err);
    xfer_end(j->xfer, ok, ok ? NULL : err);
    free(j);
}

/* Offer a file to a device: a listening socket for the payload, then the
 * share request that tells the device where to fetch it. */
static int send_file(struct peer *p, const char *path, char *err, size_t errlen)
{
    struct stat st;
    if (stat(path, &st) < 0 || !S_ISREG(st.st_mode)) { snprintf(err, errlen, "no such file"); return -1; }
    int lfd = socket(AF_INET, SOCK_STREAM, 0);
    if (lfd < 0) { snprintf(err, errlen, "no socket"); return -1; }
    int one = 1;
    setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    uint16_t port = 0;
    for (uint16_t pt = PAYLOAD_MIN; pt <= PAYLOAD_MAX; pt++) {
        if (pt == K.port) continue;
        struct sockaddr_in a;
        memset(&a, 0, sizeof(a));
        a.sin_family = AF_INET;
        a.sin_port = htons(pt);
        a.sin_addr.s_addr = htonl(INADDR_ANY);
        if (bind(lfd, (struct sockaddr *)&a, sizeof(a)) == 0) { port = pt; break; }
    }
    if (!port || listen(lfd, 1) < 0) { sock_close(lfd); snprintf(err, errlen, "no free port for the file"); return -1; }
    struct ul_job *j = calloc(1, sizeof(*j));
    if (!j) { sock_close(lfd); snprintf(err, errlen, "out of memory"); return -1; }
    j->lfd = lfd;
    j->size = (uint64_t)st.st_size;
    snprintf(j->path, sizeof(j->path), "%s", path);
    snprintf(j->peer_id, sizeof(j->peer_id), "%s", p->id);
    snprintf(j->peer_name, sizeof(j->peer_name), "%s", p->name);
    const char *base = strrchr(path, '/');
    base = base ? base + 1 : path;
    struct transfer *t = new_transfer(false, p->name, base, j->size);
    if (t) snprintf(t->path, sizeof(t->path), "%s", path);
    j->xfer = t ? t->id : 0;
    struct sb b = { 0 };
    sb_printf(&b, "{\"id\":%llu,\"type\":\"kdeconnect.share.request\",\"body\":{\"filename\":",
              (unsigned long long)(wall_ms() ? wall_ms() : now_ms()));
    sb_jstr(&b, base, strlen(base));
    sb_printf(&b, ",\"open\":false,\"lastModified\":%llu,\"numberOfFiles\":1,\"totalPayloadSize\":%llu},"
                  "\"payloadSize\":%llu,\"payloadTransferInfo\":{\"port\":%u}}\n",
              (unsigned long long)st.st_mtime * 1000ull, (unsigned long long)j->size, (unsigned long long)j->size,
              (unsigned)port);
    if (b.oom || spawn(upload_task, "kdec-tx", 24 * 1024, j) < 0) {
        free(b.p);
        sock_close(lfd);
        if (t) { snprintf(t->state, sizeof(t->state), "failed"); snprintf(t->error, sizeof(t->error), "out of memory"); }
        free(j);
        snprintf(err, errlen, "out of memory");
        return -1;
    }
    queue_locked(p, b.p, b.n);
    klogf("offering %s (%llu bytes) to %s on port %u", base, (unsigned long long)st.st_size, p->name, (unsigned)port);
    return t ? t->id : 0;
}

/* ---------------------------------------------------------------- packets from a device */

static void set_clipboard_from(struct peer *p, const char *text, size_t len)
{
    if (!text || !len) return;
    char src[96];
    snprintf(src, sizeof(src), "KDE Connect: %s", p->name);
    unlock();
    clipboard_set(text, len, src);
    lock();
    p = find_peer(p->id);
    if (p) p->clip_seq = clipboard_seq();     /* it already has this one: no echo */
}

static void handle_packet(struct conn *c, const char *line, size_t len)    /* lock held */
{
    struct jv *pkt = jparse(line, len);
    if (!pkt) { klogf("unreadable packet (%lu bytes)", (unsigned long)len); return; }
    const char *type = jstr(pkt, "type");
    const struct jv *body = jget(pkt, "body");
    struct peer *p = find_peer(c->peer_id);
    if (!type || !p) { jfree(pkt); return; }
    if (!strcmp(type, "kdeconnect.identity")) {
        learn_identity(p, body, 0);
    } else if (!strcmp(type, "kdeconnect.pair")) {
        const struct jv *pv = jget(body, "pair");
        bool want = pv && pv->type == J_BOOL && pv->b;
        if (want) {
            if (p->trusted) {
                queue_packet(p, "kdeconnect.pair", "{\"pair\":true}");          /* already paired: confirm */
            } else if (p->pair == PAIR_OUTGOING) {
                p->trusted = true;
                p->pair = PAIR_NONE;
                save_trusted();
                klogf("paired with %s (%s)", p->name, p->id);
                notify_post(APP_ID, APP_NAME, "Paired", p->name, "app:" APP_ID " ");
                tell_app("paired");
            } else if (K.auto_accept) {
                queue_packet(p, "kdeconnect.pair", "{\"pair\":true}");
                p->trusted = true;
                save_trusted();
                klogf("paired with %s (accepted automatically)", p->name);
                tell_app("paired");
            } else {
                p->pair = PAIR_INCOMING;
                p->pair_since = now_ms();
                klogf("%s asks to pair", p->name);
                char t[128], act[96];
                snprintf(t, sizeof(t), "%s wants to pair with this reader", p->name);
                snprintf(act, sizeof(act), "app:" APP_ID " pair:%s", p->id);
                notify_post(APP_ID, APP_NAME, "Pairing request", t, act);
                tell_app("pair_request");
            }
        } else {
            bool was = p->trusted;
            p->trusted = false;
            p->pair = PAIR_NONE;
            if (was) { save_trusted(); klogf("%s unpaired", p->name); }
            else klogf("%s declined pairing", p->name);
            tell_app("unpaired");
        }
    } else if (!p->trusted) {
        /* KDE Connect: nothing but pairing from devices that are not paired */
        klogf("%s packet from %s ignored: not paired", type, p->name);
    } else if (!strcmp(type, "kdeconnect.clipboard")) {
        const struct jv *v = jget(body, "content");
        if (v && v->type == J_STR) set_clipboard_from(p, v->s, v->slen);
    } else if (!strcmp(type, "kdeconnect.clipboard.connect")) {
        const struct jv *v = jget(body, "content");
        double ts = jnum(body, "timestamp", 0);
        struct clip_info ci = { 0 };
        unlock();
        char *cur = clipboard_get(NULL, &ci);
        bool have = cur != NULL;
        free(cur);
        lock();
        p = find_peer(c->peer_id);
        /* only if the computer's text is newer than what the reader has */
        if (p && v && v->type == J_STR && v->slen && ts > 0 && (!have || ts > (double)ci.time_ms))
            set_clipboard_from(p, v->s, v->slen);
    } else if (!strcmp(type, "kdeconnect.share.request")) {
        const char *text = jstr(body, "text"), *url = jstr(body, "url");
        if (jget(body, "filename") && jget(pkt, "payloadTransferInfo")) {
            start_download(p, pkt, body);
            tell_app("transfer");
        } else if (text || url) {
            const struct jv *v = jget(body, text ? "text" : "url");
            set_clipboard_from(p, v->s, v->slen);
            char msg[300];
            snprintf(msg, sizeof(msg), "%.200s%s (on the clipboard: paste it anywhere)", v->s, v->slen > 200 ? "…" : "");
            notify_post(APP_ID, APP_NAME, text ? "Text from your computer" : "Link from your computer", msg,
                        "app:" APP_ID " ");
        }
    } else if (!strcmp(type, "kdeconnect.ping")) {
        const char *m = jstr(body, "message");
        char t[96];
        snprintf(t, sizeof(t), "Ping from %s", p->name);
        notify_post(APP_ID, APP_NAME, t, m && *m ? m : "Your computer can reach this reader.", "app:" APP_ID " ");
    } else {
        klogf("%s from %s not supported", type, p->name);
    }
    jfree(pkt);
}

/* ---------------------------------------------------------------- one connection */

static void conn_task(void *arg)
{
    struct conn *c = arg;
    char why[120] = "";
    struct peer *p;
    char *ident = NULL;
    struct jv *pkt = NULL;
    c->timeout_ms = 15000;
    tune_socket(c->fd);
    if (c->outgoing) {
        /* we connected: our identity in plain text, then we are the TLS server */
        struct sb b = { 0 };
        identity_json(&b, true);
        int r = b.p ? send_all_plain(c->fd, b.p, b.n) : -1;
        free(b.p);
        if (r < 0) { snprintf(why, sizeof(why), "sending the identity failed"); goto end; }
    } else {
        /* it connected: its identity in plain text first, then we are the TLS client */
        size_t n;
        ident = read_plain_line(c->fd, 10000);
        if (!ident) { snprintf(why, sizeof(why), "no identity received"); goto end; }
        n = strlen(ident);
        pkt = jparse(ident, n);
        const char *type = jstr(pkt, "type");
        const struct jv *body = jget(pkt, "body");
        const char *id = jstr(body, "deviceId");
        if (!type || strcmp(type, "kdeconnect.identity") || !id || !valid_id(id) || !strcmp(id, K.id)) {
            snprintf(why, sizeof(why), "not a KDE Connect identity");
            goto end;
        }
        lock();
        p = new_peer(id);
        if (p) {
            if (p->c && p->c != c) {
                /* a new connection replaces the old one (the device decided it was dead) */
                shutdown(p->c->fd, SHUT_RDWR);
            }
            learn_identity(p, body, c->ip);
            p->connecting = true;
            snprintf(c->peer_id, sizeof(c->peer_id), "%s", p->id);
        }
        unlock();
        if (!p) { snprintf(why, sizeof(why), "too many devices"); goto end; }
        jfree(pkt);
        pkt = NULL;
    }
    mbedtls_ssl_init(&c->ssl);
    c->ssl_init = true;
    mbedtls_ssl_setup(&c->ssl, c->outgoing ? &srv_conf : &cli_conf);
    mbedtls_ssl_set_bio(&c->ssl, c, bio_send, bio_recv, NULL);
    uint32_t t0 = now_ms();
    int r;
    while ((r = mbedtls_ssl_handshake(&c->ssl)) == MBEDTLS_ERR_SSL_WANT_READ || r == MBEDTLS_ERR_SSL_WANT_WRITE) {}
    if (r) {
        char e[80];
        mbedtls_strerror(r, e, sizeof(e));
        snprintf(why, sizeof(why), "TLS handshake failed (%s, -0x%04x)", e, (unsigned)-r);
        goto end;
    }
    uint8_t sha[32];
    char cn[64];
    if (!peer_cert(&c->ssl, sha, cn, sizeof(cn))) { snprintf(why, sizeof(why), "no certificate"); goto end; }
    if (strcmp(cn, c->peer_id)) { snprintf(why, sizeof(why), "certificate is for %s, not %s", cn, c->peer_id); goto end; }
    lock();
    p = find_peer(c->peer_id);
    bool bad = p && p->trusted && memcmp(sha, p->sha, 32);
    int proto = p ? p->proto : 7;
    unlock();
    if (!p) { snprintf(why, sizeof(why), "device forgotten"); goto end; }
    if (bad) {
        snprintf(why, sizeof(why), "certificate changed: pair again (unpair it on the computer first)");
        goto end;
    }
    klogf("connected to %s (%s, protocol %d) in %lu ms, TLS %s %s", p->name, c->outgoing ? "we called" : "it called", proto,
          (unsigned long)(now_ms() - t0), mbedtls_ssl_get_version(&c->ssl), mbedtls_ssl_get_ciphersuite(&c->ssl));
    c->timeout_ms = 30000;
    /* version 8: the identity again, inside TLS */
    if (proto >= 8) {
        struct sb b = { 0 };
        identity_json(&b, true);
        r = b.p ? tls_write(c, b.p, b.n) : -1;
        free(b.p);
        if (r < 0) { snprintf(why, sizeof(why), "sending the identity failed"); goto end; }
    }
    lock();
    p = find_peer(c->peer_id);
    if (p) {
        if (p->c && p->c != c) shutdown(p->c->fd, SHUT_RDWR);
        p->c = c;
        p->connected = true;
        p->connecting = false;
        if (!p->trusted) memcpy(p->sha, sha, 32);        /* pinned when pairing is accepted */
        p->clip_sent_once = false;
        /* the clipboard the device should get first: only changes after now */
        p->clip_seq = clipboard_seq();
    }
    unlock();
    tell_app("connected");
    uint32_t last_rx = now_ms();
    for (;;) {
        /* incoming packets */
        int rl = tls_read_line(c, 250);
        if (rl < 0) { snprintf(why, sizeof(why), "connection closed"); break; }
        while (rl > 0 && c->line_n && memchr(c->line, '\n', c->line_n)) {
            size_t n;
            char *line = take_line(c, &n);
            if (!line) break;
            last_rx = now_ms();
            if (n) {
                lock();
                handle_packet(c, line, n);
                unlock();
            }
            free(line);
        }
        /* outgoing: queued packets, clipboard changes */
        lock();
        p = find_peer(c->peer_id);
        if (!p || p->c != c) { unlock(); snprintf(why, sizeof(why), "replaced by a newer connection"); break; }
        if (p->pair == PAIR_OUTGOING && now_ms() - p->pair_since > 30000) {
            p->pair = PAIR_NONE;
            klogf("pairing with %s timed out", p->name);
            tell_app("unpaired");
        }
        if (p->pair == PAIR_INCOMING && now_ms() - p->pair_since > 30000) {
            p->pair = PAIR_NONE;
            tell_app("unpaired");
        }
        bool clip = p->trusted && p->caps_clip && (clipboard_seq() != p->clip_seq || !p->clip_sent_once);
        bool first = !p->clip_sent_once;
        uint32_t seq_now = clipboard_seq();
        struct outpkt *q = p->outq;
        p->outq = NULL;
        p->outq_tail = &p->outq;
        unlock();
        if (clip) {
            struct clip_info ci;
            size_t tl = 0;
            char *text = clipboard_get(&tl, &ci);
            struct sb b = { 0 };
            if (text && tl) {
                sb_printf(&b, "{\"id\":%llu,\"type\":\"%s\",\"body\":{\"content\":", (unsigned long long)(wall_ms() ? wall_ms() : now_ms()),
                          first ? "kdeconnect.clipboard.connect" : "kdeconnect.clipboard");
                sb_jstr(&b, text, tl);
                if (first) sb_printf(&b, ",\"timestamp\":%llu", (unsigned long long)ci.time_ms);
                sb_puts(&b, "}}\n");
            }
            free(text);
            if (b.p && !b.oom && tls_write(c, b.p, b.n) < 0) { free(b.p); snprintf(why, sizeof(why), "sending failed"); goto end_q; }
            if (b.p && !first) klogf("clipboard (%lu bytes) sent to %s", (unsigned long)tl, p->name);
            free(b.p);
            lock();
            p = find_peer(c->peer_id);
            if (p) { p->clip_seq = seq_now; p->clip_sent_once = true; }
            unlock();
        }
        while (q) {
            struct outpkt *o = q;
            q = o->next;
            r = tls_write(c, o->data, o->len);
            free(o->data);
            free(o);
            if (r < 0) {
                snprintf(why, sizeof(why), "sending failed");
                while (q) { o = q; q = o->next; free(o->data); free(o); }
                goto end_q;
            }
        }
        (void)last_rx;
        continue;
end_q:
        break;
    }
end:
    jfree(pkt);
    free(ident);
    lock();
    p = c->peer_id[0] ? find_peer(c->peer_id) : NULL;
    bool was = p && p->c == c;
    if (p && (p->c == c || !p->c)) {
        p->c = NULL;
        p->connected = false;
        p->connecting = false;
        if (!p->trusted) p->pair = PAIR_NONE;
        drop_queue(p);
    }
    char name[64];
    snprintf(name, sizeof(name), "%s", p ? p->name : "a device");
    unlock();
    klogf("%s %s: %s", was ? "disconnected from" : "connection to", name, why[0] ? why : "closed");
    conn_free(c);
    if (was) tell_app("disconnected");
}

/* ================================================================ discovery */

static void announce(void)
{
    struct sb b = { 0 };
    identity_json(&b, true);
    if (!b.p || K.udp < 0) { free(b.p); return; }
    uint32_t ip, mask;
    local_ip(&ip, &mask);
    uint32_t targets[8];
    int n = 0;
    targets[n++] = htonl(INADDR_BROADCAST);
    if (ip && mask && mask != 0xffffffffu) targets[n++] = ip | ~mask;          /* this network's broadcast address */
    for (int i = 0; i < K.nextra && n < 8; i++) targets[n++] = K.extra[i];
    int sent = 0;
    for (int i = 0; i < n; i++) {
        struct sockaddr_in a;
        memset(&a, 0, sizeof(a));
        a.sin_family = AF_INET;
        a.sin_port = htons(UDP_PORT);
        a.sin_addr.s_addr = targets[i];
        if (sendto(K.udp, b.p, b.n, 0, (struct sockaddr *)&a, sizeof(a)) > 0) sent++;
    }
    free(b.p);
    static uint32_t last_log;
    if (now_ms() - last_log > 300000 || !last_log) {
        last_log = now_ms();
        klogf("announced as \"%s\" on TCP port %u (%d of %d addresses)", K.name, (unsigned)K.port, sent, n);
    }
}

struct out_job { uint32_t ip; uint16_t port; char id[40]; };

static void outgoing_task(void *arg)
{
    struct out_job *j = arg;
    int fd = tcp_connect(j->ip, j->port, 8000);
    if (fd < 0) {
        lock();
        struct peer *p = find_peer(j->id);
        if (p && !p->connected) p->connecting = false;
        unlock();
        klogf("cannot reach %s on port %u", j->id, (unsigned)j->port);
        free(j);
        return;
    }
    struct conn *c = calloc(1, sizeof(*c));
    if (!c) { sock_close(fd); free(j); return; }
    c->fd = fd;
    c->outgoing = true;
    c->ip = j->ip;
    c->port = j->port;
    snprintf(c->peer_id, sizeof(c->peer_id), "%s", j->id);
    free(j);
    conn_task(c);
}

static void udp_received(const char *d, size_t n, uint32_t from)
{
    struct jv *pkt = jparse(d, n);
    const char *type = jstr(pkt, "type");
    const struct jv *body = jget(pkt, "body");
    const char *id = jstr(body, "deviceId");
    if (!type || strcmp(type, "kdeconnect.identity") || !id || !valid_id(id) || !strcmp(id, K.id)) { jfree(pkt); return; }
    lock();
    struct peer *p = new_peer(id);
    struct out_job *j = NULL;
    if (p) {
        bool known = p->name[0] != 0;
        learn_identity(p, body, from);
        if (!known) klogf("found %s (%s, %s)", p->name, p->type, id);
        if (!p->connected && !p->connecting && p->port) {
            j = calloc(1, sizeof(*j));
            if (j) {
                j->ip = from;
                j->port = p->port;
                snprintf(j->id, sizeof(j->id), "%s", id);
                p->connecting = true;
            }
        }
    }
    unlock();
    jfree(pkt);
    if (j && spawn(outgoing_task, "kdec-conn", 32 * 1024, j) < 0) {
        lock();
        if ((p = find_peer(j->id))) p->connecting = false;
        unlock();
        free(j);
    }
    tell_app("devices");
}

static void main_task(void *arg)
{
    (void)arg;
    char *buf = malloc(65536);
    K.announce_at = 0;
    for (;;) {
        uint32_t ip, mask;
        local_ip(&ip, &mask);
        if (ip != K.last_ip) {
            K.last_ip = ip;
            if (ip) { K.announce_at = now_ms() + 1500; klogf("network up: announcing"); }
        }
        if (ip && (int32_t)(now_ms() - K.announce_at) >= 0) {
            announce();
            K.announce_at = now_ms() + 60000;      /* computers broadcast too: once a minute is plenty */
        }
        fd_set rs;
        FD_ZERO(&rs);
        int mx = -1;
        if (K.udp >= 0) { FD_SET(K.udp, &rs); mx = K.udp; }
        if (K.listen >= 0) { FD_SET(K.listen, &rs); if (K.listen > mx) mx = K.listen; }
        struct timeval tv = { .tv_sec = 1, .tv_usec = 0 };
        int r = mx >= 0 ? select(mx + 1, &rs, NULL, NULL, &tv) : (sleep_ms(1000), 0);
        if (r <= 0) continue;
        if (K.udp >= 0 && FD_ISSET(K.udp, &rs) && buf) {
            struct sockaddr_in a;
            socklen_t al = sizeof(a);
            int n = (int)recvfrom(K.udp, buf, 65535, 0, (struct sockaddr *)&a, &al);
            if (n > 0) udp_received(buf, (size_t)n, a.sin_addr.s_addr);
        }
        if (K.listen >= 0 && FD_ISSET(K.listen, &rs)) {
            struct sockaddr_in a;
            socklen_t al = sizeof(a);
            int fd = accept(K.listen, (struct sockaddr *)&a, &al);
            if (fd >= 0) {
                struct conn *c = calloc(1, sizeof(*c));
                if (!c) { sock_close(fd); continue; }
                c->fd = fd;
                c->ip = a.sin_addr.s_addr;
                if (spawn((void (*)(void *))conn_task, "kdec-conn", 32 * 1024, c) < 0) { sock_close(fd); free(c); }
            }
        }
    }
}

static bool open_sockets(char *err, size_t errlen)
{
    K.udp = socket(AF_INET, SOCK_DGRAM, 0);
    if (K.udp >= 0) {
        int one = 1;
        setsockopt(K.udp, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
        setsockopt(K.udp, SOL_SOCKET, SO_BROADCAST, &one, sizeof(one));
        struct sockaddr_in a;
        memset(&a, 0, sizeof(a));
        a.sin_family = AF_INET;
        a.sin_port = htons(UDP_PORT);
        a.sin_addr.s_addr = htonl(INADDR_ANY);
        if (bind(K.udp, (struct sockaddr *)&a, sizeof(a)) < 0) {
            /* (the simulator next to a running KDE Connect) still announce, from any port */
            klogf("UDP port %d is taken: computers will not be found, only announced to", UDP_PORT);
            a.sin_port = 0;
            bind(K.udp, (struct sockaddr *)&a, sizeof(a));
        }
    }
    K.listen = socket(AF_INET, SOCK_STREAM, 0);
    if (K.listen < 0) { snprintf(err, errlen, "no sockets"); return false; }
    int one = 1;
    setsockopt(K.listen, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    for (uint16_t pt = TCP_MIN; pt <= TCP_MAX; pt++) {
        struct sockaddr_in a;
        memset(&a, 0, sizeof(a));
        a.sin_family = AF_INET;
        a.sin_port = htons(pt);
        a.sin_addr.s_addr = htonl(INADDR_ANY);
        if (bind(K.listen, (struct sockaddr *)&a, sizeof(a)) == 0) { K.port = pt; break; }
    }
    if (!K.port || listen(K.listen, 4) < 0) { snprintf(err, errlen, "no free TCP port in %d-%d", TCP_MIN, TCP_MAX); return false; }
    return true;
}

/* ================================================================ Lua API */

static int fail(lua_State *L, const char *m) { lua_pushnil(L); lua_pushstring(L, m); return 2; }

/* kdec.start{ dir = data folder, name = "...", announce_to = { "192.168.1.10" }, auto_accept = false } */
static int l_start(lua_State *L)
{
    luaL_checktype(L, 1, LUA_TTABLE);
    lua_getfield(L, 1, "dir");
    const char *dir = luaL_checkstring(L, -1);
    lua_getfield(L, 1, "name");
    const char *name = luaL_optstring(L, -1, "Kobo Clara HD");
    lock();
    clean_name(name, K.name, sizeof(K.name));
    lua_getfield(L, 1, "announce_to");
    if (lua_istable(L, -1)) {
        K.nextra = 0;
        for (int i = 1; i <= 4; i++) {
            lua_rawgeti(L, -1, i);
            const char *s = lua_tostring(L, -1);
            struct in_addr ia;
            if (s && inet_aton(s, &ia)) K.extra[K.nextra++] = ia.s_addr;
            lua_pop(L, 1);
        }
    }
    lua_getfield(L, 1, "auto_accept");
    K.auto_accept = lua_toboolean(L, -1);
    bool started = K.started;
    unlock();
    if (started) { K.announce_at = now_ms(); lua_pushboolean(L, 1); return 1; }
    snprintf(K.dir, sizeof(K.dir), "%s", dir);
    mkdirs(K.dir);
    char err[160] = "";
    K.udp = K.listen = -1;
    if (!make_identity(err, sizeof(err)) || !open_sockets(err, sizeof(err))) {
        snprintf(K.error, sizeof(K.error), "%s", err);
        klogf("cannot start: %s", err);
        return fail(L, err);
    }
    lock();
    load_trusted();
    unlock();
    if (spawn(main_task, "kdec", 16 * 1024, NULL) < 0) return fail(L, "cannot start the task");
    K.started = true;
    klogf("started: \"%s\", id %s, TCP port %u", K.name, K.id, (unsigned)K.port);
    lua_pushboolean(L, 1);
    return 1;
}

static const char *pair_name(int s) { return s == PAIR_OUTGOING ? "requested" : s == PAIR_INCOMING ? "incoming" : "none"; }

static int l_status(lua_State *L)
{
    lock();
    lua_createtable(L, 0, 8);
    lua_pushboolean(L, K.started); lua_setfield(L, -2, "running");
    lua_pushstring(L, K.id); lua_setfield(L, -2, "id");
    lua_pushstring(L, K.name); lua_setfield(L, -2, "name");
    lua_pushinteger(L, K.port); lua_setfield(L, -2, "port");
    if (K.error[0]) { lua_pushstring(L, K.error); lua_setfield(L, -2, "error"); }
    uint32_t ip, mask;
    local_ip(&ip, &mask);
    if (ip) { struct in_addr ia = { .s_addr = ip }; lua_pushstring(L, inet_ntoa(ia)); lua_setfield(L, -2, "ip"); }
    lua_newtable(L);
    int k = 0;
    for (int i = 0; i < MAXP; i++) {
        struct peer *p = &K.peers[i];
        if (!p->used || !p->name[0]) continue;
        lua_createtable(L, 0, 10);
        lua_pushstring(L, p->id); lua_setfield(L, -2, "id");
        lua_pushstring(L, p->name); lua_setfield(L, -2, "name");
        lua_pushstring(L, p->type); lua_setfield(L, -2, "type");
        lua_pushboolean(L, p->trusted); lua_setfield(L, -2, "paired");
        lua_pushboolean(L, p->connected); lua_setfield(L, -2, "connected");
        lua_pushboolean(L, p->connecting); lua_setfield(L, -2, "connecting");
        lua_pushstring(L, pair_name(p->pair)); lua_setfield(L, -2, "pair");
        lua_pushboolean(L, p->caps_share); lua_setfield(L, -2, "can_receive_files");
        lua_pushboolean(L, p->caps_clip); lua_setfield(L, -2, "clipboard");
        lua_pushinteger(L, p->last_seen ? (lua_Integer)((now_ms() - p->last_seen) / 1000) : -1); lua_setfield(L, -2, "seen_s");
        if (p->ip) { struct in_addr ia = { .s_addr = p->ip }; lua_pushstring(L, inet_ntoa(ia)); lua_setfield(L, -2, "ip"); }
        lua_rawseti(L, -2, ++k);
    }
    lua_setfield(L, -2, "devices");
    lua_newtable(L);
    k = 0;
    for (int n = K.next_xfer; n > 0 && n > K.next_xfer - MAXT; n--) {          /* newest first */
        struct transfer *t = xfer_by_id(n);
        if (!t) continue;
        lua_createtable(L, 0, 9);
        lua_pushinteger(L, t->id); lua_setfield(L, -2, "id");
        lua_pushboolean(L, t->incoming); lua_setfield(L, -2, "incoming");
        lua_pushstring(L, t->peer); lua_setfield(L, -2, "device");
        lua_pushstring(L, t->name); lua_setfield(L, -2, "name");
        lua_pushstring(L, t->path); lua_setfield(L, -2, "path");
        lua_pushstring(L, t->state); lua_setfield(L, -2, "state");
        lua_pushinteger(L, (lua_Integer)t->size); lua_setfield(L, -2, "size");
        lua_pushinteger(L, (lua_Integer)t->done); lua_setfield(L, -2, "done");
        if (t->error[0]) { lua_pushstring(L, t->error); lua_setfield(L, -2, "error"); }
        lua_rawseti(L, -2, ++k);
    }
    lua_setfield(L, -2, "transfers");
    unlock();
    return 1;
}

static struct peer *peer_arg(lua_State *L, int i)
{
    struct peer *p = find_peer(luaL_checkstring(L, i));
    return p;
}

static int l_pair(lua_State *L)
{
    lock();
    struct peer *p = peer_arg(L, 1);
    if (!p || !p->connected) { unlock(); return fail(L, "that computer is not connected"); }
    if (p->trusted) { unlock(); lua_pushboolean(L, 1); return 1; }
    char body[96];
    uint64_t w = wall_ms();
    snprintf(body, sizeof(body), "{\"pair\":true,\"timestamp\":%llu}", (unsigned long long)(w ? w / 1000 : 0));
    queue_packet(p, "kdeconnect.pair", body);
    p->pair = PAIR_OUTGOING;
    p->pair_since = now_ms();
    klogf("asking %s to pair", p->name);
    unlock();
    tell_app("pair_sent");
    lua_pushboolean(L, 1);
    return 1;
}

static int l_answer(lua_State *L, bool yes)
{
    lock();
    struct peer *p = peer_arg(L, 1);
    if (!p || p->pair != PAIR_INCOMING || !p->connected) { unlock(); return fail(L, "the request is no longer there"); }
    queue_packet(p, "kdeconnect.pair", yes ? "{\"pair\":true}" : "{\"pair\":false}");
    p->pair = PAIR_NONE;
    if (yes) {
        p->trusted = true;          /* p->sha holds the certificate of this connection */
        save_trusted();
        klogf("paired with %s (%s)", p->name, p->id);
    } else {
        klogf("pairing with %s declined", p->name);
    }
    unlock();
    tell_app(yes ? "paired" : "unpaired");
    lua_pushboolean(L, 1);
    return 1;
}
static int l_accept(lua_State *L) { return l_answer(L, true); }
static int l_reject(lua_State *L) { return l_answer(L, false); }

static int l_unpair(lua_State *L)
{
    lock();
    struct peer *p = peer_arg(L, 1);
    if (!p) { unlock(); return fail(L, "no such device"); }
    if (p->connected) queue_packet(p, "kdeconnect.pair", "{\"pair\":false}");
    p->trusted = false;
    p->pair = PAIR_NONE;
    save_trusted();
    klogf("unpaired %s", p->name);
    if (!p->connected && !p->connecting) p->used = false;
    unlock();
    tell_app("unpaired");
    lua_pushboolean(L, 1);
    return 1;
}

static int l_send_file(lua_State *L)
{
    const char *path = luaL_checkstring(L, 2);
    char err[96];
    lock();
    struct peer *p = peer_arg(L, 1);
    if (!p || !p->connected || !p->trusted) { unlock(); return fail(L, "that computer is not connected"); }
    int id = send_file(p, path, err, sizeof(err));
    unlock();
    if (id < 0) return fail(L, err);
    tell_app("transfer");
    lua_pushinteger(L, id);
    return 1;
}

static int l_send_clipboard(lua_State *L)
{
    lock();
    struct peer *p = peer_arg(L, 1);
    if (!p || !p->connected || !p->trusted) { unlock(); return fail(L, "that computer is not connected"); }
    p->clip_seq = clipboard_seq() - 1;           /* the connection sends it on its next turn */
    unlock();
    lua_pushboolean(L, 1);
    return 1;
}

static int l_ping(lua_State *L)
{
    lock();
    struct peer *p = peer_arg(L, 1);
    if (!p || !p->connected || !p->trusted) { unlock(); return fail(L, "that computer is not connected"); }
    queue_packet(p, "kdeconnect.ping", "{\"message\":\"Hello from the reader\"}");
    unlock();
    lua_pushboolean(L, 1);
    return 1;
}

static int l_announce(lua_State *L)
{
    (void)L;
    K.announce_at = now_ms();
    return 0;
}

static int l_set_name(lua_State *L)
{
    lock();
    clean_name(luaL_checkstring(L, 1), K.name, sizeof(K.name));
    K.announce_at = now_ms();
    unlock();
    lua_pushstring(L, K.name);
    return 1;
}

static int l_forget(lua_State *L)       /* drop a finished transfer from the list */
{
    lock();
    struct transfer *t = xfer_by_id((int)luaL_checkinteger(L, 1));
    if (t && strcmp(t->state, "running")) t->used = false;
    unlock();
    return 0;
}

#ifndef GLYPHEX_SIM
GX_NATIVE_LIBRARY;
#endif

GX_EXPORT int luaopen_kdec(lua_State *L)
{
    static const luaL_Reg f[] = {
        { "start", l_start }, { "status", l_status }, { "pair", l_pair }, { "accept", l_accept }, { "reject", l_reject },
        { "unpair", l_unpair }, { "send_file", l_send_file }, { "send_clipboard", l_send_clipboard }, { "ping", l_ping },
        { "announce", l_announce }, { "set_name", l_set_name }, { "forget", l_forget }, { NULL, NULL } };
    luaL_newlib(L, f);
    return 1;
}
