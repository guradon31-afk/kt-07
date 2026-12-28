#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>
#if __APPLE__
#include <Accelerate/Accelerate.h>
#endif

namespace {

// MARK: 行列の計算

/// C[m×n] = A[m×k] · B（tb なら B は n×k の転置）
void matmul(int m, int n, int k, const float *A, int lda, const float *B, int ldb, bool tb, float *C, int ldc) {
#if __APPLE__
    cblas_sgemm(CblasRowMajor, CblasNoTrans, tb ? CblasTrans : CblasNoTrans, m, n, k, 1, A, lda, B, ldb, 0, C, ldc);
#else
    for (int i = 0; i < m; i++) {
        float *c = C + (size_t)i * ldc; const float *a = A + (size_t)i * lda;
        if (tb) {
            for (int j = 0; j < n; j++) {
                const float *b = B + (size_t)j * ldb; float s[8] = {0}; int p = 0;
                for (; p + 8 <= k; p += 8) for (int q = 0; q < 8; q++) s[q] += a[p + q] * b[p + q];
                float t = s[0] + s[1] + s[2] + s[3] + s[4] + s[5] + s[6] + s[7];
                for (; p < k; p++) t += a[p] * b[p];
                c[j] = t;
            }
        } else {
            memset(c, 0, sizeof(float) * n);
            for (int p = 0; p < k; p++) { const float v = a[p], *b = B + (size_t)p * ldb; for (int j = 0; j < n; j++) c[j] += v * b[j]; }
        }
    }
#endif
}
/// y[m] = W[m×k] · x
[[maybe_unused]] void matvec(int m, int k, const float *W, int ldw, const float *x, float *y) {
#if __APPLE__
    cblas_sgemv(CblasRowMajor, CblasNoTrans, m, k, 1, W, ldw, x, 1, 0, y, 1);
#else
    matmul(1, m, k, x, k, W, ldw, true, y, m);
#endif
}
/// y[k] = x[m] · V[m×k]
[[maybe_unused]] void vecmat(int m, int k, const float *x, const float *V, int ldv, float *y) {
#if __APPLE__
    cblas_sgemv(CblasRowMajor, CblasTrans, m, k, 1, V, ldv, x, 1, 0, y, 1);
#else
    matmul(1, k, m, x, m, V, ldv, false, y, k);
#endif
}
void expAll(float *x, int n) {
#if __APPLE__
    vvexpf(x, x, &n);
#else
    for (int i = 0; i < n; i++) x[i] = std::exp(x[i]);
#endif
}
void softmax(float *x, int n) {
#if __APPLE__
    float m, s; vDSP_maxv(x, 1, &m, n); m = -m; vDSP_vsadd(x, 1, &m, x, 1, n);
    vvexpf(x, x, &n);
    vDSP_sve(x, 1, &s, n); s = 1 / s; vDSP_vsmul(x, 1, &s, x, 1, n);
#else
    float m = x[0]; for (int i = 1; i < n; i++) m = std::max(m, x[i]);
    for (int i = 0; i < n; i++) x[i] -= m;
    expAll(x, n);
    double s = 0; for (int i = 0; i < n; i++) s += x[i];
    float g = float(1 / s); for (int i = 0; i < n; i++) x[i] *= g;
#endif
}
/// x·Φ(x)。誤差関数は7桁まで合う近似式
void gelu(float *x, int n) {
    float e[256];
    for (int o = 0; o < n; o += 256) {
        int c = std::min(256, n - o); float *v = x + o;
        for (int i = 0; i < c; i++) e[i] = -0.5f * v[i] * v[i];
        expAll(e, c);
        for (int i = 0; i < c; i++) {
            float a = std::fabs(v[i]) * 0.70710678f, t = 1 / (1 + 0.3275911f * a);
            float q = t * (0.254829592f + t * (-0.284496736f + t * (1.421413741f + t * (-1.453152027f + t * 1.061405429f)))) * e[i];
            v[i] = v[i] >= 0 ? v[i] * (1 - 0.5f * q) : v[i] * 0.5f * q;
        }
    }
}
[[maybe_unused]] void norm(const float *x, float *y, int n, const float *w, const float *b) {
    double s = 0; for (int i = 0; i < n; i++) s += x[i];
    float m = float(s / n); double v = 0;
    for (int i = 0; i < n; i++) { float d = x[i] - m; y[i] = d; v += d * d; }
    float g = 1 / std::sqrt(float(v / n) + 1e-5f);
    for (int i = 0; i < n; i++) y[i] = y[i] * g * w[i] + b[i];
}
[[maybe_unused]] float half(uint16_t h) {
    uint32_t s = uint32_t(h & 0x8000) << 16, e = (h >> 10) & 31, m = h & 1023, r;
    if (e == 31) r = s | 0x7f800000 | m << 13;
    else if (e) r = s | (e + 112) << 23 | m << 13;
    else { float f = float(m) * 5.9604645e-8f; return s ? -f : f; }
    float f; memcpy(&f, &r, 4); return f;
}
/// FFT（実数2区間を1回で計算する）
struct FFT {
    int N; std::vector<float> c, s; std::vector<int> r;
    explicit FFT(int n) : N(n), c(n / 2), s(n / 2), r(n) {
        for (int i = 0; i < N / 2; i++) { c[i] = float(std::cos(2 * M_PI * i / N)); s[i] = float(-std::sin(2 * M_PI * i / N)); }
        for (int i = 0, j = 0; i < N; i++) { r[i] = j; int b = N >> 1; while (j & b) { j ^= b; b >>= 1; } j |= b; }
    }
    void run(float *x, float *y) const {
        for (int i = 0; i < N; i++) if (r[i] > i) { std::swap(x[i], x[r[i]]); std::swap(y[i], y[r[i]]); }
        for (int h = 1; h < N; h *= 2) { int step = N / (2 * h);
            for (int a = 0; a < N; a += 2 * h) for (int k = 0; k < h; k++) {
                float wc = c[k * step], ws = s[k * step]; int i = a + k, j = i + h;
                float p = x[j] * wc - y[j] * ws, q = x[j] * ws + y[j] * wc;
                x[j] = x[i] - p; y[j] = y[i] - q; x[i] += p; y[i] += q; } }
    }
    /// x と y に入れた2つの実数区間の、それぞれの大きさ（N/2+1個）
    void magnitudes(float *x, float *y, float *a, float *b) const {
        run(x, y);
        for (int k = 0; k <= N / 2; k++) { int j = (N - k) % N;
            float ar = (x[k] + x[j]) / 2, ai = (y[k] - y[j]) / 2, br = (y[k] + y[j]) / 2, bi = (x[j] - x[k]) / 2;
            a[k] = std::sqrt(ar * ar + ai * ai); if (b) b[k] = std::sqrt(br * br + bi * bi); }
    }
};
}
