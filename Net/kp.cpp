#include "include/kp.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <vector>

void kp_fill(kp_image d, uint8_t y, uint8_t u, uint8_t v) {
    size_t n = size_t(d.w) * d.h; memset(d.y, y, n); memset(d.u, u, n / 4); memset(d.v, v, n / 4);
}
template <class F> static void part(kp_image d, int x0, int y0, int x1, int y1, F f) {
    size_t at = 0;
    for (int y = y0; y < y1; y++, at += size_t(x1 - x0)) f(d.y + size_t(y) * d.w + x0, x1 - x0, at);
    for (uint8_t *p : {d.u, d.v}) for (int y = y0 / 2; y < y1 / 2; y++, at += size_t(x1 - x0) / 2) f(p + size_t(y) * (d.w / 2) + x0 / 2, (x1 - x0) / 2, at);
}
void kp_keep(kp_image d, int x0, int y0, int x1, int y1, uint8_t *to) { part(d, x0, y0, x1, y1, [&](uint8_t *p, int n, size_t at) { memcpy(to + at, p, size_t(n)); }); }
void kp_back(kp_image d, int x0, int y0, int x1, int y1, const uint8_t *from) { part(d, x0, y0, x1, y1, [&](uint8_t *p, int n, size_t at) { memcpy(p, from + at, size_t(n)); }); }
void kp_gather(kp_image d, int x0, int y0, int x1, int y1, uint32_t weight, uint32_t *sum) { part(d, x0, y0, x1, y1, [&](uint8_t *p, int n, size_t at) { uint32_t *s = sum + at; for (int i = 0; i < n; i++) s[i] += p[i] * weight; }); }
void kp_settle(kp_image d, int x0, int y0, int x1, int y1, const uint32_t *sum) { part(d, x0, y0, x1, y1, [&](uint8_t *p, int n, size_t at) { const uint32_t *s = sum + at; for (int i = 0; i < n; i++) p[i] = uint8_t((s[i] + 32768) >> 16); }); }
void kp_size(int w, int h, int k, int turn, int *dw, int *dh) {
    int a = std::max(2, (w >> k) & ~1), b = std::max(2, (h >> k) & ~1);
    if (turn & 1) std::swap(a, b);
    *dw = a; *dh = b;
}

namespace {
/// 2^k四方の平均で縮める。step は隣の画素までの間隔（色が交互に並ぶときは2）
void shrink(const uint8_t *s, int ss, int step, int k, int w, int h, uint8_t *o, int turn) {
    const int n = 1 << k, half = (1 << (2 * k)) >> 1; std::vector<uint32_t> sum(size_t(w), 0);
    auto put = [&](int x, int y, uint8_t v) {
        switch (turn & 3) {
        case 0: o[size_t(y) * w + x] = v; break;
        case 1: o[size_t(x) * h + (h - 1 - y)] = v; break;
        case 2: o[size_t(h - 1 - y) * w + (w - 1 - x)] = v; break;
        default: o[size_t(w - 1 - x) * h + y] = v;
        }
    };
    for (int y = 0; y < h; y++) {
        if (k == 0) {
            const uint8_t *r = s + size_t(y) * ss;
            if ((turn & 3) == 0 && step == 1) memcpy(o + size_t(y) * w, r, size_t(w)); else for (int x = 0; x < w; x++) put(x, y, r[size_t(x) * step]);
            continue;
        }
        std::fill(sum.begin(), sum.end(), 0);
        for (int j = 0; j < n; j++) { const uint8_t *r = s + (size_t(y) * n + j) * ss;
            if (k == 1) for (int x = 0; x < w; x++) sum[x] += r[size_t(2 * x) * step] + r[size_t(2 * x + 1) * step];
            else for (int x = 0; x < w; x++) { uint32_t t = 0; for (int i = 0; i < n; i++) t += r[(size_t(x) * n + i) * step]; sum[x] += t; } }
        for (int x = 0; x < w; x++) put(x, y, uint8_t((sum[x] + half) >> (2 * k)));
    }
}

/// 1面を描く。点は画素の中心、値は周りの4画素から混ぜる
void plane(uint8_t *d, int dw, int dh, const uint8_t *s, const uint8_t *al, int sw, int sh, const double *m, const double *b, const double *clip, double alpha, int blend, bool color, int from, int to) {
    const double gx = std::max(1e-9, std::hypot(m[0], m[1])), gy = std::max(1e-9, std::hypot(m[3], m[4]));     // 画面1画素あたりの移動量
    int x0 = std::max(0, int(std::floor(clip[0]))), x1 = std::min(dw, int(std::ceil(clip[2])));
    from = std::max(from, int(std::floor(clip[1]))); to = std::min(to, int(std::ceil(clip[3])));
    const int A = int(std::lround(alpha * 256));
    // 端の余白を e 画素分とったとき、その行で描く範囲
    auto span = [&](double u0, double v0, double e, int &a, int &z) {
        double lo = x0, hi = x1;
        auto cut = [&](double p, double q, double l, double h) {     // l <= p + q·x <= h
            if (std::fabs(q) < 1e-12) { if (p < l || p > h) hi = lo - 1; return; }
            double i = (l - p) / q, j = (h - p) / q; if (i > j) std::swap(i, j); lo = std::max(lo, i); hi = std::min(hi, j + 1); };
        cut(u0, m[0], b[0] - e * gx, b[2] + e * gx); cut(v0, m[3], b[1] - e * gy, b[3] + e * gy);
        if (hi <= lo) { a = z = x0; return; }
        a = std::max(x0, std::min(x1, int(std::ceil(lo - 1e-9)))); z = std::max(a, std::min(x1, int(std::floor(hi + 1e-9))));
    };
    const int fx = int(std::lround(m[0] * 65536)), fy = int(std::lround(m[3] * 65536)), mx = (sw - 1) << 8, my = (sh - 1) << 8;
    auto from4 = [&](const uint8_t *s, int64_t u, int64_t v) -> int {
        int a = int(std::min<int64_t>(std::max<int64_t>(u >> 8, 0), mx)), c = int(std::min<int64_t>(std::max<int64_t>(v >> 8, 0), my));
        int i = a >> 8, j = c >> 8, p = a & 255, q = c & 255; const uint8_t *r = s + size_t(j) * sw + i;
        int right = i + 1 < sw, down = j + 1 < sh ? sw : 0;
        int t = r[0] * (256 - p) + r[right] * p, w = r[down] * (256 - p) + r[down + right] * p;
        return (t * (256 - q) + w * q + 32768) >> 16;
    };
    auto pick = [&](int64_t u, int64_t v) { return from4(s, u, v); };
    auto mix = [&](int a, int b, int w) -> uint8_t {
        int t = b;
        if (blend && !color) { int p = std::max(0, a - 16), q = std::max(0, b - 16); t = 16 + (blend == 1 ? std::min(239, p + q) : blend == 2 ? p * q / 219 : p + q - p * q / 219); t = std::min(255, t); }
        else if (blend) t = blend == 2 ? 128 + ((a - 128) + (b - 128)) / 2 : std::max(0, std::min(255, a + b - 128));
        return uint8_t((a * (256 - w) + t * w + 128) >> 8);
    };
    for (int y = from; y < to; y++) {
        const double u0 = m[0] * 0.5 + m[1] * (y + 0.5) + m[2], v0 = m[3] * 0.5 + m[4] * (y + 0.5) + m[5];     // x=0の画素の中心
        int a, z, i0, i1; span(u0, v0, 0.5, a, z); if (a >= z) continue;
        span(u0, v0, -0.5, i0, i1); i0 = std::max(a, std::min(i0, z)); i1 = std::max(i0, std::min(i1, z));
        // 内側は速い式で描く。境目の1画素だけ、にじませて段差をなくす
        while (i0 < i1 && (u0 + m[0] * i0 < b[0] + 0.499 * gx || u0 + m[0] * i0 > b[2] - 0.499 * gx || v0 + m[3] * i0 < b[1] + 0.499 * gy || v0 + m[3] * i0 > b[3] - 0.499 * gy)) i0++;
        while (i1 > i0 && (u0 + m[0] * (i1 - 1) < b[0] + 0.499 * gx || u0 + m[0] * (i1 - 1) > b[2] - 0.499 * gx || v0 + m[3] * (i1 - 1) < b[1] + 0.499 * gy || v0 + m[3] * (i1 - 1) > b[3] - 0.499 * gy)) i1--;
        uint8_t *o = d + size_t(y) * dw;
        auto edge = [&](int x) {
            double u = u0 + m[0] * x, v = v0 + m[3] * x;
            double cu = std::min(1.0, std::min(u - b[0], b[2] - u) / gx + 0.5), cv = std::min(1.0, std::min(v - b[1], b[3] - v) / gy + 0.5);
            if (cu <= 0 || cv <= 0) return;
            int w = int(std::lround(cu * cv * A)); if (al) w = w * from4(al, int64_t((u - 0.5) * 65536), int64_t((v - 0.5) * 65536)) / 255; o[x] = mix(o[x], pick(int64_t((u - 0.5) * 65536), int64_t((v - 0.5) * 65536)), w);
        };
        for (int x = a; x < i0; x++) edge(x);
        int64_t u = std::llround((u0 + m[0] * i0 - 0.5) * 65536), v = std::llround((v0 + m[3] * i0 - 0.5) * 65536);
        if (blend) for (int x = i0; x < i1; x++, u += fx, v += fy) { int w = al ? from4(al, u, v) * A / 255 : A; if (w) o[x] = mix(o[x], pick(u, v), w); }
        else if (al) for (int x = i0; x < i1; x++, u += fx, v += fy) { int w = from4(al, u, v); if (!w) continue; w = w * A / 255; o[x] = uint8_t((o[x] * (256 - w) + pick(u, v) * w + 128) >> 8); }
        else if (A >= 256) {
            if (fx == 65536 && fy == 0 && !(u & 65535) && !(v & 65535) && u >= 0 && (u >> 16) + (i1 - i0) <= sw && v >= 0 && (v >> 16) < sh) memcpy(o + i0, s + size_t(v >> 16) * sw + (u >> 16), size_t(i1 - i0));
            else for (int x = i0; x < i1; x++, u += fx, v += fy) o[x] = uint8_t(pick(u, v));
        } else for (int x = i0; x < i1; x++, u += fx, v += fy) o[x] = uint8_t((o[x] * (256 - A) + pick(u, v) * A + 128) >> 8);
        for (int x = i1; x < z; x++) edge(x);
    }
}
}

