#include "kx.h"
#include "x264.h"
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

struct kx_encoder { x264_t *h; x264_picture_t in, out; uint8_t *sps, *pps; int spsLen, ppsLen, w; char log[256]; };

static void note(void *p, int level, const char *f, va_list a) {
    kx_encoder *e = p; if (level > X264_LOG_ERROR || !e) return;
    vsnprintf(e->log, sizeof e->log, f, a);
}
static void say(char *err, int n, const char *f, const char *a, const char *b) { if (err && n > 0) snprintf(err, (size_t)n, f, a, b); }

/// 画面で決めた項目や、ファイルの形に関わるものは追加指定では変えさせない
static int fixed(const char *k) {
    static const char *no[] = {"annexb", "repeat-headers", "input-csp", "output-csp", "fps", "force-cfr", "stats", "pass", "threads", "interlaced", "tff", "bff", "fake-interlaced", "nal-hrd", "aud",
        "input-depth", "output-depth", "bit-depth", "opencl", "opencl-clbin", "intra-refresh", "open-gop", "sar", "profile", "preset", "tune", "crop-rect", "pic-struct", "dump-yuv", "log", "log-file", "avcintra-class", "range", "fullrange", "colormatrix", "colorprim", "transfer", "frame-packing", "bluray-compat", "stitchable", 0};
    for (int i = 0; no[i]; i++) if (!strcmp(no[i], k)) return 1;
    return 0;
}
static int extra(x264_param_t *p, const char *text, char *err, int n) {
    char *s = strdup(text ? text : ""), *c = s; int ok = 1;
    while (ok && *c) {
        while (*c && (isspace((unsigned char)*c) || *c == ':')) c++;
        if (!*c) break;
        int dash = c[0] == '-' && c[1] == '-'; if (dash) c += 2;
        char *k = c; while (*c && !isspace((unsigned char)*c) && *c != '=' && *c != ':') c++;
        char *v = NULL;
        if (*c == '=') { *c++ = 0; v = c; while (*c && !isspace((unsigned char)*c) && (dash || *c != ':')) c++; if (*c) *c++ = 0; }
        else { int gap = isspace((unsigned char)*c); if (*c) *c++ = 0;
            if (gap && dash) { while (isspace((unsigned char)*c)) c++; if (*c && strncmp(c, "--", 2)) { v = c; while (*c && !isspace((unsigned char)*c)) c++; if (*c) *c++ = 0; } } }
        for (char *q = k; *q; q++) if (*q == '_') *q = '-';
        if (fixed(k)) { say(err, n, "追加コマンドの「%s」は、この画面では使えません%s", k, ""); ok = 0; break; }
        int r = x264_param_parse(p, k, v);
        if (r == X264_PARAM_BAD_NAME) { say(err, n, "追加コマンドの「%s」という名前はありません%s", k, ""); ok = 0; }
        else if (r != 0) { say(err, n, "追加コマンドの「%s」の値「%s」が正しくありません", k, v ? v : ""); ok = 0; }
    }
    free(s); return ok;
}

kx_encoder *kx_open(const kx_options *o, char *err, int n) {
    x264_param_t p; kx_encoder *e = calloc(1, sizeof *e); if (!e) return NULL;
    if (x264_param_default_preset(&p, o->preset, o->tune) < 0) { say(err, n, "プリセットかtuneが正しくありません%s%s", "", ""); free(e); return NULL; }
    p.i_width = o->w; p.i_height = o->h; p.i_csp = X264_CSP_I420; p.i_bitdepth = 8;
    p.i_fps_num = (uint32_t)o->fps; p.i_fps_den = 1; p.i_timebase_num = 1; p.i_timebase_den = (uint32_t)o->fps; p.b_vfr_input = 0;
    p.i_frame_total = o->frames; p.b_annexb = 0; p.b_repeat_headers = 0; p.b_open_gop = 0;
    p.vui.i_colorprim = p.vui.i_transfer = p.vui.i_colmatrix = 1; p.vui.b_fullrange = 0;
    p.i_keyint_max = o->keyint; p.i_bframe = o->bframes; if (o->ref > 0) p.i_frame_reference = o->ref;
    if (o->bitrate > 0) { p.rc.i_rc_method = X264_RC_ABR; p.rc.i_bitrate = o->bitrate; } else { p.rc.i_rc_method = X264_RC_CRF; p.rc.f_rf_constant = (float)o->crf; }
    p.pf_log = note; p.p_log_private = e; p.i_log_level = X264_LOG_ERROR;
    if (!extra(&p, o->extra, err, n)) { free(e); return NULL; }
    if (o->pass == 1) { p.rc.b_stat_write = 1; p.rc.psz_stat_out = (char *)o->stats; x264_param_apply_fastfirstpass(&p); }
    if (o->pass == 2) { p.rc.b_stat_read = 1; p.rc.psz_stat_in = (char *)o->stats; }
    if (o->profile && x264_param_apply_profile(&p, o->profile) < 0) { say(err, n, "このプロファイルでは使えない設定があります%s%s", "", ""); free(e); return NULL; }
    e->w = o->w; e->h = x264_encoder_open(&p);
    if (!e->h) { say(err, n, "x264を始められません。設定を確かめてください %s%s", e->log, ""); free(e); return NULL; }
    x264_nal_t *nal; int count;
    if (x264_encoder_headers(e->h, &nal, &count) < 0) { say(err, n, "x264を始められません%s%s", "", ""); kx_close(e); return NULL; }
    for (int i = 0; i < count; i++) {
        uint8_t **to = nal[i].i_type == NAL_SPS ? &e->sps : nal[i].i_type == NAL_PPS ? &e->pps : NULL; int *len = nal[i].i_type == NAL_SPS ? &e->spsLen : &e->ppsLen;
        if (to) { *len = nal[i].i_payload - 4; *to = malloc((size_t)*len); memcpy(*to, nal[i].p_payload + 4, (size_t)*len); }     // 先頭4バイトは長さ
    }
    return e;
}
void kx_sets(kx_encoder *e, const uint8_t **s, int *sn, const uint8_t **p, int *pn) { *s = e->sps; *sn = e->spsLen; *p = e->pps; *pn = e->ppsLen; }

int kx_encode(kx_encoder *e, const uint8_t *y, const uint8_t *u, const uint8_t *v, int64_t pts, kx_packet *out) {
    x264_nal_t *nal; int count;
    if (y) {
        x264_picture_init(&e->in); e->in.img.i_csp = X264_CSP_I420; e->in.img.i_plane = 3; e->in.i_pts = pts;
        e->in.img.plane[0] = (uint8_t *)y; e->in.img.plane[1] = (uint8_t *)u; e->in.img.plane[2] = (uint8_t *)v;
        e->in.img.i_stride[0] = e->w; e->in.img.i_stride[1] = e->in.img.i_stride[2] = e->w / 2;
    }
    int size = x264_encoder_encode(e->h, &nal, &count, y ? &e->in : NULL, &e->out);
    if (size < 0) return -1;
    if (size == 0) return 0;
    out->data = nal[0].p_payload; out->size = size; out->pts = e->out.i_pts; out->dts = e->out.i_dts; out->key = e->out.b_keyframe;
    return 1;
}
int kx_waiting(kx_encoder *e) { return x264_encoder_delayed_frames(e->h); }
void kx_close(kx_encoder *e) { if (!e) return; if (e->h) x264_encoder_close(e->h); free(e->sps); free(e->pps); free(e); }
