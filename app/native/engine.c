// Flat bridge to transcribe.cpp: integers, arrays, text. One handle = one model and its session,
// to be used from one thread at a time only. ym_cancel can be called from anywhere.
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "ggml-backend.h"
#include "bridge.h"
#include "transcribe.h"
#include "transcribe/parakeet.h"

typedef struct {
    struct transcribe_model *model;
    struct transcribe_session *session;
    uint64_t token;               // work in progress; 0: cannot be cancelled
} Engine;
static _Atomic uint64_t gCancelled;  // every token up to this one is cancelled

static _Thread_local char gError[512];
double yp_now(void);

// What the library reports that explains slowness: shader compilation, weights memory-mapped or
// copied, warnings. The rest is silenced.
static void listen(transcribe_log_level n, const char *m, void *u) {
    bool engraved = n == TRANSCRIBE_LOG_LEVEL_WARN || n == TRANSCRIBE_LOG_LEVEL_ERROR;
    if (!engraved && !strstr(m, "libraries from") && !strstr(m, "weights memory-mapped") && !strstr(m, "weights copied")) return;
    char l[400];
    snprintf(l, sizeof l, "model: %s", m);
    l[strcspn(l, "\n")] = 0;
    yp_log_c(l);
}
static void connect_log(void) { transcribe_log_set(listen, NULL); }
static void listen_library(void) {
    static pthread_once_t one = PTHREAD_ONCE_INIT;
    pthread_once(&one, connect_log);
}
static bool must_stop(void *u) {
    uint64_t j = ((Engine *)u)->token;
    return j && j <= atomic_load(&gCancelled);
}
static size_t give_back(const char *s, uint8_t *o, size_t no) {
    size_t n = s ? strlen(s) : 0;
    if (n > no) n = no;
    if (n) memcpy(o, s, n);
    return n;
}

size_t ym_error(uint8_t *o, size_t no) { return give_back(gError, o, no); }

// Opens the GPU, and so compiles its shaders, once per process. macOS keeps the result in the
// bundle's cache, but not from one process to another already running: do it in the app itself.
//
// Waits for `ym_interface_ready`: the interface shaders go through the same compiler, and the app
// would take 5 s longer to open.
static pthread_mutex_t gReadyM = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t gReadyC = PTHREAD_COND_INITIALIZER;
static bool gReady;
void ym_interface_ready(void) {
    pthread_mutex_lock(&gReadyM);
    gReady = true;
    pthread_cond_broadcast(&gReadyC);
    pthread_mutex_unlock(&gReadyM);
}
uint32_t ym_prewarm(void) {
    pthread_mutex_lock(&gReadyM);
    while (!gReady) pthread_cond_wait(&gReadyC, &gReadyM);
    pthread_mutex_unlock(&gReadyM);
    listen_library();
    return ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_GPU) != NULL;
}

// 0 on failure (see ym_error). `threads` and `n_ctx`: 0 = default.
uint64_t ym_load(const uint8_t *file_path, size_t n, uint32_t cpu, int32_t threads, int32_t n_ctx) {
    char p[4096];
    if (n >= sizeof p) return 0;
    memcpy(p, file_path, n);
    p[n] = 0;
    listen_library();
    struct transcribe_model_load_params mp;
    struct transcribe_session_params sp;
    transcribe_model_load_params_init(&mp);
    transcribe_session_params_init(&sp);
    if (cpu) mp.backend = TRANSCRIBE_BACKEND_CPU;
    sp.n_threads = threads;
    sp.n_ctx = n_ctx;
    Engine *m = calloc(1, sizeof *m);
    const char *name = strrchr(p, '/') ? strrchr(p, '/') + 1 : p;
    double t0 = yp_now(), t1;
    transcribe_status s = transcribe_model_load_file(p, &mp, &m->model);
    t1 = yp_now();
    if (s == TRANSCRIBE_OK) s = transcribe_session_init(m->model, &sp, &m->session);
    char l[400];
    snprintf(l, sizeof l, "model: %s · %s · opened and weights loaded in %.0f ms · session in %.0f ms", name, s == TRANSCRIBE_OK ? "loaded" : transcribe_status_string(s), (t1 - t0) * 1e3, (yp_now() - t1) * 1e3);
    yp_log_c(l);
    if (s != TRANSCRIBE_OK) {
        snprintf(gError, sizeof gError, "%s : %s", p, transcribe_status_string(s));
        if (m->model) transcribe_model_free(m->model);
        free(m);
        return 0;
    }
    transcribe_set_abort_callback(m->session, must_stop, m);
    return (uint64_t)m;
}
void ym_release(uint64_t h) {
    Engine *m = (Engine *)h;
    if (!m) return;
    transcribe_session_free(m->session);
    transcribe_model_free(m->model);
    free(m);
}
size_t ym_hardware(uint64_t h, uint8_t *o, size_t no) { return give_back(transcribe_model_backend(((Engine *)h)->model), o, no); }

// Cancels all work up to and including `token`, running or still to come. From any thread.
void ym_cancel(uint64_t token) {
    uint64_t seen = atomic_load(&gCancelled);
    while (seen < token && !atomic_compare_exchange_weak(&gCancelled, &seen, token)) {}
}
uint32_t ym_cancelled(uint64_t token) { return token && token <= atomic_load(&gCancelled); }

static int64_t failure(transcribe_status s) {
    snprintf(gError, sizeof gError, "%s", transcribe_status_string(s));
    return -(int64_t)s;
}