void kp_import(const uint8_t *y, int ys, const uint8_t *uv, int uvs, int w, int h, int k, int turn, kp_image d) {
    int a = std::max(2, (w >> k) & ~1), b = std::max(2, (h >> k) & ~1);
    while (k > 0 && ((a << k) > w || (b << k) > h)) k--;        // とても小さい映像
    shrink(y, ys, 1, k, a, b, d.y, turn); shrink(uv, uvs, 2, k, a / 2, b / 2, d.u, turn); shrink(uv + 1, uvs, 2, k, a / 2, b / 2, d.v, turn);
}

void kp_draw(kp_image d, kp_image s, const double *m, const double *box, const double *clip, double opacity, int blend, int index, int count) {
    if (opacity <= 0) return;
    int a = d.h / 2 * index / count, b = d.h / 2 * (index + 1) / count;
    opacity = std::min(1.0, opacity);
    plane(d.y, d.w, d.h, s.y, s.a, s.w, s.h, m, box, clip, opacity, blend, false, a * 2, b * 2);
    // 色の面は座標がどれも半分になる
    double n[6] = {m[0], m[1], m[2] / 2, m[3], m[4], m[5] / 2}, bx[4], cl[4]; for (int i = 0; i < 4; i++) { bx[i] = box[i] / 2; cl[i] = clip[i] / 2; }
    const uint8_t *ha = s.a ? s.a + size_t(s.w) * s.h : nullptr;
    plane(d.u, d.w / 2, d.h / 2, s.u, ha, s.w / 2, s.h / 2, n, bx, cl, opacity, blend, true, a, b);
    plane(d.v, d.w / 2, d.h / 2, s.v, ha, s.w / 2, s.h / 2, n, bx, cl, opacity, blend, true, a, b);
}

