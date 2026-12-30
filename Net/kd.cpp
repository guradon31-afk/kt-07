#include "include/kd.h"
#include "ops.h"
#include <cstdio>
#include <memory>

namespace {
const int D = 256, H = 4, HD = D / H, FF = 2048, WIN = 400, HOP = 160, BINS = 201, MEL = 80;
/// y = x·W + b
void linear(int n, int in, int out, const float *x, const float *w, const float *b, float *y) {
    matmul(n, out, in, x, in, w, out, false, y, out);
    for (int t = 0; t < n; t++) for (int i = 0; i < out; i++) y[size_t(t) * out + i] += b[i];
}
struct Layer { const float *qkv, *qb, *ow, *ob, *w1, *b1, *w2, *b2, *g1, *s1, *g2, *s2; };
}

struct kd_model {
    std::vector<float> all, re, im; const float *win, *mel, *iw, *ib, *lw, *lb; Layer l[4];
};

kd_model *kd_open(const char *path) {
    FILE *f = fopen(path, "rb"); if (!f) return nullptr;
    std::unique_ptr<kd_model> m(new kd_model); fseek(f, 0, SEEK_END); size_t n = size_t(std::max(0L, ftell(f))) / 2; rewind(f);
    std::vector<uint16_t> h(n); bool ok = fread(h.data(), 2, n, f) == n; fclose(f);
    m->all.resize(n); for (size_t i = 0; i < n; i++) m->all[i] = half(h[i]);
    size_t at = 0; auto take = [&](size_t k) { size_t s = at; at += k; if (at > n) { ok = false; return m->all.data(); } return m->all.data() + s; };
    m->win = take(WIN); m->mel = take(BINS * MEL); m->iw = take(MEL * D); m->ib = take(D);
    for (auto &l : m->l) { l.qkv = take(size_t(D) * 3 * D); l.qb = take(3 * D); l.ow = take(D * D); l.ob = take(D); l.w1 = take(size_t(D) * FF); l.b1 = take(FF); l.w2 = take(size_t(FF) * D); l.b2 = take(D);
        l.g1 = take(D); l.s1 = take(D); l.g2 = take(D); l.s2 = take(D); }
    m->lw = take(D * KD_WIDTH); m->lb = take(KD_WIDTH);
    if (!ok || at != n) return nullptr;
    m->re.resize(WIN * BINS); m->im.resize(WIN * BINS);
    for (int i = 0; i < WIN; i++) for (int k = 0; k < BINS; k++) { double a = 2 * M_PI * ((i * k) % WIN) / WIN; m->re[i * BINS + k] = float(std::cos(a)) * m->win[i]; m->im[i * BINS + k] = float(-std::sin(a)) * m->win[i]; }
    return m.release();
}
void kd_close(kd_model *m) { delete m; }
int kd_frames(int n) { return n / HOP + 1; }

void kd_run(const kd_model *m, const float *pcm, int n, float *out) {
    const int T = kd_frames(n);
    std::vector<float> f(size_t(T) * WIN), re(size_t(T) * BINS), im(re.size()), mel(size_t(T) * MEL), x(size_t(T) * D);
    for (int t = 0; t < T; t++) for (int i = 0; i < WIN; i++) { int j = t * HOP - WIN / 2 + i; if (j < 0) j = -j; if (j >= n) j = 2 * (n - 1) - j; f[size_t(t) * WIN + i] = j >= 0 && j < n ? pcm[j] : 0; }
    matmul(T, BINS, WIN, f.data(), WIN, m->re.data(), BINS, false, re.data(), BINS);
    matmul(T, BINS, WIN, f.data(), WIN, m->im.data(), BINS, false, im.data(), BINS);
    for (size_t i = 0; i < re.size(); i++) re[i] = re[i] * re[i] + im[i] * im[i];
    matmul(T, MEL, BINS, re.data(), BINS, m->mel, MEL, false, mel.data(), MEL);
    for (auto &v : mel) v = std::log(v + 1.1920929e-7f);
    linear(T, MEL, D, mel.data(), m->iw, m->ib, x.data());
    for (int t = 0; t < T; t++) for (int i = 0; i < D; i += 2) { double a = (t + 1) / std::pow(10000.0, double(i) / D); x[size_t(t) * D + i] += float(std::sin(a)); x[size_t(t) * D + i + 1] += float(std::cos(a)); }
    std::vector<float> p(size_t(T) * 3 * D), a(size_t(T) * T), o(size_t(T) * D), y(size_t(T) * D), g(size_t(T) * FF);
    for (auto &l : m->l) {
        linear(T, D, 3 * D, x.data(), l.qkv, l.qb, p.data());
        for (int h = 0; h < H; h++) {
            const float *q = p.data() + h * HD;
            matmul(T, T, HD, q, 3 * D, q + D, 3 * D, true, a.data(), T);
            for (int t = 0; t < T; t++) { float *r = &a[size_t(t) * T]; for (int i = 0; i < T; i++) r[i] *= 0.125f; softmax(r, T); }
            matmul(T, HD, T, a.data(), T, q + 2 * D, 3 * D, false, o.data() + h * HD, D);
        }
        matmul(T, D, D, o.data(), D, l.ow, D, true, y.data(), D);
        for (int t = 0; t < T; t++) { float *v = &x[size_t(t) * D], *w = &y[size_t(t) * D]; for (int i = 0; i < D; i++) w[i] += v[i] + l.ob[i]; norm(w, v, D, l.g1, l.s1); }
        linear(T, D, FF, x.data(), l.w1, l.b1, g.data());
        for (auto &v : g) v = std::max(0.f, v);
        linear(T, FF, D, g.data(), l.w2, l.b2, y.data());
        for (int t = 0; t < T; t++) { float *v = &x[size_t(t) * D], *w = &y[size_t(t) * D]; for (int i = 0; i < D; i++) w[i] += v[i]; norm(w, v, D, l.g2, l.s2); }
    }
    linear(T, D, KD_WIDTH, x.data(), m->lw, m->lb, out);
    for (int t = 0; t < T; t++) { float *r = out + size_t(t) * KD_WIDTH; softmax(r, KD_WIDTH); for (int i = 0; i < KD_WIDTH; i++) r[i] = std::log(std::max(r[i], 1e-30f)); }
}
