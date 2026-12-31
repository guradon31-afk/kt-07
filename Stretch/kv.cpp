#include "include/ks.h"
#include "resample.h"
#include <vector>
#include <complex>
#include <cmath>
#include <algorithm>

// 位相ボコーダー。入力を512サンプルごとに見て、出力側の間隔だけを変える。
// 成分は山ごとにまとめて位相を進め、音の出だしでは大きくなった成分の位相を元の音にそろえ直す
namespace {
typedef std::complex<float> C;

struct FFT {
    int n; std::vector<C> w; std::vector<int> r;
    explicit FFT(int n) : n(n), w(n / 2), r(n) {
        for (int k = 0; k < n / 2; ++k) w[k] = C(float(std::cos(2 * M_PI * k / n)), float(-std::sin(2 * M_PI * k / n)));
        for (int i = 0, j = 0; i < n; ++i) { r[i] = j; int b = n >> 1; for (; j & b; b >>= 1) j ^= b; j ^= b; }
    }
    void run(C *a, bool inv) const {
        for (int i = 0; i < n; ++i) if (i < r[i]) std::swap(a[i], a[r[i]]);
        for (int L = 2; L <= n; L <<= 1) {
            const int s = n / L, h = L / 2;
            for (int i = 0; i < n; i += L) for (int k = 0; k < h; ++k) {
                const float c = w[k * s].real(), d = inv ? -w[k * s].imag() : w[k * s].imag();
                const C v = a[i + k + h], u = a[i + k];
                const C t(v.real() * c - v.imag() * d, v.real() * d + v.imag() * c);
                a[i + k + h] = u - t; a[i + k] = u + t;
            }
        }
    }
};

inline float wrap(double p) { return float(p - 2 * M_PI * std::floor(p / (2 * M_PI) + 0.5)); }

/// 音の出だし。短い窓のスペクトルの増え方で見つけ、実際に立ち上がる点まで寄せる
std::vector<int> onsets(const std::vector<float> &m) {
    const int N = 512, h = 128, F = int(m.size()) / h, size = int(m.size());
    const FFT f(N);
    std::vector<C> b(N);
    std::vector<float> win(N), p(N / 2 + 1, 0.f), d(F + 1, 0.f);
    for (int j = 0; j < N; ++j) win[j] = float(0.5 - 0.5 * std::cos(2 * M_PI * (j + 0.5) / N));
    std::vector<int> o;
    for (int i = 0; i < F; ++i) {
        for (int j = 0; j < N; ++j) { const int q = i * h + j - N + h; b[j] = q >= 0 && q < size ? m[q] * win[j] : 0.f; }
        f.run(b.data(), false);
        float s = 0;
        for (int k = 2; k < N / 2; ++k) {
            const float l = std::log10(1 + 1000 * std::abs(b[k]) / N * 4);
            s += std::max(0.f, l - p[k]); p[k] = l;
        }
        d[i] = s / (N / 2 - 2);
    }
    const float near = std::exp(-1 / 20.f);
    for (int i = 0; i < F; ++i) {
        float av = 0; int n = 0;
        for (int j = std::max(0, i - 24); j < i; ++j) { av += d[j]; ++n; }
        if (n) av /= n;
        if (d[i] < 0.12f + av * 1.8f) continue;
        bool top = true;
        for (int j = std::max(0, i - 4); j <= std::min(F - 1, i + 4); ++j) if (d[j] > d[i]) top = false;
        if (!top) continue;
        double best = 0; int at = i * h;
        for (int q = std::max(80, i * h - h * 3); q < std::min(size - 80, i * h + h); ++q) {
            double u = 1e-9, v = 1e-9; float e = near;
            for (int j = 1; j <= 72; ++j, e *= near) {
                const float a = m[q - j] - m[q - j - 1], c = m[q + j - 1] - m[q + j - 2];
                u += a * a * e; v += c * c * e;
            }
            const double r = v / (u + 1e-7) * std::sqrt(v);
            if (r > best) { best = r; at = q - 2; }
        }
        if (at > 0 && (o.empty() || at - o.back() > 1200)) o.push_back(at);
    }
    return o;
}

/// 声の響き（スペクトルの外形）。細かい山谷を除き、山の頂上をなぞる
struct Shape {
    const FFT &fft; int N, B, lo, hi; float usual, cut; std::vector<C> c; std::vector<float> e;
    Shape(const FFT &f, float sr) : fft(f), N(f.n), B(f.n / 2 + 1), lo(int(sr * 0.0018f)), hi(int(sr * 0.014f)), usual(sr * 0.004f), cut(usual), c(f.n), e(B) {}
    void run(const std::vector<float> &power) {
        std::vector<float> l(B);
        float top = 1e-20f; for (float v : power) top = std::max(top, v);
        for (int k = 0; k < B; ++k) l[k] = 0.5f * std::log(power[k] + top * 1e-8f);
        std::vector<float> x = l;
        for (int turn = 0; turn < 6; ++turn) {
            for (int k = 0; k < N; ++k) c[k] = x[k < B ? k : N - k];
            fft.run(c.data(), false);
            if (!turn) {
                // 声の高さの周期より細かい山谷は倍音なので、その手前までをなぞる
                int best = lo; double sum = 0;
                for (int q = lo; q <= hi; ++q) { if (c[q].real() > c[best].real()) best = q; sum += double(c[q].real()) * c[q].real(); }
                const bool clear = c[best].real() > 5 * std::sqrt(sum / (hi - lo + 1));
                cut += 0.4f * ((clear ? std::min(float(best), usual * 1.6f) : usual) - cut);
            }
            for (int k = 0; k < N; ++k) {
                const int q = std::min(k, N - k);
                c[k] = q < cut ? C(c[k].real() * (0.5f + 0.5f * float(std::cos(M_PI * q / cut))) / N, 0) : C(0, 0);
            }
            fft.run(c.data(), true);
            for (int k = 0; k < B; ++k) { e[k] = c[k].real(); x[k] = std::max(l[k], e[k]); }
        }
    }
    float at(double k) const {
        if (k >= B - 1) return e[B - 1] - float(k - B + 1) * 0.02f;
        const int i = int(k); const float f = float(k - i);
        return e[i] * (1 - f) + e[i + 1] * f;
    }
};

struct Frame { int t, from, to; bool fresh; };
const int none = 1 << 30;

/// a倍の長さにする。shift: 響きを読む位置の倍率（1なら何もしない）
void stretch(const std::vector<float> x[2], std::vector<float> y[2], double a, float sr, double shift) {
    const int n = int(x[0].size()), m = int(y[0].size()), N = 4096, W = 2048, B = N / 2 + 1;
    // 大きく伸ばすときは、出力側の重なりが足りるように細かく見る
    const int H = std::max(32, std::min(512, int(1024 / a)));
    const FFT fft(N);
    const bool stereo = x[0] != x[1];
    const int ch = stereo ? 2 : 1;
    std::vector<float> win(N, 0.f);
    for (int i = 0; i < N; ++i) { const double u = (i + 0.5 - N / 2) / W; if (std::fabs(u) < 0.5) win[i] = float(0.5 + 0.5 * std::cos(2 * M_PI * u)); }
    std::vector<int> on;
    {
        std::vector<float> mono(n);
        for (int i = 0; i < n; ++i) mono[i] = (x[0][i] + x[1][i]) / 2;
        on = onsets(mono);
    }
    // 出だしにはそこを中心にした枠を足し、ほかの枠は出だしをまたがない
    std::vector<Frame> fr;
    size_t oi = 0;
    int prev = -none;
    for (int t = 0; t < n + W / 2; t += H) {
        while (oi < on.size() && on[oi] <= t) {
            const int z = on[oi], next = oi + 1 < on.size() ? on[oi + 1] : none;
            fr.push_back({z, prev, z, false}); fr.push_back({z, z, next, true});
            prev = z; ++oi;
        }
        if (t != prev) fr.push_back({t, prev, oi < on.size() ? on[oi] : none, false});
    }
    std::vector<double> acc[2]; for (int c = 0; c < ch; ++c) acc[c].assign(m, 0);
    std::vector<double> norm(m, 0);
    std::vector<C> S[2]; for (auto &s : S) s.resize(N);
    std::vector<C> M(B);
    std::vector<float> ph(B), pp(B, 0.f), th(B, 0.f), tn(B), mg(B), pm(B, 0.f), mask(N), env(B, 1.f), power(B);
    std::vector<int> pk, edge; std::vector<float> turn;
    Shape shape(fft, sr);
    int tp = 0, Tp = 0; bool first = true;
    for (const Frame &f : fr) {
        const int at = int(std::floor(f.t * a + 0.5));
        for (int i = 0; i < N; ++i) {
            const int s = f.t - N / 2 + i;
            mask[i] = win[i];
            if (s >= f.to) mask[i] = 0;
            if (f.from > -none) mask[i] *= f.fresh ? (s < f.from ? 0.f : 1.f) : std::max(0.f, std::min(1.f, (s - f.from) / 64.f));
        }
        bool sound = false;
        for (int c = 0; c < ch; ++c) {
            for (int i = 0; i < N; ++i) {
                const int s = f.t - N / 2 + i;
                const float v = s >= 0 && s < n ? x[c][s] * mask[i] : 0.f;
                if (v != 0) sound = true;
                S[c][(i + N / 2) % N] = v;
            }
        }
        if (sound) {
            for (int c = 0; c < ch; ++c) fft.run(S[c].data(), false);
            for (int k = 0; k < B; ++k) {
                M[k] = S[0][k]; power[k] = std::norm(S[0][k]);
                if (ch == 2) {
                    // 左右で打ち消し合う所は、大きい方の位相を使う
                    const float l = std::norm(S[0][k]), r = std::norm(S[1][k]);
                    M[k] += S[1][k]; power[k] = l + r;
                    if (std::norm(M[k]) < 0.5f * (l + r)) M[k] = l > r ? S[0][k] : S[1][k];
                }
                ph[k] = std::arg(M[k]); mg[k] = std::norm(M[k]);
            }
            if (first) std::fill(tn.begin(), tn.end(), 0.f);
            else {
                const double dt = f.t - tp, dT = at - Tp;
                pk.clear();
                for (int k = 1; k < B - 1; ++k) {
                    const float v = mg[k];
                    if (v >= mg[k - 1] && v > mg[k + 1] && (k < 2 || v > mg[k - 2]) && (k >= B - 2 || v > mg[k + 2])) pk.push_back(k);
                }
                if (pk.empty()) pk.push_back(1);
                edge.assign(pk.size() + 1, 0); edge.back() = B; turn.assign(pk.size(), 0.f);
                for (size_t i = 0; i + 1 < pk.size(); ++i) {
                    int low = pk[i];
                    for (int j = pk[i]; j <= pk[i + 1]; ++j) if (mg[j] < mg[low]) low = j;
                    edge[i + 1] = low + 1;
                }
                for (size_t i = 0; i < pk.size(); ++i) {
                    const int k = pk[i];
                    if (f.fresh) {
                        double now = 0, old = 0;
                        for (int j = edge[i]; j < edge[i + 1]; ++j) { now += mg[j]; old += pm[j]; }
                        turn[i] = now > old * 4 ? 0.f : th[k];
                    } else if (dt <= 0) turn[i] = th[k];
                    else {
                        const double w = 2 * M_PI * k / N, om = w + wrap(double(ph[k]) - pp[k] - w * dt) / dt;
                        turn[i] = wrap(double(pp[k]) + th[k] + om * dT - ph[k]);
                    }
                    for (int j = edge[i]; j < edge[i + 1]; ++j) tn[j] = turn[i];
                }
            }
            if (shift != 1) {
                shape.run(power);
                for (int k = 0; k < B; ++k) env[k] = std::exp(std::max(-7.f, std::min(3.5f, shape.at(k * shift) - shape.e[k])));
            }
            for (int c = 0; c < ch; ++c) {
                for (int k = 0; k < B; ++k) {
                    S[c][k] *= C(std::cos(tn[k]) * env[k], std::sin(tn[k]) * env[k]);
                    if (k > 0 && k < N / 2) S[c][N - k] = std::conj(S[c][k]);
                }
                S[c][0] = S[c][0].real(); S[c][N / 2] = S[c][N / 2].real();
                fft.run(S[c].data(), true);
            }
            pp = ph; th = tn; pm = mg; first = false;
        } else {
            // 無音のあとは、元の音の位相から始める
            std::fill(pm.begin(), pm.end(), 0.f); first = true;
        }
        const int lo = f.from > -none ? int(std::floor(f.from * a + 0.5)) : 0, hi = f.to < none ? int(std::floor(f.to * a + 0.5)) : m;
        for (int i = (N - W) / 2; i < (N + W) / 2; ++i) {
            const int o = at - N / 2 + i;
            if (o < lo || o < 0 || o >= m || o >= hi) continue;
            norm[o] += mask[i] * win[i];
            if (sound) for (int c = 0; c < ch; ++c) acc[c][o] += double(S[c][(i + N / 2) % N].real()) / N * win[i];
        }
        tp = f.t; Tp = at;
    }
    for (int o = 0; o < m; ++o) {
        const double g = norm[o] > 0.03 ? 1 / norm[o] : norm[o] / (0.03 * 0.03);
        for (int c = 0; c < ch; ++c) y[c][o] = float(acc[c][o] * g);
    }
    if (!stereo) y[1] = y[0];
}
}