namespace {
/// k は色の面なら2（座標が半分になる）
void slab(uint8_t *d, int dw, const uint8_t *s, const uint8_t *al, int sw, int sh, const double *m, const double *b, const double *flat, const double *frame, double alpha, int blend, int k, int from, int to) {
    const bool color = k == 2; const float mx = float(sw - 1), my = float(sh - 1), A = float(alpha * 256);
    auto from4 = [&](const uint8_t *s, double u, double v) -> float {
        const float x = std::max(0.f, std::min(mx, float(u))), y = std::max(0.f, std::min(my, float(v))); const int i = std::min(int(x), std::max(0, sw - 2)), j = std::min(int(y), std::max(0, sh - 2)); const float p = x - float(i), q = y - float(j);
        const uint8_t *r = s + size_t(j) * sw + i, *e = sh > 1 ? r + sw : r; const int n = sw > 1 ? 1 : 0;
        const float t = float(r[0]) + float(r[n] - r[0]) * p, w = float(e[0]) + float(e[n] - e[0]) * p; return t + (w - t) * q;
    };
    for (int y = from; y < to; y++) {
        const double Y = (y + 0.5) * k; uint8_t *o = d + size_t(y) * dw;
        for (int x = 0; x < dw; x++) {
            const double X = (x + 0.5) * k, w = m[6] * X + m[7] * Y + m[8]; if (w <= 0 || w > 0.0625) continue;
            const double i = 1 / w, u = (m[0] * X + m[1] * Y + m[2]) * i, v = (m[3] * X + m[4] * Y + m[5]) * i;
            const double ux = (m[0] - u * m[6]) * i, uy = (m[1] - u * m[7]) * i, vx = (m[3] - v * m[6]) * i, vy = (m[4] - v * m[7]) * i, gx = std::max(1e-9, std::hypot(ux, uy) * k), gy = std::max(1e-9, std::hypot(vx, vy) * k);
            double c = std::min(1.0, std::min(u - b[0], b[2] - u) / gx + 0.5); if (c <= 0) continue; const double cv = std::min(1.0, std::min(v - b[1], b[3] - v) / gy + 0.5); if (cv <= 0) continue; c *= cv;
            if (flat) {
                const double n = 1 / (flat[6] * X + flat[7] * Y + flat[8]), p = (flat[0] * X + flat[1] * Y + flat[2]) * n, q = (flat[3] * X + flat[4] * Y + flat[5]) * n;
                if (p < frame[0] || q < frame[1] || p > frame[2] || q > frame[3]) continue;
            }
            // 縮んで見える所は、何点か取ってならす
            const double wide = std::max(std::hypot(ux, vx), std::hypot(uy, vy)); const int n = wide < 1.5 ? 1 : std::min(5, int(std::ceil(wide))); float sum = 0, clear = 0;
            for (int j = 0; j < n; j++) for (int e = 0; e < n; e++) {
                const double a = ((e + 0.5) / n - 0.5) * k, z = ((j + 0.5) / n - 0.5) * k, su = (u + ux * a + uy * z) / k - 0.5, sv = (v + vx * a + vy * z) / k - 0.5;
                if (al) { const float g = from4(al, su, sv); clear += g; sum += from4(s, su, sv) * g; } else sum += from4(s, su, sv);
            }
            float W = A * float(c); int t; if (al) { if (clear <= 0) continue; t = int(sum / clear + 0.5f); W *= clear / (255.f * float(n * n)); } else t = int(sum / float(n * n) + 0.5f);
            const int a = o[x];
            if (blend && !color) { const int p = std::max(0, a - 16), q = std::max(0, t - 16); t = 16 + (blend == 1 ? std::min(239, p + q) : blend == 2 ? p * q / 219 : p + q - p * q / 219); t = std::min(255, t); }
            else if (blend) t = blend == 2 ? 128 + ((a - 128) + (t - 128)) / 2 : std::max(0, std::min(255, a + t - 128));
            o[x] = uint8_t((float(a) * (256 - W) + float(t) * W) / 256 + 0.5f);
        }
    }
}
}
void kp_tilt(kp_image d, kp_image s, const double *m, const double *box, const double *flat, const double *frame, double opacity, int blend, int index, int count) {
    if (opacity <= 0) return;
    const int a = d.h / 2 * index / count, b = d.h / 2 * (index + 1) / count; opacity = std::min(1.0, opacity); const uint8_t *ha = s.a ? s.a + size_t(s.w) * s.h : nullptr;
    slab(d.y, d.w, s.y, s.a, s.w, s.h, m, box, flat, frame, opacity, blend, 1, a * 2, b * 2);
    slab(d.u, d.w / 2, s.u, ha, s.w / 2, s.h / 2, m, box, flat, frame, opacity, blend, 2, a, b);
    slab(d.v, d.w / 2, s.v, ha, s.w / 2, s.h / 2, m, box, flat, frame, opacity, blend, 2, a, b);
}

