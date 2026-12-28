#include "include/kb.h"
#include "ops.h"
#include <cstdio>
#include <memory>

namespace {
const int BINS = 128, CHUNK = 1500, EDGE = 6, HD = 32;

/// 並びの決まった数値のファイルを頭から順に切り出す
struct Cut { const float *p, *e; bool ok = true;
    const float *take(size_t n) { if (size_t(e - p) < n) { ok = false; return nullptr; } auto r = p; p += n; return r; } };

void rms(const float *x, float *y, int n, const float *g) {
    double s = 0; for (int i = 0; i < n; i++) s += double(x[i]) * x[i];
    float k = float(std::sqrt(double(n)) / std::max(std::sqrt(s), 1e-12)); for (int i = 0; i < n; i++) y[i] = x[i] * k * g[i];
}

struct Block {       // 注意機構と全結合。どちらも元の値に足す
    int d; const float *g1, *qkv, *gw, *gb, *out, *g2, *w1, *b1, *w2, *b2;
    std::vector<float> h, p, a, q, k, v, o, f, y;
    void read(Cut &c, int dim) { d = dim; int H = d / HD; g1 = c.take(d); qkv = c.take(size_t(3) * d * d); gw = c.take(size_t(H) * d); gb = c.take(H); out = c.take(size_t(d) * d);
        g2 = c.take(d); w1 = c.take(size_t(4) * d * d); b1 = c.take(4 * d); w2 = c.take(size_t(4) * d * d); b2 = c.take(d); }
    void run(float *x, int n, const float *cs, const float *sn) {
        const int H = d / HD; h.resize(size_t(n) * d); p.resize(size_t(n) * 3 * d); a.resize(size_t(n) * n); y.resize(size_t(n) * d); f.resize(size_t(n) * 4 * d); o.resize(size_t(n) * HD);
        q.resize(size_t(n) * HD); k = q; v = q; std::vector<float> gate(size_t(n) * H);
        for (int t = 0; t < n; t++) rms(x + size_t(t) * d, &h[size_t(t) * d], d, g1);
        matmul(n, 3 * d, d, h.data(), d, qkv, d, true, p.data(), 3 * d);
        matmul(n, H, d, h.data(), d, gw, d, true, gate.data(), H);
        for (int j = 0; j < H; j++) {
            for (int t = 0; t < n; t++) { const float *s = &p[size_t(t) * 3 * d]; float *Q = &q[size_t(t) * HD], *K = &k[size_t(t) * HD];
                for (int i = 0; i < HD; i += 2) { float c = cs[t * HD / 2 + i / 2], z = sn[t * HD / 2 + i / 2];
                    float a0 = s[j * HD + i], a1 = s[j * HD + i + 1]; Q[i] = a0 * c - a1 * z; Q[i + 1] = a1 * c + a0 * z;
                    a0 = s[d + j * HD + i]; a1 = s[d + j * HD + i + 1]; K[i] = a0 * c - a1 * z; K[i + 1] = a1 * c + a0 * z; }
                memcpy(&v[size_t(t) * HD], s + 2 * d + j * HD, HD * 4); }
            matmul(n, n, HD, q.data(), HD, k.data(), HD, true, a.data(), n);
            for (int t = 0; t < n; t++) { float *r = &a[size_t(t) * n]; for (int i = 0; i < n; i++) r[i] *= 0.17677669f; softmax(r, n); }
            matmul(n, HD, n, a.data(), n, v.data(), HD, false, o.data(), HD);
            for (int t = 0; t < n; t++) { float g = 1 / (1 + std::exp(-(gate[size_t(t) * H + j] + gb[j]))); for (int i = 0; i < HD; i++) h[size_t(t) * d + j * HD + i] = o[size_t(t) * HD + i] * g; }
        }
        matmul(n, d, d, h.data(), d, out, d, true, y.data(), d);
        for (size_t i = 0; i < y.size(); i++) x[i] += y[i];
        for (int t = 0; t < n; t++) rms(x + size_t(t) * d, &h[size_t(t) * d], d, g2);
        matmul(n, 4 * d, d, h.data(), d, w1, d, true, f.data(), 4 * d);
        for (int t = 0; t < n; t++) for (int i = 0; i < 4 * d; i++) f[size_t(t) * 4 * d + i] += b1[i];
        gelu(f.data(), n * 4 * d);
        matmul(n, d, 4 * d, f.data(), 4 * d, w2, 4 * d, true, y.data(), d);
        for (int t = 0; t < n; t++) for (int i = 0; i < d; i++) x[size_t(t) * d + i] += y[size_t(t) * d + i] + b2[i];
    }
};
struct Conv { int in, out, kf; const float *w, *b; void read(Cut &c, int i, int o, int k) { in = i; out = o; kf = k; w = c.take(size_t(o) * i * k * 3); b = c.take(o); }
    /// [周波数][時刻][チャンネル] の並びで、周波数を kf 個ずつまとめる
    std::vector<float> run(const std::vector<float> &x, int F, int T) const {
        const int G = F / kf, K = in * kf * 3; std::vector<float> y(size_t(G) * T * out), row(size_t(T) * K), wt(size_t(out) * K);
        for (int o = 0; o < out; o++) for (int i = 0; i < in; i++) for (int f = 0; f < kf; f++) for (int t = 0; t < 3; t++) wt[size_t(o) * K + (f * 3 + t) * in + i] = w[((size_t(o) * in + i) * kf + f) * 3 + t];
        for (int g = 0; g < G; g++) {
            for (int t = 0; t < T; t++) for (int f = 0; f < kf; f++) for (int z = 0; z < 3; z++) { float *r = &row[size_t(t) * K + (f * 3 + z) * in]; int u = t + z - 1;
                if (u < 0 || u >= T) memset(r, 0, in * 4); else memcpy(r, &x[(size_t(g * kf + f) * T + u) * in], in * 4); }
            matmul(T, out, K, row.data(), K, wt.data(), K, true, &y[size_t(g) * T * out], out);
        }
        for (size_t i = 0; i < y.size(); i += out) for (int o = 0; o < out; o++) y[i + o] += b[o];
        gelu(y.data(), int(y.size())); return y;
    }
};
}