// What the model supports: bit 0 the transcript style, bit 1 the draft as a prefix.
uint32_t ym_owns(uint64_t h) {
    struct transcribe_model *m = ((Engine *)h)->model;
    return (transcribe_model_supports(m, TRANSCRIBE_FEATURE_TRANSCRIPT_STYLE) ? 1 : 0) | (transcribe_model_supports(m, TRANSCRIBE_FEATURE_TRANSCRIPT_PREFIX) ? 2 : 0);
}

// Final text of a 16 kHz segment. `lang` and `draft`: empty = absent. `style`: 0 model default,
// 1 verbatim, 2 clean. `drafts`: length of speculative decoding, 0 = none.
// Returns the text length, or a negative code (-13: cancelled).
int64_t ym_transcribe(uint64_t h, uint64_t token, const float *pcm, size_t n, const uint8_t *lang, size_t nl, uint32_t style, const uint8_t *draft, size_t nb, int32_t drafts, uint8_t *o, size_t no) {
    Engine *m = (Engine *)h;
    if (n < 1600) return 0;       // under 0.1 s: nothing to transcribe
    struct transcribe_run_params p;
    transcribe_run_params_init(&p);
    p.timestamps = TRANSCRIBE_TIMESTAMPS_NONE;
    if (style) p.transcript_style = style == 1 ? TRANSCRIBE_TRANSCRIPT_STYLE_VERBATIM : TRANSCRIBE_TRANSCRIPT_STYLE_CLEAN;
    if (drafts > 0) p.spec_k_drafts = drafts;
    char *l = nl ? strndup((const char *)lang, nl) : NULL;
    char *b = nb ? strndup((const char *)draft, nb) : NULL;
    p.language = l;
    p.prefix = b;
    m->token = token;
    transcribe_status s = transcribe_run(m->session, pcm, (int)n, &p);
    m->token = 0;
    free(l);
    free(b);
    return s == TRANSCRIBE_OK ? (int64_t)give_back(transcribe_full_text(m->session), o, no) : failure(s);
}

// Stream: open, feed as often as needed, finish; reopening starts from scratch.
int64_t ym_stream_open(uint64_t h, int32_t right_attention) {
    Engine *m = (Engine *)h;
    struct transcribe_run_params p;
    struct transcribe_stream_params sp;
    struct transcribe_parakeet_stream_ext ext;
    transcribe_run_params_init(&p);
    transcribe_stream_params_init(&sp);
    transcribe_parakeet_stream_ext_init(&ext);
    ext.att_context_right = right_attention;
    sp.family = &ext.ext;
    transcribe_stream_reset(m->session);
    transcribe_status s = transcribe_stream_begin(m->session, &p, &sp);
    return s == TRANSCRIBE_OK ? 0 : failure(s);
}
static int64_t stream_text(Engine *m, uint8_t *o, size_t no) {
    struct transcribe_stream_text t;
    transcribe_stream_text_init(&t);
    transcribe_status s = transcribe_stream_get_text(m->session, &t);
    return s == TRANSCRIBE_OK ? (int64_t)give_back(t.full_text, o, no) : failure(s);
}
// Length of the stream's full text, or a negative code.
int64_t ym_stream_feed(uint64_t h, const float *pcm, size_t n, uint8_t *o, size_t no) {
    Engine *m = (Engine *)h;
    struct transcribe_stream_update u;
    transcribe_stream_update_init(&u);
    transcribe_status s = transcribe_stream_feed(m->session, pcm, (int)n, &u);
    return s == TRANSCRIBE_OK ? stream_text(m, o, no) : failure(s);
}
int64_t ym_stream_finish(uint64_t h, uint8_t *o, size_t no) {
    Engine *m = (Engine *)h;
    struct transcribe_stream_update u;
    transcribe_stream_update_init(&u);
    transcribe_status s = transcribe_stream_finalize(m->session, &u);
    return s == TRANSCRIBE_OK ? stream_text(m, o, no) : failure(s);
}

// Environment variable, empty if unset.
size_t ym_env(const uint8_t *name, size_t n, uint8_t *o, size_t no) {
    char p[128];
    if (n >= sizeof p) return 0;
    memcpy(p, name, n);
    p[n] = 0;
    return give_back(getenv(p), o, no);
}
uint32_t ym_exists(const uint8_t *file_path, size_t n) {
    char p[4096];
    if (n >= sizeof p) return 0;
    memcpy(p, file_path, n);
    p[n] = 0;
    return access(p, R_OK) == 0;
}

// Samples of a 16 kHz mono 16-bit WAV (benchmark corpus). 0: unreadable.
size_t ym_wav(const uint8_t *file_path, size_t n, float *o, size_t no) {
    char p[4096];
    if (n >= sizeof p) return 0;
    memcpy(p, file_path, n);
    p[n] = 0;
    FILE *f = fopen(p, "rb");
    if (!f) return 0;
    uint8_t e[12];
    size_t k = 0;
    if (fread(e, 1, 12, f) == 12 && !memcmp(e, "RIFF", 4)) {
        uint8_t c[8];
        while (fread(c, 1, 8, f) == 8) {
            uint32_t t;
            memcpy(&t, c + 4, 4);
            if (memcmp(c, "data", 4)) { fseek(f, t + (t & 1), SEEK_CUR); continue; }
            int16_t s;
            while (k < no && k < t / 2 && fread(&s, 2, 1, f) == 1) o[k++] = s / 32768.f;
            break;
        }
    }
    fclose(f);
    return k;
}