namespace {
/// 1列分の、いちばん近い所までの距離の2乗
void reach(float *f, int n, int st, std::vector<float> &g, std::vector<float> &z, std::vector<int> &v) {
    for (int i = 0; i < n; i++) g[size_t(i)] = f[i * st];
    int k = 0; v[0] = 0; z[0] = -1e20f; z[1] = 1e20f;
    for (int q = 1; q < n; q++) {
        float s; do { const int r = v[size_t(k)]; s = (g[size_t(q)] + float(q) * q - g[size_t(r)] - float(r) * r) / float(2 * (q - r)); } while (s <= z[size_t(k)] && --k >= 0);
        k++; v[size_t(k)] = q; z[size_t(k)] = s; z[size_t(k) + 1] = 1e20f;
    }
    k = 0; for (int q = 0; q < n; q++) { while (z[size_t(k) + 1] < float(q)) k++; const int r = v[size_t(k)]; f[q * st] = g[size_t(r)] + float(q - r) * (q - r); }
}
struct Solid {
    const kp_image &s; const kp_block &b;
    static float pick(const uint8_t *s, int w, int h, double u, double v) {
        const float x = std::max(0.f, std::min(float(w - 1), float(u))), y = std::max(0.f, std::min(float(h - 1), float(v))); const int i = std::min(int(x), std::max(0, w - 2)), j = std::min(int(y), std::max(0, h - 2)); const float p = x - float(i), q = y - float(j);
        const uint8_t *r = s + size_t(j) * w + i, *e = h > 1 ? r + w : r; const int n = w > 1 ? 1 : 0; const float t = float(r[0]) + float(r[n] - r[0]) * p, o = float(e[0]) + float(e[n] - e[0]) * p; return t + (o - t) * q;
    }
    /// ふちまでの距離。使う範囲の外は、外とみなす
    float far(double u, double v) const {
        const double ox = std::max(b.box[0] - u, u - b.box[2]), oy = std::max(b.box[1] - v, v - b.box[3]); float d = ox > 0 && oy > 0 ? float(std::hypot(ox, oy)) : float(std::max(ox, oy));
        if (!b.edge) return d;
        const float x = float(u / b.step + 1.5), y = float(v / b.step + 1.5), cx = std::max(0.f, std::min(float(b.ew) - 1.001f, x)), cy = std::max(0.f, std::min(float(b.eh) - 1.001f, y)); const int i = int(cx), j = int(cy); const float p = cx - float(i), q = cy - float(j);
        const float *r = b.edge + size_t(j) * b.ew + i, t = r[0] + (r[1] - r[0]) * p, o = r[b.ew] + (r[b.ew + 1] - r[b.ew]) * p;
        return std::max(d, (t + (o - t) * q) * float(b.step) + ((cx != x || cy != y) ? float(std::hypot(x - cx, y - cy) * b.step) : 0.f));
    }
    double ex = 0, ey = 0, dir[6]; bool within = false;     // カメラの位置（板の上での座標）、画面の点→視線の向き、カメラが2つの面の間にいるか
    Solid(const kp_image &s, const kp_block &b, double W, double H) : s(s), b(b) {
        // 視線は、どの点でも同じカメラの位置から出る。2つの面の式の差から、その位置を求める
        const double *m = b.near, *r = b.rear; double most = -1, wa = 0, wb = 0;
        for (auto &q : {std::pair<double, double>{W / 2, H / 2}, {0, 0}, {W, 0}, {0, H}, {W, H}}) {
            const double X = q.first, Y = q.second, p = m[6] * X + m[7] * Y + m[8], o = r[6] * X + r[7] * Y + r[8], d = std::abs(p - o); if (d <= most) continue;
            most = d; wa = p; wb = o; if (d > 0) { ex = ((m[0] - r[0]) * X + (m[1] - r[1]) * Y + m[2] - r[2]) / (p - o); ey = ((m[3] - r[3]) * X + (m[4] - r[4]) * Y + m[5] - r[5]) / (p - o); }
        }
        within = wa * wb <= 0; const double *k = std::abs(wa) < std::abs(wb) ? m : r;
        for (int i = 0; i < 3; i++) { dir[i] = k[i] - ex * k[6 + i]; dir[3 + i] = k[3 + i] - ey * k[6 + i]; }
    }
    /// 画面の点の色と濃さ。col が真なら色の面
    bool at(double X, double Y, bool col, float *out, float &cover) const {
        const double *m = b.near, *r = b.rear, wa = m[6] * X + m[7] * Y + m[8], wb = r[6] * X + r[7] * Y + r[8], top = std::max(wa, wb), low = std::min(wa, wb);
        const bool face = wa >= wb; if (!within && top <= 0) return false;
        const double du = dir[0] * X + dir[1] * Y + dir[2], dv = dir[3] * X + dir[4] * Y + dir[5];      // 奥へ1進む間の、板の上での動き
        // 視線が厚みの中にある区間。カメラが2つの面の間にいるとき（ほぼ真横から見るとき）は、目の前から始まる
        double z0 = within ? 16 : std::max(16.0, 1 / top), z1 = within ? (top > 1e-6 ? 1 / top : 1e6) : (low > 1e-6 ? 1 / low : 1e6); if (z1 <= z0) return false;
        float c0 = 0, c1 = 0, a = 0;
        if (!within && top <= 0.0625) {
            if (!face) std::swap(m, r);                     // 近い方の面
            const double i = 1 / top, u = (m[0] * X + m[1] * Y + m[2]) * i, v = (m[3] * X + m[4] * Y + m[5]) * i;
            const double ux = (m[0] - u * m[6]) * i, uy = (m[1] - u * m[7]) * i, vx = (m[3] - v * m[6]) * i, vy = (m[4] - v * m[7]) * i, gu = std::max(1e-9, std::hypot(ux, uy)), gv = std::max(1e-9, std::hypot(vx, vy));
            const double cu = std::min(1.0, std::min(u - b.box[0], b.box[2] - u) / gu + 0.5), cv = std::min(1.0, std::min(v - b.box[1], b.box[3] - v) / gv + 0.5);
            if (cu > 0 && cv > 0) {
                // 寝かせて見る向きには細かく取る
                const int nx = std::max(1, std::min(8, int(std::ceil(std::hypot(ux, vx) - 0.5)))), ny = std::max(1, std::min(8, int(std::ceil(std::hypot(uy, vy) - 0.5)))); float sum = 0, A = 0, B = 0;
                for (int j = 0; j < ny; j++) for (int k = 0; k < nx; k++) {
                    const double p = (k + 0.5) / nx - 0.5, q = (j + 0.5) / ny - 0.5, su = u + ux * p + uy * q, sv = v + vx * p + vy * q; if (su < b.box[0] || sv < b.box[1] || su > b.box[2] || sv > b.box[3]) continue;
                    const float g = s.a ? pick(s.a, s.w, s.h, su - 0.5, sv - 0.5) / 255 : 1; sum += g;
                    if (col) { A += g * pick(s.u, s.w / 2, s.h / 2, su / 2 - 0.5, sv / 2 - 0.5); B += g * pick(s.v, s.w / 2, s.h / 2, su / 2 - 0.5, sv / 2 - 0.5); } else A += g * pick(s.y, s.w, s.h, su - 0.5, sv - 0.5);
                }
                if (sum > 0) { c0 = A / sum; c1 = B / sum; a = sum / float(nx * ny) * (nx * ny > 1 ? 1.f : float(cu * cv)); if (b.face) lit(c0, c1, col, float(b.light[2] * (face ? 1 : -1))); }
            }
        }
        if (a < 0.996f) {
            // 側面。もう一方の面に出るまで、ふちまでの距離の分ずつ進む
            const double L = std::hypot(du, dv), sx = L > 1e-12 ? du / L : 1, sy = L > 1e-12 ? dv / L : 0;
            // 画面で1画素ずれたときの、視線の横へのずれ。奥ほど広がる
            const double grow = std::max(1e-9, std::hypot(dir[0] * sy - dir[3] * sx, dir[1] * sy - dir[4] * sx)); double t0 = z0, t1 = z1; const double pad = grow * std::min(z1, 20000.0) + 2;
            auto cut = [&](double p, double d, double lo, double hi) { if (std::abs(d) < 1e-15) { if (p < lo || p > hi) t1 = -1; return; } double x = (lo - p) / d, y = (hi - p) / d; if (x > y) std::swap(x, y); t0 = std::max(t0, x); t1 = std::min(t1, y); };
            cut(ex, du, b.box[0] - pad, b.box[2] + pad); cut(ey, dv, b.box[1] - pad, b.box[3] + pad);
            if (t1 > t0) {
                float least = 1e9f; double hit = -1, best = t0, t = t0;       // least は、その場所の1画素の大きさで割った距離
                for (int n = 0; n < 500; n++) {
                    const double g = std::max(1e-6, grow * t); const float d = far(ex + du * t, ey + dv * t), q = float(d / g); if (q < least) { least = q; best = t; }
                    if (d <= 0 && hit < 0) hit = t;
                    if (q <= -0.5f || t >= t1) break;
                    t = L < 1e-9 ? t1 : std::min(t1, t + std::max(std::abs(double(d)) * 0.95, std::max(0.3, 0.35 * g)) / L);
                }
                const float k = std::max(0.f, std::min(1.f, 0.5f - least));
                if (k > 0) {
                    const double h = hit >= 0 ? hit : best, x = ex + du * h, y = ey + dv * h, q = b.edge ? b.step * 5 : 1; double nx = 0, ny = 0; static const double RING[12][2] = {{1, 0}, {.8660254, .5}, {.5, .8660254}, {0, 1}, {-.5, .8660254}, {-.8660254, .5}, {-1, 0}, {-.8660254, -.5}, {-.5, -.8660254}, {0, -1}, {.5, -.8660254}, {.8660254, -.5}}; for (auto &e : RING) { const double f = far(x + e[0] * q, y + e[1] * q); nx += e[0] * f; ny += e[1] * f; } const double l = std::max(1e-9, std::hypot(nx, ny)); nx /= l; ny /= l;
                    float p0, p1 = 0;
                    if (b.tint) { p0 = float(col ? b.cu : b.cy); p1 = float(b.cv); }
                    else { const double in = 1.5, su = std::max(b.box[0] + 0.5, std::min(b.box[2] - 0.5, x - nx * in)), sv = std::max(b.box[1] + 0.5, std::min(b.box[3] - 0.5, y - ny * in)); if (col) { p0 = pick(s.u, s.w / 2, s.h / 2, su / 2 - 0.5, sv / 2 - 0.5); p1 = pick(s.v, s.w / 2, s.h / 2, su / 2 - 0.5, sv / 2 - 0.5); } else p0 = pick(s.y, s.w, s.h, su - 0.5, sv - 0.5); }
                    // 板の上での向きに直してから、光との角度を見る
                    double fx = b.skew[0] * nx + b.skew[2] * ny, fy = b.skew[1] * nx + b.skew[3] * ny; const double f = std::max(1e-12, std::hypot(fx, fy)); lit(p0, p1, col, float((fx * b.light[0] + fy * b.light[1]) / f));
                    const float w2 = (1 - a) * k, all = a + w2; c0 = (c0 * a + p0 * w2) / all; c1 = (c1 * a + p1 * w2) / all; a = all;
                }
            }
        }
        if (a <= 0) return false; out[0] = c0; out[1] = c1; cover = a; return true;
    }
    void lit(float &p, float &q, bool col, float dot) const {
        const float k = float(1 - b.shade) + float(b.shade) * std::max(0.f, std::min(1.f, dot * 1.15f)); if (col) { p = 128 + (p - 128) * k; q = 128 + (q - 128) * k; } else p = 16 + (p - 16) * k;
    }
};
}
void kp_field(const uint8_t *a, int w, int h, int k, double level, float *out, int ew, int eh) {
    const size_t n = size_t(ew) * eh; std::vector<float> in(n); const float far = 1e10f, L = float(level);
    for (int y = 0; y < eh; y++) for (int x = 0; x < ew; x++) {
        int sum = 0; for (int j = 0; j < k; j++) for (int i = 0; i < k; i++) { const int X = (x - 2) * k + i, Y = (y - 2) * k + j; if (X >= 0 && Y >= 0 && X < w && Y < h) sum += a[size_t(Y) * w + X]; }
        float v = float(sum) / float(255 * k * k); v = v < L ? v / L * 0.5f : 0.5f + (v - L) / (1 - L) * 0.5f;
        const size_t i = size_t(y) * ew + x; out[i] = v >= 0.999f ? 0 : v <= 0.001f ? far : std::max(0.f, 0.5f - v) * std::max(0.f, 0.5f - v); in[i] = v <= 0.001f ? 0 : v >= 0.999f ? far : std::max(0.f, v - 0.5f) * std::max(0.f, v - 0.5f);
    }
    const size_t m = size_t(std::max(ew, eh)) + 2; std::vector<float> g(m), z(m); std::vector<int> v(m);
    for (float *f : {out, in.data()}) { for (int x = 0; x < ew; x++) reach(f + x, eh, ew, g, z, v); for (int y = 0; y < eh; y++) reach(f + size_t(y) * ew, ew, 1, g, z, v); }
    for (size_t i = 0; i < n; i++) out[i] = std::sqrt(out[i]) - std::sqrt(in[i]);
}
void kp_solid(kp_image d, kp_image s, const kp_block *b, int index, int count) {
    const Solid k(s, *b, d.w, d.h); const int r0 = b->area[1] / 2, r1 = b->area[3] / 2, a = r0 + (r1 - r0) * index / count, e = r0 + (r1 - r0) * (index + 1) / count; float p[2], c;
    for (int y = a * 2; y < e * 2; y++) { uint8_t *o = d.y + size_t(y) * d.w; for (int x = b->area[0]; x < b->area[2]; x++) {
        if (!k.at(x + 0.5, y + 0.5, false, p, c)) continue;
        int t = int(p[0] + 0.5f); const int was = o[x]; if (b->blend) { const int q = std::max(0, was - 16), r = std::max(0, t - 16); t = std::min(255, 16 + (b->blend == 1 ? std::min(239, q + r) : b->blend == 2 ? q * r / 219 : q + r - q * r / 219)); }
        const float w = c * float(b->opacity); o[x] = uint8_t(float(was) * (1 - w) + float(t) * w + 0.5f);
    } }
    for (int y = a; y < e; y++) { const size_t row = size_t(y) * (d.w / 2); for (int x = b->area[0] / 2; x < b->area[2] / 2; x++) {
        if (!k.at(x * 2 + 1, y * 2 + 1, true, p, c)) continue;
        const float w = c * float(b->opacity); int n = 0; for (uint8_t *o : {d.u + row + x, d.v + row + x}) { int t = int(p[n++] + 0.5f); const int was = *o; if (b->blend) t = b->blend == 2 ? 128 + ((was - 128) + (t - 128)) / 2 : std::max(0, std::min(255, was + t - 128)); *o = uint8_t(float(was) * (1 - w) + float(t) * w + 0.5f); }
    } }
}