void ks_peak(const float *inL, const float *inR, int inFrames, float *outL, float *outR, int outFrames,
             float sampleRate, float pitchFactor, float formantFactor, int keepFormant) {
    if (inFrames <= 0 || outFrames <= 0) return;
    const double pitch = pitchFactor, a = outFrames * pitch / inFrames;
    std::vector<float> x[2] = {std::vector<float>(inL, inL + inFrames), std::vector<float>(inR, inR + inFrames)};
    const int mid = int(std::ceil(outFrames * pitch));
    // 声質を保つとき、読み直しで動く分だけ響きを先に戻しておく
    const double shift = (keepFormant ? pitch : 1.0) / formantFactor;
    if (std::fabs(a - 1) > 1e-6 || std::fabs(shift - 1) > 1e-4) {
        std::vector<float> y[2] = {std::vector<float>(mid, 0.f), std::vector<float>(mid, 0.f)};
        stretch(x, y, a, sampleRate, std::fabs(shift - 1) > 1e-4 ? shift : 1);
        x[0].swap(y[0]); x[1].swap(y[1]);
    }
    const bool same = x[0] == x[1];
    ks_resample(x[0], pitch, outL, outFrames);
    if (same) std::copy(outL, outL + outFrames, outR); else ks_resample(x[1], pitch, outR, outFrames);
}