struct kb_model {
    std::vector<float> all; const float *win, *bank, *scale, *shift, *freqs, *lw, *lb, *ng, *hw, *hb;
    Conv stem, conv[3]; Block fr[3], ti[3], main[6]; std::vector<float> cs, sn; FFT fft{1024};

    void mel(const float *x, int n, std::vector<float> &out, int T) {
        std::vector<float> re(1024), im(1024), mag(size_t(T) * 513);
        auto at = [&](int i) { if (i < 0) i = -i; if (i >= n) i = 2 * (n - 1) - i; return i >= 0 && i < n ? x[i] : 0.f; };
        for (int t = 0; t < T; t += 2) { bool two = t + 1 < T;
            for (int i = 0; i < 1024; i++) { re[i] = at(t * 441 - 512 + i) * win[i]; im[i] = two ? at((t + 1) * 441 - 512 + i) * win[i] : 0; }
            fft.magnitudes(re.data(), im.data(), &mag[size_t(t) * 513], two ? &mag[size_t(t + 1) * 513] : nullptr); }
        out.resize(size_t(T) * BINS);
        matmul(T, BINS, 513, mag.data(), 513, bank, 513, true, out.data(), BINS);
        for (auto &v : out) v = std::log1p(v * (1000.f / 32));
    }
    /// spec は [時刻][128]。1コマにつき拍・小節頭の2つを返す
    std::vector<float> run(const float *spec, int T) {
        std::vector<float> x(size_t(BINS) * T);
        for (int f = 0; f < BINS; f++) for (int t = 0; t < T; t++) x[size_t(f) * T + t] = spec[size_t(t) * BINS + f] * scale[f] + shift[f];
        x = stem.run(x, BINS, T); int F = 32, C = 32; std::vector<float> s;
        for (int i = 0; i < 3; i++) {
            s.resize(size_t(F) * C);
            for (int t = 0; t < T; t++) { for (int f = 0; f < F; f++) memcpy(&s[size_t(f) * C], &x[(size_t(f) * T + t) * C], C * 4);
                fr[i].run(s.data(), F, cs.data(), sn.data());
                for (int f = 0; f < F; f++) memcpy(&x[(size_t(f) * T + t) * C], &s[size_t(f) * C], C * 4); }
            for (int f = 0; f < F; f++) ti[i].run(&x[size_t(f) * T * C], T, cs.data(), sn.data());
            x = conv[i].run(x, F, T); F /= 2; C *= 2;
        }
        std::vector<float> row(size_t(T) * 1024), y(size_t(T) * BINS), o(size_t(T) * 2);     // 4×256 を1024にまとめる
        for (int t = 0; t < T; t++) for (int c = 0; c < C; c++) for (int f = 0; f < F; f++) row[size_t(t) * 1024 + c * F + f] = x[(size_t(f) * T + t) * C + c];
        matmul(T, BINS, 1024, row.data(), 1024, lw, 1024, true, y.data(), BINS);
        for (int t = 0; t < T; t++) for (int i = 0; i < BINS; i++) y[size_t(t) * BINS + i] += lb[i];
        for (auto &b : main) b.run(y.data(), T, cs.data(), sn.data());
        for (int t = 0; t < T; t++) { std::vector<float> z(BINS); rms(&y[size_t(t) * BINS], z.data(), BINS, ng); matvec(2, BINS, hw, BINS, z.data(), &o[size_t(t) * 2]); o[t * 2 + 1] += hb[1]; o[t * 2] += hb[0] + o[t * 2 + 1]; }
        return o;
    }
};