namespace {
const int SMEAR = 8;                // 1回に混ぜる点の数。2回で64点ぶんになめらかになる
/// 外にはみ出した所は、鏡のように折り返す
inline float fold(float v, float n) { if (v >= 0 && v <= n) return v; v = std::fabs(v); float t = 2 * n; if (v > t) v = std::fmod(v, t); return v > n ? t - v : v; }
void bend(const uint8_t *s, uint8_t *d, int w, int h, double cx, double cy, double unit, const kp_warp &k, const std::vector<float> &table, float per, int step, bool color, int from, int to) {
    const bool smear = kp_smears(&k) != 0; const int n = smear ? SMEAR : 1;
    float co[SMEAR], si[SMEAR], q[SMEAR];
    for (int i = 0; i < n; i++) {
        double u = smear ? (step == 0 ? double(i) / (SMEAR * SMEAR) : double(i) / SMEAR) : 0, a = (step == 0 ? k.turn : 0) + k.swirl * u;
        q[i] = float(std::exp(-k.blur * u)); co[i] = float(std::cos(a)); si[i] = float(std::sin(a));
    }
    const float mx = float(w - 1), my = float(h - 1), X = float(cx * w - 0.5), Y = float(cy * h - 0.5), inv = float(1 / unit), gain = step == 0 ? float(k.gain) : 1.f, zero = color ? 128.f : 16.f; const int last = int(table.size()) - 2;
    for (int y = from; y < to; y++) {
        uint8_t *o = d + size_t(y) * w; const float py = float(y) - Y;
        for (int x = 0; x < w; x++) {
            const float px = float(x) - X, r = step == 0 ? std::sqrt(px * px + py * py) * inv : 0; float sum = 0;
            for (int i = 0; i < n; i++) {
                float f = q[i];
                if (step == 0) { float t = r * q[i] * per; int j = std::min(last, int(t)); f *= table[size_t(j)] + (table[size_t(j) + 1] - table[size_t(j)]) * std::min(1.f, t - float(j)); }
                float u = fold(X + (px * co[i] - py * si[i]) * f, mx), v = fold(Y + (px * si[i] + py * co[i]) * f, my);
                int a = std::min(w - 2, int(u)), b = std::min(h - 2, int(v)); float fx = u - float(a), fy = v - float(b);
                const uint8_t *p = s + size_t(b) * w + a;
                float g = float(p[0]) + (float(p[1]) - float(p[0])) * fx, e = float(p[w]) + (float(p[w + 1]) - float(p[w])) * fx;
                sum += g + (e - g) * fy;
            }
            o[x] = uint8_t(std::max(0.f, std::min(255.f, (sum / float(n) - zero) * gain + zero + 0.5f)));
        }
    }
}
}
int kp_smears(const kp_warp *k) { return k->blur > 0.004 || std::fabs(k->swirl) > 0.002; }
void kp_bend(kp_image s, const kp_warp *k, int step, kp_image d, int index, int count) {
    if (d.w < 4 || d.h < 4) return;
    // 距離ごとの縮み方を、先に表にしておく
    std::vector<float> t(2050); const float per = 1024;
    for (size_t i = 0; i < t.size(); i++) { double r = double(i) / per, a = k->lens * r; t[i] = float((a > 1e-4 ? std::atan(a) / a : 1.0) * k->shrink); }
    const double unit = std::hypot(double(d.w), double(d.h)) / 2 / 1.147; const int a = d.h / 2 * index / count, b = d.h / 2 * (index + 1) / count;
    bend(s.y, d.y, d.w, d.h, k->cx, k->cy, unit, *k, t, per, step, false, a * 2, b * 2);
    bend(s.u, d.u, d.w / 2, d.h / 2, k->cx, k->cy, unit / 2, *k, t, per, step, true, a, b);
    bend(s.v, d.v, d.w / 2, d.h / 2, k->cx, k->cy, unit / 2, *k, t, per, step, true, a, b);
}

void kp_glitch(kp_image s, const float *rows, int count, const float *cells, int across, int down, const float *tint, kp_image d, int index, int parts) {
    const int w = d.w, h = d.h, hw = w / 2, from = h / 2 * index / parts, to = h / 2 * (index + 1) / parts;
    const size_t hn = size_t(hw); std::vector<int> pu(hn, 0), pv(hn, 0), at[3]; for (auto &a : at) a.resize(size_t(w));
    auto wrap = [w](int v) { v %= w; return v < 0 ? v + w : v; };
    auto byte = [](int v) { return uint8_t(v < 0 ? 0 : v > 255 ? 255 : v); };
    for (int p = from; p < to; p++) {
        std::fill(pu.begin(), pu.end(), 0); std::fill(pv.begin(), pv.end(), 0);
        for (int y = p * 2; y < p * 2 + 2; y++) {
            const float row = rows[std::min(count - 1, int((double(y) + 0.5) * count / h))], *cell = cells + size_t(std::min(down - 1, y * down / h)) * across;
            for (int c = 0; c < 3; c++) {
                // 先に帯をずらし、その絵を色ごとにずらす。小さいずれは端で折り返すので、色のずれた分だけ端にまっすぐな帯が出る
                int x = wrap(-int(std::lround(tint[c] * float(w)))), left = w;
                while (left > 0) {
                    const int k = std::min(across - 1, x * across / w), end = k == across - 1 ? w : std::max(x + 1, (w * (k + 1) + across - 1) / across), n = std::min(left, end - x), o = w - left;
                    const float f = row + cell[k]; const int m = int(std::lround(f * float(w))); const bool turn = std::fabs(f) < 0.09f;
                    for (int i = 0; i < n; i++) { int q = x + i - m; if (q < 0) q = turn ? std::min(w - 1, -q) : wrap(q); else if (q >= w) q = turn ? std::max(0, 2 * (w - 1) - q) : wrap(q); at[c][size_t(o + i)] = q; }
                    x += n; if (x >= w) x = 0; left -= n;
                }
            }
            const uint8_t *Y = s.y + size_t(y) * w, *U = s.u + size_t(p) * hw, *V = s.v + size_t(p) * hw; uint8_t *o = d.y + size_t(y) * w;
            for (int x = 0; x < w; x++) {
                int r = at[0][size_t(x)], g = at[1][size_t(x)], b = at[2][size_t(x)];
                // 色ごとに別の場所から取り、RGBに直してから混ぜる（1を1024とした整数）
                int R = (Y[r] - 16) * 1192 + 1836 * (V[r / 2] - 128), G = (Y[g] - 16) * 1192 - 218 * (U[g / 2] - 128) - 546 * (V[g / 2] - 128), B = (Y[b] - 16) * 1192 + 2163 * (U[b / 2] - 128);
                const int top = 255 * 1024; R = std::max(0, std::min(top, R)) >> 4; G = std::max(0, std::min(top, G)) >> 4; B = std::max(0, std::min(top, B)) >> 4;
                o[x] = byte(16 + ((R * 187 + G * 629 + B * 63 + 32768) >> 16));
                pu[size_t(x / 2)] += -R * 103 - G * 347 + B * 450; pv[size_t(x / 2)] += R * 450 - G * 409 - B * 41;
            }
        }
        for (int x = 0; x < hw; x++) { d.u[size_t(p) * hw + x] = byte(128 + ((pu[size_t(x)] + 131072) >> 18)); d.v[size_t(p) * hw + x] = byte(128 + ((pv[size_t(x)] + 131072) >> 18)); }
    }
}

void kp_slide(kp_image s, double shift, double spread, const float *tint, kp_image d, int index, int parts) {
    const int w = d.w, h = d.h, hw = w / 2, from = h / 2 * index / parts, to = h / 2 * (index + 1) / parts, n = std::max(1, std::min(w, int(std::lround(spread * w)))); if (w < 4) return;
    const double go = std::max(-4.0, std::min(4.0, shift)) * w - n / 2; const int base = int(std::floor(go)); const int64_t f = int64_t((go - base) * 256);
    int off[3], low = 0, top = 0; for (int c = 0; c < 3; c++) { off[c] = -int(std::lround(std::max(-1.f, std::min(1.f, tint[c])) * float(w))); low = std::min(low, off[c]); top = std::max(top, off[c]); }
    const size_t m = size_t(w + n + 1 + top - low); std::vector<int> at(m); std::vector<int64_t> sum[3]; for (auto &q : sum) q.resize(m + 1); std::vector<int> pu(size_t(hw) + 1), pv(size_t(hw) + 1);
    for (size_t i = 0; i < m; i++) { int q = int(i) + base + low, t = 2 * w; q %= t; if (q < 0) q += t; at[i] = q < w ? q : t - 1 - q; }
    auto byte = [](int64_t v) { return uint8_t(v < 0 ? 0 : v > 255 ? 255 : v); }; const int64_t div = int64_t(n) * 256;
    for (int p = from; p < to; p++) {
        std::fill(pu.begin(), pu.end(), 0); std::fill(pv.begin(), pv.end(), 0);
        for (int y = p * 2; y < p * 2 + 2; y++) {
            const uint8_t *Y = s.y + size_t(y) * w, *U = s.u + size_t(p) * hw, *V = s.v + size_t(p) * hw; uint8_t *o = d.y + size_t(y) * w; const int top8 = 255 * 1024;
            for (size_t i = 0; i < m; i++) {
                const int x = at[i], c = std::min(hw - 1, x / 2), l = (Y[x] - 16) * 1192, a = U[c] - 128, b = V[c] - 128;
                const int R = l + 1836 * b, G = l - 218 * a - 546 * b, B = l + 2163 * a;
                sum[0][i + 1] = sum[0][i] + (std::max(0, std::min(top8, R)) >> 4); sum[1][i + 1] = sum[1][i] + (std::max(0, std::min(top8, G)) >> 4); sum[2][i + 1] = sum[2][i] + (std::max(0, std::min(top8, B)) >> 4);
            }
            for (int x = 0; x < w; x++) {
                int64_t c[3]; for (int k = 0; k < 3; k++) { const int64_t *q = sum[k].data() + x + off[k] - low; c[k] = ((q[n] - q[0]) * (256 - f) + (q[n + 1] - q[1]) * f) / div; }
                o[x] = byte(16 + ((c[0] * 187 + c[1] * 629 + c[2] * 63 + 32768) >> 16));
                pu[size_t(x / 2)] += int(-c[0] * 103 - c[1] * 347 + c[2] * 450); pv[size_t(x / 2)] += int(c[0] * 450 - c[1] * 409 - c[2] * 41);
            }
        }
        for (int x = 0; x < hw; x++) { d.u[size_t(p) * hw + x] = byte(128 + ((pu[size_t(x)] + 131072) >> 18)); d.v[size_t(p) * hw + x] = byte(128 + ((pv[size_t(x)] + 131072) >> 18)); }
    }
}
void kp_patch(kp_image d, double x0, double y0, double x1, double y1, int y, int u, int v) {
    auto in = [](double t, int n) { return std::max(0, std::min(n, int(std::lround(t * n)))); };
    const int a = in(x0, d.w), b = in(x1, d.w), c = in(y0, d.h), e = std::max(in(y1, d.h), std::min(d.h, c + 1)); if (b <= a) return;
    for (int j = c; j < e; j++) memset(d.y + size_t(j) * d.w + a, y, size_t(b - a));
    const int p = a / 2, q = std::min(d.w / 2, (b + 1) / 2); for (int j = c / 2; j < std::min(d.h / 2, (e + 1) / 2); j++) { memset(d.u + size_t(j) * (d.w / 2) + p, u, size_t(q - p)); memset(d.v + size_t(j) * (d.w / 2) + p, v, size_t(q - p)); }
}
void kp_streak(kp_image d, double x0, double y0, double x1, double y1) {
    auto pull = [&](uint8_t *p, int w, int h) { const int a = std::max(0, std::min(w - 1, int(x0 * w))), b = std::max(a, std::min(w, int(x1 * w))), c = std::max(0, int(y0 * h)), e = std::min(h, std::max(c + 1, int(y1 * h))); for (int y = c; y < e; y++) memset(p + size_t(y) * w + a, p[size_t(y) * w + a], size_t(b - a)); };
    pull(d.y, d.w, d.h); pull(d.u, d.w / 2, d.h / 2); pull(d.v, d.w / 2, d.h / 2);
}