kb_model *kb_open(const char *path) {
    FILE *f = fopen(path, "rb"); if (!f) return nullptr;
    std::unique_ptr<kb_model> m(new kb_model); fseek(f, 0, SEEK_END); long size = ftell(f); rewind(f);
    m->all.resize(size > 0 ? size_t(size) / 4 : 0); if (fread(m->all.data(), 4, m->all.size(), f) != m->all.size()) m->all.clear();
    fclose(f);
    Cut c{m->all.data(), m->all.data() + m->all.size()};
    m->win = c.take(1024); m->bank = c.take(BINS * 513); m->scale = c.take(BINS); m->shift = c.take(BINS); m->freqs = c.take(HD / 2);
    m->stem.read(c, 1, 32, 4); int d = 32;
    for (int i = 0; i < 3; i++) { m->fr[i].read(c, d); m->ti[i].read(c, d); m->conv[i].read(c, d, d * 2, 2); d *= 2; }
    m->lw = c.take(BINS * 1024); m->lb = c.take(BINS); for (auto &b : m->main) b.read(c, BINS);
    m->ng = c.take(BINS); m->hw = c.take(2 * BINS); m->hb = c.take(2);
    if (!c.ok || c.p != c.e) return nullptr;
    for (int t = 0; t < CHUNK; t++) for (int i = 0; i < HD / 2; i++) { m->cs.push_back(std::cos(t * m->freqs[i])); m->sn.push_back(std::sin(t * m->freqs[i])); }
    return m.release();
}
void kb_close(kb_model *m) { delete m; }
int kb_frames(int n) { return n / 441 + 1; }

int kb_run(kb_model *m, const float *pcm, int n, float *beat, float *down, int (*keep)(void *, float), void *user) {
    const int T = kb_frames(n), step = CHUNK - 2 * EDGE; std::vector<float> spec; m->mel(pcm, n, spec, T);
    std::vector<int> starts; for (int s = -EDGE; s < T - EDGE; s += step) starts.push_back(s);
    if (T > step) starts.back() = T - (CHUNK - EDGE);
    std::vector<char> done(size_t(T), 0);          // 重なった所は先に計算した区間を使う
    for (size_t i = 0; i < starts.size(); i++) {
        if (keep && !keep(user, float(i) / float(starts.size()))) return 1;
        int a = std::max(starts[i], 0), b = std::min(starts[i] + CHUNK, T), left = std::max(0, -starts[i]), right = std::max(0, std::min(EDGE, starts[i] + CHUNK - T)), L = left + (b - a) + right;
        std::vector<float> x(size_t(L) * BINS, 0); memcpy(&x[size_t(left) * BINS], &spec[size_t(a) * BINS], size_t(b - a) * BINS * 4);
        auto o = m->run(x.data(), L);
        for (int t = EDGE; t < L - EDGE; t++) { int g = starts[i] + t; if (g >= 0 && g < T && !done[g]) { beat[g] = o[t * 2]; down[g] = o[t * 2 + 1]; done[g] = 1; } }
    }
    for (int t = 0; t < T; t++) if (!done[t]) beat[t] = down[t] = -1000;
    return 0;
}