void kv_dot(const float *a, const float *b, int n, float *o) { float s[8] = {0}; int i = 0; for (; i + 8 <= n; i += 8) for (int k = 0; k < 8; k++) s[k] += a[i + k] * b[i + k]; float t = 0; for (int k = 0; k < 8; k++) t += s[k]; for (; i < n; i++) t += a[i] * b[i]; *o = t; }

void kp_rgba(kp_image s, uint8_t *out, int stride) {
    auto c = [](int v) { return uint8_t(v < 0 ? 0 : v > (255 << 16) + 65535 ? 255 : v >> 16); };
    for (int y = 0; y < s.h; y++) {
        const uint8_t *l = s.y + size_t(y) * s.w, *u = s.u + size_t(y / 2) * (s.w / 2), *v = s.v + size_t(y / 2) * (s.w / 2); uint8_t *o = out + size_t(y) * stride;
        for (int x = 0; x < s.w; x++, o += 4) {
            int a = (l[x] - 16) * 76309 + 32768, p = u[x / 2] - 128, q = v[x / 2] - 128;
            o[0] = c(a + 117489 * q); o[1] = c(a - 13975 * p - 34925 * q); o[2] = c(a + 138438 * p); o[3] = 255;
        }
    }
}
void kp_nv12(kp_image s, uint8_t *y, int ys, uint8_t *uv, int uvs) {
    for (int i = 0; i < s.h; i++) memcpy(y + size_t(i) * ys, s.y + size_t(i) * s.w, size_t(s.w));
    for (int i = 0; i < s.h / 2; i++) { const uint8_t *u = s.u + size_t(i) * (s.w / 2), *v = s.v + size_t(i) * (s.w / 2); uint8_t *o = uv + size_t(i) * uvs; for (int x = 0; x < s.w / 2; x++) { o[2 * x] = u[x]; o[2 * x + 1] = v[x]; } }
}

void kp_alpha(const uint8_t *p, int stride, kp_image d) {
    const int w = d.w, h = d.h, hw = w / 2; uint8_t *half = d.a + size_t(w) * h;
    // 透明な所にも近くの色を入れておき、縁が黒ずまないようにする
    auto luma = [](double r, double g, double b, double a) { return 16 + 219 * (0.2126 * r + 0.7152 * g + 0.0722 * b) / a; };
    auto byte = [](double v) { return uint8_t(std::max(0.0, std::min(255.0, v + 0.5))); };
    for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) {
        const uint8_t *q = p + size_t(y) * stride + x * 4; d.a[size_t(y) * w + x] = q[3];
        double r = q[0], g = q[1], b = q[2], a = q[3];
        if (q[3] < 255 && q[3] < 32) for (int j = std::max(0, y - 1); j <= std::min(h - 1, y + 1); j++) for (int i = std::max(0, x - 1); i <= std::min(w - 1, x + 1); i++) { const uint8_t *n = p + size_t(j) * stride + i * 4; r += n[0]; g += n[1]; b += n[2]; a += n[3]; }
        d.y[size_t(y) * w + x] = a > 0 ? byte(luma(r, g, b, a)) : 16;
    }
    for (int y = 0; y < h / 2; y++) for (int x = 0; x < hw; x++) {
        double r = 0, g = 0, b = 0, a = 0; int own = 0;
        for (int j = 0; j < 2; j++) for (int i = 0; i < 2; i++) { const uint8_t *n = p + size_t(y * 2 + j) * stride + (x * 2 + i) * 4; r += n[0]; g += n[1]; b += n[2]; a += n[3]; own += n[3]; }
        if (own < 128) for (int j = std::max(0, y * 2 - 2); j < std::min(h, y * 2 + 4); j++) for (int i = std::max(0, x * 2 - 2); i < std::min(w, x * 2 + 4); i++) { const uint8_t *n = p + size_t(j) * stride + i * 4; r += n[0]; g += n[1]; b += n[2]; a += n[3]; }
        size_t k = size_t(y) * hw + x; half[k] = uint8_t((own + 2) / 4);
        if (a > 0) { double l = 0.2126 * r + 0.7152 * g + 0.0722 * b; d.u[k] = byte(128 + 224 * (b - l) / 1.8556 / a); d.v[k] = byte(128 + 224 * (r - l) / 1.5748 / a); } else d.u[k] = d.v[k] = 128;
    }
}

void kp_matte(kp_image s, kp_image o, uint8_t *out, int stride, int mult) {
    for (int y = 0; y < s.h; y++) {
        const size_t c = size_t(y / 2) * (s.w / 2); const uint8_t *l = s.y + size_t(y) * s.w, *m = o.y + size_t(y) * s.w; uint8_t *q = out + size_t(y) * stride;
        for (int x = 0; x < s.w; x++, q += 4) {
            const float a = std::max(0.f, std::min(1.f, 1 - float(int(m[x]) - int(l[x])) / 219)), Y = float(l[x] - 16) / 219, u = float(s.u[c + x / 2] - 128) / 224, v = float(s.v[c + x / 2] - 128) / 224;
            if (a < 0.004f) { q[0] = q[1] = q[2] = q[3] = 0; continue; }
            const float k = mult ? 255 : 255 / a, top = mult ? a * 255 : 255; auto b = [&](float t) { return uint8_t(std::max(0.f, std::min(top, t * k)) + 0.5f); };
            q[0] = b(Y + 1.5748f * v); q[1] = b(Y - 0.187324f * u - 0.468124f * v); q[2] = b(Y + 1.8556f * u); q[3] = uint8_t(a * 255 + 0.5f);
        }
    }
}
void kp_checker(kp_image d, int n) {
    n = std::max(2, n); for (int y = 0; y < d.h; y++) for (int x = 0; x < d.w; x++) d.y[size_t(y) * d.w + x] = (x / n + y / n) & 1 ? 90 : 62;
    memset(d.u, 128, size_t(d.w) * d.h / 4); memset(d.v, 128, size_t(d.w) * d.h / 4);
}
void kp_import4(const uint8_t *p, int stride, int w, int h, int k, int turn, int straight, kp_image d) {
    int a = std::max(2, (w >> k) & ~1), b = std::max(2, (h >> k) & ~1); while (k > 0 && ((a << k) > w || (b << k) > h)) k--;
    const int n = 1 << k, half = (1 << (2 * k)) >> 1; std::vector<uint8_t> t(size_t(d.w) * d.h * 4);
    for (int y = 0; y < b; y++) for (int x = 0; x < a; x++) {
        uint32_t s[4] = {0, 0, 0, 0};
        for (int j = 0; j < n; j++) { const uint8_t *q = p + size_t(std::min(h - 1, y * n + j)) * stride; for (int i = 0; i < n; i++) { const uint8_t *c = q + std::min(w - 1, x * n + i) * 4; const uint32_t A = c[3]; for (int e = 0; e < 3; e++) s[e] += straight ? (c[2 - e] * A + 127) / 255 : c[2 - e]; s[3] += A; } }
        int u = x, v = y; switch (turn & 3) { case 1: u = b - 1 - y; v = x; break; case 2: u = a - 1 - x; v = b - 1 - y; break; case 3: u = y; v = a - 1 - x; break; default: break; }
        if (u < d.w && v < d.h) for (int e = 0; e < 4; e++) t[(size_t(v) * d.w + u) * 4 + e] = uint8_t((s[e] + half) >> (2 * k));
    }
    kp_alpha(t.data(), d.w * 4, d);
}

namespace {
/// 幅 2r+1 の平均を3回かける（なめらかなぼかしに近い）
void box3(std::vector<float> &p, int w, int h, int r) {
    if (r < 1) return;
    std::vector<float> t(p.size()), sum(size_t(w), 0.f); const float g = 1.f / float(2 * r + 1);
    for (int n = 0; n < 3; n++) {
        for (int y = 0; y < h; y++) { const float *a = &p[size_t(y) * w]; float *o = &t[size_t(y) * w]; double s = 0;
            for (int i = -r; i <= r; i++) s += a[std::max(0, std::min(w - 1, i))];
            for (int x = 0; x < w; x++) { o[x] = float(s) * g; s += a[std::min(w - 1, x + r + 1)] - a[std::max(0, x - r)]; } }
        std::fill(sum.begin(), sum.end(), 0.f);
        for (int i = -r; i <= r; i++) { const float *a = &t[size_t(std::max(0, std::min(h - 1, i))) * w]; for (int x = 0; x < w; x++) sum[x] += a[x]; }
        for (int y = 0; y < h; y++) { float *o = &p[size_t(y) * w]; const float *in = &t[size_t(std::min(h - 1, y + r + 1)) * w], *out = &t[size_t(std::max(0, y - r)) * w];
            for (int x = 0; x < w; x++) { o[x] = sum[x] * g; sum[x] += in[x] - out[x]; } }
    }
}
void soften(uint8_t *v, uint8_t *a, int w, int h, int r, int zero) {
    size_t n = size_t(w) * h; std::vector<float> p(n);
    if (!a) { for (size_t i = 0; i < n; i++) p[i] = v[i]; box3(p, w, h, r); for (size_t i = 0; i < n; i++) v[i] = uint8_t(std::max(0.f, std::min(255.f, p[i] + 0.5f))); return; }
    std::vector<float> q(n); for (size_t i = 0; i < n; i++) { q[i] = a[i]; p[i] = (float(v[i]) - zero) * a[i]; }
    box3(p, w, h, r); box3(q, w, h, r);
    for (size_t i = 0; i < n; i++) v[i] = uint8_t(std::max(0.f, std::min(255.f, q[i] > 0.5f ? p[i] / q[i] + zero + 0.5f : float(v[i]))));
}
void blocks(uint8_t *v, int w, int h, int n) {
    for (int y = 0; y < h; y += n) for (int x = 0; x < w; x += n) { int b = std::min(h, y + n), r = std::min(w, x + n); uint64_t s = 0;
        for (int j = y; j < b; j++) for (int i = x; i < r; i++) s += v[size_t(j) * w + i];
        uint8_t m = uint8_t(s / uint64_t((b - y) * (r - x))); for (int j = y; j < b; j++) memset(v + size_t(j) * w + x, m, size_t(r - x)); }
}
}
void kp_paint(kp_image s, const kp_look *k, kp_image d) {
    const int w = s.w, h = s.h, hw = w / 2, hh = h / 2; const size_t n = size_t(w) * h, q = n / 4;
    auto byte = [](double v) { return uint8_t(std::max(0.0, std::min(255.0, v + 0.5))); };
    if (d.a) { if (s.a) memcpy(d.a, s.a, n + q); else memset(d.a, 255, n + q); }
    if (k->key && d.a) {
        uint8_t *ha = d.a + n;
        for (int y = 0; y < hh; y++) for (int x = 0; x < hw; x++) { size_t i = size_t(y) * hw + x;
            double u = (s.u[i] - 128) / 224.0 - k->ku, v = (s.v[i] - 128) / 224.0 - k->kv, e = std::max(0.0, std::min(1.0, (std::sqrt(u * u + v * v) - k->range) / k->soft));
            int m = int(e * 256); ha[i] = uint8_t(ha[i] * m >> 8);
            for (int j = 0; j < 2; j++) for (int t = 0; t < 2; t++) { uint8_t &p = d.a[size_t(y * 2 + j) * w + x * 2 + t]; p = uint8_t(p * m >> 8); } }
    }
    uint8_t lut[256]; double val[256];
    for (int i = 0; i < 256; i++) { double v = ((i - 16) / 219.0 - 0.5) * k->contrast + 0.5 + k->bright; val[i] = std::max(0.0, std::min(1.05, v)); lut[i] = byte(16 + 219 * v * (k->mono ? k->ty : 1)); }
    if (k->mono) for (int y = 0; y < hh; y++) for (int x = 0; x < hw; x++) { const uint8_t *p = s.y + size_t(y * 2) * w + x * 2; double v = (val[p[0]] + val[p[1]] + val[p[w]] + val[p[w + 1]]) / 4; size_t i = size_t(y) * hw + x; d.u[i] = byte(128 + 224 * k->tu * v); d.v[i] = byte(128 + 224 * k->tv * v); }
    else { const float c = float(std::cos(k->hue) * k->saturation * k->contrast), z = float(std::sin(k->hue) * k->saturation * k->contrast);
        for (size_t i = 0; i < q; i++) { float u = float(s.u[i]) - 128, v = float(s.v[i]) - 128; d.u[i] = uint8_t(std::max(0.f, std::min(255.f, 128.5f + u * c - v * z))); d.v[i] = uint8_t(std::max(0.f, std::min(255.f, 128.5f + u * z + v * c))); } }
    for (size_t i = 0; i < n; i++) d.y[i] = lut[s.y[i]];
    if (k->mosaic >= 2) { int m = k->mosaic, c = std::max(1, m / 2); m = c * 2; blocks(d.y, w, h, m); blocks(d.u, hw, hh, c); blocks(d.v, hw, hh, c); if (d.a) { blocks(d.a, w, h, m); blocks(d.a + n, hw, hh, c); } }
    if (k->blur >= 1) {
        int r = std::min(k->blur, std::max(1, std::min(w, h) / 2)), c = std::max(1, r / 2);
        soften(d.y, d.a, w, h, r, 16); soften(d.u, d.a ? d.a + n : nullptr, hw, hh, c, 128); soften(d.v, d.a ? d.a + n : nullptr, hw, hh, c, 128);
        if (d.a) { soften(d.a, nullptr, w, h, r, 0); soften(d.a + n, nullptr, hw, hh, c, 0); }
    }
}
