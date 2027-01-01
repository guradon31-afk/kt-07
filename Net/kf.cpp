#include "include/kf.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <functional>
#include <thread>
#include <vector>

// 絵に重ねがけする効果。色は透明度を掛けた小数のRGBAで持つ
namespace {
const double PI = 3.14159265358979323846;
struct Px { float r, g, b, a; };
inline Px operator+(Px p, Px q) { return {p.r + q.r, p.g + q.g, p.b + q.b, p.a + q.a}; }
inline Px operator-(Px p, Px q) { return {p.r - q.r, p.g - q.g, p.b - q.b, p.a - q.a}; }
inline Px operator*(Px p, float k) { return {p.r * k, p.g * k, p.b * k, p.a * k}; }
inline float luma(Px p) { return 0.299f * p.r + 0.587f * p.g + 0.114f * p.b; }
inline float unit1(float v) { return v < 0 ? 0 : v > 1 ? 1 : v; }

/// 行をいくつかに分けて同時に計算する
template <class F> void rows(int n, F f) {
    const int k = n < 64 ? 1 : std::max(1, std::min(6, int(std::thread::hardware_concurrency())));
    if (k == 1) { f(0, n); return; }
    std::vector<std::thread> all;
    for (int i = 1; i < k; i++) all.emplace_back([=, &f] { f(n * i / k, n * (i + 1) / k); });
    f(0, n / k);
    for (auto &t : all) t.join();
}

struct Pic {
    int w = 0, h = 0; double ox = 0, oy = 0; std::vector<Px> p;
    Pic() {}
    Pic(int w, int h) : w(w), h(h), p(size_t(w) * h, Px{0, 0, 0, 0}) {}
    Px *row(int y) { return &p[size_t(y) * w]; }
    const Px *row(int y) const { return &p[size_t(y) * w]; }
    Px get(int x, int y) const { return x < 0 || y < 0 || x >= w || y >= h ? Px{0, 0, 0, 0} : p[size_t(y) * w + x]; }
    /// 画素の中心を整数とした位置の色。外は透明
    Px at(float x, float y) const {
        if (x <= -1 || y <= -1 || x >= float(w) || y >= float(h) || x != x || y != y) return {0, 0, 0, 0};
        const int a = int(std::floor(x)), b = int(std::floor(y)); const float u = x - float(a), v = y - float(b);
        return (get(a, b) * (1 - u) + get(a + 1, b) * u) * (1 - v) + (get(a, b + 1) * (1 - u) + get(a + 1, b + 1) * u) * v;
    }
};
struct Work { Pic i; double unit; int limit; };

/// まわりに透明な余白を足す
void grow(Work &k, int x, int y) {
    x = std::max(0, std::min(x, (k.limit - k.i.w) / 2)); y = std::max(0, std::min(y, (k.limit - k.i.h) / 2));
    if (!x && !y) return;
    Pic o(k.i.w + 2 * x, k.i.h + 2 * y); o.ox = k.i.ox + x; o.oy = k.i.oy + y;
    for (int j = 0; j < k.i.h; j++) memcpy(o.row(j + y) + x, k.i.row(j), sizeof(Px) * size_t(k.i.w));
    k.i = std::move(o);
}
/// 幅 size（小数でもよい）の平均。外は透明とする
void boxX(Pic &i, double size) {
    if (size <= 1) return;
    const int k = int((size - 1) / 2); const float f = float((size - 1) / 2 - k), g = float(1 / size); const int w = i.w;
    rows(i.h, [&](int a, int b) { std::vector<Px> t(size_t(w) + 2 * k + 4, Px{0, 0, 0, 0});
        for (int y = a; y < b; y++) { Px *r = i.row(y); std::copy(r, r + w, t.begin() + k + 2); double s[4] = {0, 0, 0, 0};
            const Px *c = &t[size_t(k) + 2];
            for (int j = -k; j <= k; j++) if (j < w + k + 2) { s[0] += c[j].r; s[1] += c[j].g; s[2] += c[j].b; s[3] += c[j].a; }
            for (int x = 0; x < w; x++) {
                const Px e = (c[x - k - 1] + c[x + k + 1]) * f; r[x] = Px{float(s[0]) + e.r, float(s[1]) + e.g, float(s[2]) + e.b, float(s[3]) + e.a} * g;
                const Px d = c[x + k + 1] - c[x - k]; s[0] += d.r; s[1] += d.g; s[2] += d.b; s[3] += d.a; } } });
}
void boxY(Pic &i, double size) {
    if (size <= 1) return;
    const int k = int((size - 1) / 2), w = i.w, h = i.h; const float f = float((size - 1) / 2 - k), g = float(1 / size); const Pic o = i;
    rows(w, [&](int a, int b) { const size_t n = size_t(b - a); std::vector<double> s(n * 4, 0.0); const std::vector<Px> none(size_t(w), Px{0, 0, 0, 0});
        auto line = [&](int y) { return y < 0 || y >= h ? none.data() : o.row(y); };
        auto add = [&](const Px *p, double q) { for (size_t x = 0; x < n; x++) { const Px &c = p[size_t(a) + x]; s[x * 4] += c.r * q; s[x * 4 + 1] += c.g * q; s[x * 4 + 2] += c.b * q; s[x * 4 + 3] += c.a * q; } };
        for (int j = 0; j <= std::min(k, h - 1); j++) add(o.row(j), 1);
        for (int y = 0; y < h; y++) { const Px *up = line(y - k - 1), *dn = line(y + k + 1); Px *r = i.row(y) + a;
            for (size_t x = 0; x < n; x++) { const Px e = (up[size_t(a) + x] + dn[size_t(a) + x]) * f; r[x] = Px{float(s[x * 4]) + e.r, float(s[x * 4 + 1]) + e.g, float(s[x * 4 + 2]) + e.b, float(s[x * 4 + 3]) + e.a} * g; }
            add(line(y + k + 1), 1); add(line(y - k), -1); } });
}
/// 中心ほど重い、山形のぼかし。届く距離は r
void soft(Pic &i, double rx, double ry) { boxX(i, rx + 1); boxX(i, rx); boxY(i, ry + 1); boxY(i, ry); }
template <class F> void each(Pic &i, F f) { rows(i.h, [&](int a, int b) { for (int y = a; y < b; y++) { Px *r = i.row(y); for (int x = 0; x < i.w; x++) f(r[x], x, y); } }); }
/// 縦横比（-100〜100）で、片方の範囲を縮める
void ratio(double v, double &x, double &y) { if (v > 0) y *= 1 - v / 100; else x *= 1 + v / 100; }
/// 透明度を外した色
inline Px bare(Px p) { const float k = p.a > 1e-4f ? 1 / p.a : 0; return {p.r * k, p.g * k, p.b * k, p.a}; }

/// 明るい所だけを取り出す
Pic bright(const Pic &i, double low, const kf_step &s) {
    Pic o = i; const float t = float(low);
    each(o, [&](Px &p, int, int) { const float y = luma(p), d = std::max(0.f, y - t); if (d <= 0) { p = {0, 0, 0, 0}; return; }
        if (s.tinted) p = {d * float(s.tint[0]), d * float(s.tint[1]), d * float(s.tint[2]), d}; else { const float k = d / std::max(1e-4f, y); p = {p.r * k, p.g * k, p.b * k, d}; } });
    return o;
}
/// 光を足す。透明な所では、光の明るさがそのまま濃さになる
void lay(Pic &i, const Pic &l, float k) {
    each(i, [&](Px &p, int x, int y) { const Px &q = l.p[size_t(y) * l.w + x]; p.r += q.r * k; p.g += q.g * k; p.b += q.b * k; p.a = unit1(std::max(p.a, p.a + (1 - p.a) * unit1(std::max(q.r, std::max(q.g, q.b)) * k))); });
}
/// 縦横を 1/k に縮める。光のようになめらかなものは、縮めて計算しても見た目が変わらない
Pic small(const Pic &i, int k) {
    Pic o((i.w + k - 1) / k, (i.h + k - 1) / k);
    each(o, [&](Px &p, int x, int y) { Px s{0, 0, 0, 0}; for (int b = 0; b < k; b++) for (int a = 0; a < k; a++) s = s + i.get(x * k + a, y * k + b); p = s * (1.f / float(k * k)); });
    return o;
}
/// small で縮めたものを元の大きさに戻す
Pic large(const Pic &i, int k, int w, int h) {
    Pic o(w, h); const float g = 1.f / float(k);
    each(o, [&](Px &p, int x, int y) { const float a = std::max(0.f, std::min(float(i.w - 1), (float(x) + 0.5f) * g - 0.5f)), b = std::max(0.f, std::min(float(i.h - 1), (float(y) + 0.5f) * g - 0.5f)); p = i.at(a, b); });
    return o;
}
/// 帯状の平均。(dx,dy)の向きに、両側へ r ずつ。細かい平均をとってから飛び飛びに平均し、点の数を平方根に減らす
Pic streak(const Pic &i, double dx, double dy, double r) {
    const int want = std::max(3, 2 * int(std::ceil(r)) + 1), n = int(std::ceil(std::sqrt(double(want)))), m = (want + n - 1) / n; const double gap = 2 * r / (n * m - 1);
    auto pass = [&](const Pic &q, int count, double by) { Pic o = q; each(o, [&](Px &p, int x, int y) { Px s{0, 0, 0, 0}; for (int j = 0; j < count; j++) { const float d = float((j - (count - 1) / 2.0) * by); s = s + q.at(float(x) + float(dx) * d, float(y) + float(dy) * d); } p = s * (1.f / float(count)); }); return o; };
    return pass(pass(i, n, gap), m, gap * n);
}
/// 中心へ向かう線の上の平均。from は中心からの割合。ここも2回に分ける
Pic rays(const Pic &i, double cx, double cy, double from) {
    from = std::max(0.02, from); const double far = std::hypot(std::max(cx, i.w - cx), std::max(cy, i.h - cy)) * (1 - from); const int n = std::max(2, std::min(16, int(std::ceil(std::sqrt(far))))); const double all = std::log(from);
    auto pass = [&](const Pic &q, double first, double step) { std::vector<float> k(static_cast<size_t>(n)); float sum = 0; for (int j = 0; j < n; j++) { k[size_t(j)] = float(std::exp(first + step * j)); sum += k[size_t(j)]; }
        Pic o = q; each(o, [&](Px &p, int x, int y) { const float dx = float(x - cx), dy = float(y - cy); Px s{0, 0, 0, 0}; for (float f : k) s = s + q.at(float(cx) + dx * f, float(cy) + dy * f) * f; p = s * (1 / sum); }); return o; };
    const double step = all / (n * n); return pass(pass(i, step / 2, step), 0, step * n);
}
/// 円盤の形のぼかし
void disc(Pic &i, double r) {
    const int n = int(std::ceil(r)), w = i.w, h = i.h; const Pic o = i; std::vector<double> half(size_t(2 * n + 1)); double area = 0;
    for (int j = -n; j <= n; j++) { const double q = r * r - double(j) * j; half[size_t(j + n)] = q > 0 ? std::sqrt(q) : -1; if (q > 0) area += 2 * std::sqrt(q) + 1; }
    std::vector<Px> sum(size_t(w + 1) * h); rows(h, [&](int a, int b) { for (int y = a; y < b; y++) { Px s{0, 0, 0, 0}; Px *t = &sum[size_t(y) * (w + 1)]; const Px *c = o.row(y); t[0] = s; for (int x = 0; x < w; x++) { s = s + c[x]; t[x + 1] = s; } } });
    each(i, [&](Px &p, int x, int y) { Px s{0, 0, 0, 0}; for (int j = std::max(-n, -y); j <= std::min(n, h - 1 - y); j++) { const double e = half[size_t(j + n)]; if (e < 0) continue; const int k = int(e); const float f = float(e - k); const Px *t = &sum[size_t(y + j) * (w + 1)];
            s = s + t[std::min(w, x + k + 1)] - t[std::max(0, std::min(w, x - k))]; if (f > 0) s = s + (o.get(x - k - 1, y + j) + o.get(x + k + 1, y + j)) * f; } p = s * float(1 / area); });
}
/// 明るい所ほど強く残るように、指数に直してからぼかす
template <class F> void bold(Pic &i, double power, F blur) {
    if (power <= 0) { blur(i); return; }
    const float k = float(power); Pic l = i;
    each(l, [&](Px &p, int, int) { const Px c = bare(p); const float g = std::exp(k * std::min(1.f, luma(c))) * p.a; p = {c.r * g, c.g * g, c.b * g, g}; });
    blur(l); Pic a = i; blur(a);
    each(i, [&](Px &p, int x, int y) { const Px &q = l.p[size_t(y) * l.w + x]; const float t = a.p[size_t(y) * a.w + x].a, g = q.a > 1e-6f ? t / q.a : 0; p = {q.r * g, q.g * g, q.b * g, t}; });
}
struct Random { uint32_t s; explicit Random(uint32_t v) : s(v * 2654435761u + 12345u) {} float next() { s ^= s << 13; s ^= s >> 17; s ^= s << 5; return float(s & 0xffffff) / 16777216.f; } };
inline float hash(int x, int y, int z, int seed) { uint32_t h = uint32_t(x) * 374761393u + uint32_t(y) * 668265263u + uint32_t(z) * 2147483647u + uint32_t(seed) * 1274126177u; h = (h ^ (h >> 13)) * 1274126177u; h ^= h >> 16; return float(h & 0xffffff) / 16777216.f; }
/// なめらかな乱れ
float cloud(float x, float y, float z, int seed) {
    const int a = int(std::floor(x)), b = int(std::floor(y)), c = int(std::floor(z)); auto s = [](float t) { return t * t * (3 - 2 * t); }; const float u = s(x - float(a)), v = s(y - float(b)), w = s(z - float(c)); float r[2];
    for (int k = 0; k < 2; k++) { const float p = hash(a, b, c + k, seed), q = hash(a + 1, b, c + k, seed), m = hash(a, b + 1, c + k, seed), n = hash(a + 1, b + 1, c + k, seed); r[k] = (p + (q - p) * u) * (1 - v) + (m + (n - m) * u) * v; }
    return r[0] + (r[1] - r[0]) * w;
}
/// 図形の内側なら正、外なら負の距離（おおよそ）。size は全体の幅
float figure(int kind, float x, float y, float size) {
    const float r = size / 2;
    switch (kind) {
    case 0: return 1e6f;
    case 1: return r - std::hypot(x, y);
    case 2: return std::min(r - std::fabs(x), r - std::fabs(y));
    default: { const int n = kind == 3 ? 3 : std::min(8, kind + 1); const float e = r * float(std::cos(PI / n)); float d = 1e6f; for (int i = 0; i < n; i++) { const double a = PI / 2 + PI * (2 * i + 1) / n; d = std::min(d, e - float(x * std::cos(a) - y * std::sin(a))); } return d; }
    }
}

void run(Work &k, const kf_step &s) {
    Pic &i = k.i; const double u = k.unit, *v = s.v; if (i.w < 1 || i.h < 1) return;
    auto mid = [&](double &x, double &y) { x = (i.w - 1) / 2.0; y = (i.h - 1) / 2.0; };
    const Px tint{float(s.tint[0]), float(s.tint[1]), float(s.tint[2]), 1}, other{float(s.other[0]), float(s.other[1]), float(s.other[2]), 1};
    switch (s.kind) {
    case KF_GLOW: case KF_SHINE: {
        // 大きさを半分ずつ変えたぼかしを重ねる。近くは鋭く、遠くはなだらかに光る
        const double r = v[1] * u; const bool star = s.kind == KF_GLOW; Pic l = bright(i, v[2] / 100, s);
        const int pad = int(std::ceil(r)); { Work t{l, u, k.limit}; grow(t, pad, pad); l = std::move(t.i); } grow(k, pad, pad);
        if (v[3] > 0 && star) soft(l, v[3] * u, v[3] * u);
        Pic sum(i.w, i.h); auto add = [&](const Pic &q, float g) { each(sum, [&](Px &p, int x, int y) { p = p + q.p[size_t(y) * q.w + x] * g; }); };
const bool line = star && s.pick > 0; const double gain = star ? (line ? 11.3 : 12.8) : 1.07, reach = star ? (line ? 1.0 : 0.9) : 1.66, drop = star ? (line ? 1.0 : 0.445) : 0.91;
        // 大きいぼかしほど縮めた絵で計算し、細かい絵へ順に引き継ぐ
        struct Level { double q, weight; int n; }; std::vector<Level> levels; double weight = 1;
        for (double q = r * reach; q >= 1; q /= 2, weight *= drop) { int n = 1; while (n < 32 && q / (n * 2) >= 6) n *= 2; levels.push_back({q, weight, n}); }
        int now = levels.empty() ? 1 : levels[0].n; std::vector<Pic> fine; for (int n = 1; n <= now; n *= 2) fine.push_back(n == 1 ? l : small(fine.back(), 2));
        auto at = [&](int n) -> const Pic & { size_t k = 0; while ((1 << k) < n) k++; return fine[k]; }; sum = Pic(at(now).w, at(now).h);
        for (auto &v : levels) {
            while (now > v.n) { now /= 2; sum = large(sum, 2, at(now).w, at(now).h); }
            Pic b = at(now); const double e = v.q / now;
            if (!line) soft(b, e, e);
            else { const double d = std::sqrt(0.5); Pic t(b.w, b.h); auto ray = [&](double x, double y) { const Pic c = streak(b, x, y, e); each(t, [&](Px &p, int x, int y) { p = p + c.p[size_t(y) * c.w + x]; }); };
                if (s.pick != 2) ray(1, 0); if (s.pick == 1 || s.pick == 3) ray(0, 1); if (s.pick == 2 || s.pick == 3) { ray(d, d); ray(d, -d); } b = std::move(t); }
            add(b, float(v.weight));
        }
        while (now > 1) { now /= 2; sum = large(sum, 2, at(now).w, at(now).h); }
        if (s.flag) std::fill(i.p.begin(), i.p.end(), Px{0, 0, 0, 0});
        lay(i, sum, float(v[0] / 100 * gain)); break;
    }
    case KF_FLASH: {
        const double g = v[0] / 100; const int pad = int(std::max(i.w, i.h) * g); grow(k, pad, pad); double cx, cy; mid(cx, cy);
        Pic l = i; if (s.tinted) each(l, [&](Px &p, int, int) { p = tint * luma(p); }); { const int n = std::max(1, (std::max(i.w, i.h) + 479) / 480); Pic t = n > 1 ? small(l, n) : std::move(l); t = rays(t, (cx + v[1] * u + 0.5) / n - 0.5, (cy + v[2] * u + 0.5) / n - 0.5, 1 - std::pow(g, 1.4) * 0.75); l = n > 1 ? large(t, n, i.w, i.h) : std::move(t); }
        if (s.pick == 2) std::fill(i.p.begin(), i.p.end(), Px{0, 0, 0, 0});
        if (s.pick == 1) each(i, [&](Px &p, int x, int y) { p = p + l.p[size_t(y) * l.w + x] * (1 - p.a); }); else lay(i, l, float(std::pow(g, 2.65)));
        break;
    }
    case KF_DIFFUSE: {
        const double r = v[1] * u; grow(k, int(std::ceil(r)), int(std::ceil(r))); Pic l = i; soft(l, r, r); const float g = float(v[0] / 100);
        each(i, [&](Px &p, int x, int y) { Px q = l.p[size_t(y) * l.w + x]; q = q * (g * (2 - q.a)); p = {std::max(p.r, q.r), std::max(p.g, q.g), std::max(p.b, q.b), std::max(p.a, q.a)}; }); break;
    }
    case KF_SLANT: {
        double cx, cy; mid(cx, cy); cx += v[0] * u; cy += v[1] * u; const double a = v[2] * PI / 180, nx = std::sin(a), ny = -std::cos(a), b = std::max(1.0, v[3] * u), w = v[4] * u;
        each(i, [&](Px &p, int x, int y) { const double d = (x - cx) * nx + (y - cy) * ny; double m = w == 0 ? d / b + 0.5 : (std::fabs(w) / 2 - std::fabs(d)) / b + 0.5; m = std::max(0.0, std::min(1.0, m)); if (w < 0) m = 1 - m; p = p * float(m); }); break;
    }
    case KF_BLUR: {
        double x = v[0] * u, y = x; ratio(v[1], x, y); if (!s.flag) grow(k, int(std::ceil(x)), int(std::ceil(y)));
        bold(i, v[2] * 0.1, [&](Pic &p) { soft(p, x, y); }); break;
    }
    case KF_EDGE: {
        double x = v[0] * u, y = x; ratio(v[1], x, y); Work t{i, u, 1 << 20}; grow(t, int(x) + 2, int(y) + 2); const int ax = (t.i.w - i.w) / 2, ay = (t.i.h - i.h) / 2;
        if (!s.flag) each(t.i, [&](Px &p, int a, int b) { const bool in = a >= ax && b >= ay && a < ax + i.w && b < ay + i.h; p = {0, 0, 0, in ? 1.f : 0.f}; });
        soft(t.i, x, y); each(i, [&](Px &p, int a, int b) { const float m = unit1(t.i.p[size_t(b + ay) * t.i.w + a + ax].a * 2 - 1); p = p * (s.flag ? (p.a > 0 ? std::min(1.f, m / p.a) : 0) : m); }); break;
    }
    case KF_MOSAIC: {
        const double n = std::max(1.0, v[0] * u); if (n < 2) break; double cx, cy; cx = i.w / 2.0; cy = i.h / 2.0; const int w = i.w, h = i.h;
        auto cut = [&](int j, double c, int top) { return std::max(0, std::min(top, int(std::lround(c + j * n)))); };
        for (int b = int(std::floor(-cy / n)) - 1; b <= int(cy / n) + 2; b++) { const int y0 = cut(b, cy, h), y1 = cut(b + 1, cy, h); if (y0 >= y1) continue;
            for (int a = int(std::floor(-cx / n)) - 1; a <= int(cx / n) + 2; a++) { const int x0 = cut(a, cx, w), x1 = cut(a + 1, cx, w); if (x0 >= x1) continue; double q[4] = {0, 0, 0, 0};
                for (int y = y0; y < y1; y++) for (int x = x0; x < x1; x++) { const Px &p = i.row(y)[x]; q[0] += p.r; q[1] += p.g; q[2] += p.b; q[3] += p.a; } const double g = 1.0 / (double(x1 - x0) * (y1 - y0)); const Px m{float(q[0] * g), float(q[1] * g), float(q[2] * g), float(q[3] * g)};
                for (int y = y0; y < y1; y++) for (int x = x0; x < x1; x++) { float e = 1; if (s.flag) { if (x == x0 || y == y0) e = 1.12f; if (x == x1 - 1 || y == y1 - 1) e = 0.88f; } Px c = m; c.r *= e; c.g *= e; c.b *= e; i.row(y)[x] = c; } } }
        break;
    }
    case KF_LUMA: {
        const float c = float(v[0] / 4096), b = float(std::max(1.0, v[1]) / 4096);
        each(i, [&](Px &p, int, int) { const float y = luma(bare(p)); float m; switch (s.pick) { case 0: m = (y - c) / b + 1; break; case 1: m = 1 - (y - c) / b; break; case 2: m = 1 - std::fabs(y - c) / b; break; default: m = std::fabs(y - c) < b ? 1.f : 0.f; } p = p * unit1(m); }); break;
    }
    case KF_LIGHT: {
        // 絵の上は一様に明るくし、外側へは一定の割合で弱まる光を出す
        const double r = v[1] * u; grow(k, int(std::ceil(r)), int(std::ceil(r))); Pic l = i; each(l, [](Px &p, int, int) { p = {0, 0, 0, p.a}; }); boxX(l, 2 * r + 1); boxY(l, 2 * r + 1); const float g = float(v[0] / 100), q = 0.36f * float(1 - v[2] / 100);
        each(i, [&](Px &p, int x, int y) { const float a = l.p[size_t(y) * l.w + x].a, in = p.a * g * q * (0.52f + 0.48f * a), e = unit1(a * g) * (1 - p.a); p.r += tint.r * (in + e); p.g += tint.g * (in + e); p.b += tint.b * (in + e); p.a += e; }); break;
    }
    case KF_SHADOW: {
        const double r = v[3] * u, x = v[0] * u, y = v[1] * u; grow(k, int(std::ceil(r + std::fabs(x))), int(std::ceil(r + std::fabs(y)))); Pic l = i; each(l, [](Px &p, int, int) { p = {0, 0, 0, p.a}; }); soft(l, r, r); const float g = float(v[2] / 100);
        each(i, [&](Px &p, int a, int b) { const float e = unit1(l.at(float(a - x), float(b - y)).a * g) * (1 - p.a); p = p + tint * e; }); break;
    }
    case KF_RIM: {
        const double r = v[0] * u, b = v[1] / 100 * r * 0.77; grow(k, int(std::ceil(r + b)) + 1, int(std::ceil(r + b)) + 1); const Pic o = i; std::vector<float> m(i.p.size());
        const double e = std::max(0.5, r - b * 1.34) * 1.24; const int n = int(std::ceil(e)); std::vector<std::pair<int, int>> dots; for (int y = -n; y <= n; y++) { const double q = e * e - double(y) * y; if (q >= 0) dots.push_back({y, int(std::sqrt(q) + 0.5)}); }
        // 横の最大を先に求め、円の形に集める
        rows(i.h, [&](int a, int z) { for (int y = a; y < z; y++) for (int x = 0; x < i.w; x++) { float t = 0; for (auto &d : dots) { const int yy = y + d.first; if (yy < 0 || yy >= o.h) continue; const Px *c = o.row(yy); const int x0 = std::max(0, x - d.second), x1 = std::min(o.w - 1, x + d.second); for (int q = x0; q <= x1 && t < 0.999f; q++) t = std::max(t, c[q].a); if (t >= 0.999f) break; } m[size_t(y) * i.w + x] = std::min(1.f, t * 2); } });
        if (b >= 1) { Pic l = i; each(l, [&](Px &p, int x, int y) { p = {0, 0, 0, m[size_t(y) * i.w + x]}; }); soft(l, b, b); for (size_t q = 0; q < m.size(); q++) m[q] = l.p[q].a; }
        each(i, [&](Px &p, int x, int y) { p = p + tint * (m[size_t(y) * i.w + x] * (1 - p.a)); }); break;
    }
    case KF_BEVEL: {
        const double r = std::max(1.0, v[0] * u), a = v[2] * PI / 180; Work t{i, u, 1 << 20}; const int n = int(r) + 2; grow(t, n, n); each(t.i, [](Px &p, int, int) { p = {0, 0, 0, p.a}; }); const float dx = float(std::sin(a)), dy = float(-std::cos(a)), g = float(v[1]);
        const Pic &q = t.i; const int m = std::max(1, int(std::ceil(r)));
        each(i, [&](Px &p, int x, int y) { if (p.a <= 0) return; float e = 0; for (int j = 1; j <= m; j++) { const float d = float(r * j / m); e += q.at(float(x + n) - dx * d, float(y + n) - dy * d).a - q.at(float(x + n) + dx * d, float(y + n) + dy * d).a; } e *= g * p.a / float(m); p.r += e; p.g += e; p.b += e; }); break;
    }
    case KF_OUTLINE: {
        const Pic o = i; const float g = float(v[0] / 100), low = float(v[1] / 100);
        each(i, [&](Px &p, int x, int y) { auto f = [&](int a, int b) { if (!s.flag) return luma(o.row(std::max(0, std::min(o.h - 1, y + b)))[std::max(0, std::min(o.w - 1, x + a))]); return o.get(x + a, y + b).a; }; const float gx = f(1, -1) + 2 * f(1, 0) + f(1, 1) - f(-1, -1) - 2 * f(-1, 0) - f(-1, 1), gy = f(-1, 1) + 2 * f(0, 1) + f(1, 1) - f(-1, -1) - 2 * f(0, -1) - f(1, -1);
            const float e = unit1((std::sqrt(gx * gx + gy * gy) / 4 * 3 - low) * g); p = (s.tinted ? tint : Px{1, 1, 1, 1}) * (e * p.a); }); break;
    }
    case KF_SHARP: {
        const double r = v[1] * u; Pic l = i; soft(l, r, r); const float g = float(v[0] / 100);
        each(i, [&](Px &p, int x, int y) { if (p.a <= 0) return; const Px q = bare(l.p[size_t(y) * l.w + x]), c = bare(p); const float d = g; p = {(c.r + (c.r - q.r) * d) * p.a, (c.g + (c.g - q.g) * d) * p.a, (c.b + (c.b - q.b) * d) * p.a, p.a}; p.r = std::max(0.f, p.r); p.g = std::max(0.f, p.g); p.b = std::max(0.f, p.b); }); break;
    }
    case KF_MASK: {
        double cx, cy; mid(cx, cy); cx += v[0] * u; cy += v[1] * u; const double a = -v[2] * PI / 180, c = std::cos(a), n = std::sin(a); double x1 = 1, y1 = 1; ratio(v[4], x1, y1); const float size = float(v[3] * u), b = float(std::max(1.0, v[5] * u));
        each(i, [&](Px &p, int x, int y) { const double dx = x - cx, dy = y - cy; const float e = unit1(figure(s.pick, float((dx * c - dy * n) / std::max(0.01, x1)), float((dx * n + dy * c) / std::max(0.01, y1)), size) / b + 0.5f); p = p * (s.flag ? 1 - e : e); }); break;
    }
    case KF_RADIAL: {
        const double g = std::min(0.98, v[0] / 100); double cx, cy; mid(cx, cy); const double fx = (std::fabs(v[1] * u) + i.w / 2.0) * g / (1 - g), fy = (std::fabs(v[2] * u) + i.h / 2.0) * g / (1 - g); if (!s.flag) grow(k, int(std::ceil(fx)), int(std::ceil(fy)));
        mid(cx, cy); i = [&] { Pic o = rays(i, cx + v[1] * u, cy + v[2] * u, 1 - g); o.ox = i.ox; o.oy = i.oy; return o; }(); break;
    }
    case KF_ALONG: {
        const double r = v[0] * u, a = v[1] * PI / 180, dx = std::sin(a), dy = -std::cos(a); if (!s.flag) grow(k, int(std::ceil(std::fabs(dx) * r)), int(std::ceil(std::fabs(dy) * r))); i = streak(i, dx, dy, r); break;
    }
    case KF_LENS: {
        const double r = v[0] * u; if (!s.flag) grow(k, int(std::ceil(r)), int(std::ceil(r))); bold(i, v[1] * 0.1, [&](Pic &p) { disc(p, r + 0.3); }); break;
    }
    case KF_MIRROR: {
        const int w = i.w, h = i.h, d = s.pick; const bool up = d < 2; const int cut = int(std::lround(v[2] * u)), step = std::max(1, (up ? h : w) + cut); Pic o(up ? w : w + step, up ? h + step : h); const float g = float(1 - v[0] / 100), f = float(v[1] / 100);
        // 映した側を先に置き、元の絵を重ねる
        const int sx = d == 2 ? step : 0, sy = d == 0 ? step : 0, rx = d == 3 ? step : 0, ry = d == 1 ? step : 0;
        for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) { const float far = up ? (d == 1 ? float(y) / float(h) : float(h - 1 - y) / float(h)) : (d == 3 ? float(x) / float(w) : float(w - 1 - x) / float(w)); o.row(y + ry)[x + rx] = i.row(up ? h - 1 - y : y)[up ? x : w - 1 - x] * (g * std::max(0.f, 1 - far * f)); }
        for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) { const Px p = i.row(y)[x]; Px &q = o.row(y + sy)[x + sx]; q = p + q * (1 - p.a); }
        // flag なら全体の中心を、そうでなければ元の絵の中心を保つ
        o.ox = i.ox + (s.flag ? step * (up ? 0 : 0.5) : sx); o.oy = i.oy + (s.flag ? step * (up ? 0.5 : 0) : sy); i = std::move(o); break;
    }
    case KF_RASTER: {
        const double a = v[0] * u, len = std::max(1.0, v[1] * u), f = v[2]; const bool up = s.flag; const int pad = int(std::ceil(a)); grow(k, up ? 0 : pad, up ? pad : 0); const Pic o = i;
        auto wave = [&](int q) { double w = std::sin((q / len + s.t * f) * 2 * PI); if (s.pick) w *= cloud(float(q / len * 3 + 100), float(s.t * f * 3), 0, 7) * 1.2 - 0.1; return float(w * a); };
        rows(i.h, [&](int b, int z) { for (int y = b; y < z; y++) { const float m = up ? 0 : wave(y); Px *r = i.row(y); for (int x = 0; x < i.w; x++) r[x] = up ? o.at(float(x), float(y) - wave(x)) : o.at(float(x) - m, float(y)); } }); break;
    }
    case KF_RIPPLE: {
        double cx, cy; mid(cx, cy); cx += v[0] * u; cy += v[1] * u; const double w = std::max(1.0, v[2] * u), h = v[3] * u, sp = v[4] * u, front = s.t * sp; const Pic o = i;
        each(i, [&](Px &p, int x, int y) { const double dx = x - cx, dy = y - cy, r = std::hypot(dx, dy); if (r < 1e-3) return; double m = -h * (0.5 - 0.5 * std::cos((front - r) / w * PI)); if (v[5] > 0) { if (r > front || front - r > v[5] * w * 2) return; } const double q = std::max(0.0, r + m) / r; p = o.at(float(std::max(0.0, std::min(i.w - 1.0, cx + dx * q))), float(std::max(0.0, std::min(i.h - 1.0, cy + dy * q)))); }); break;
    }
    case KF_POLAR: {
        const double g = std::max(0.01, v[1] / 100), in = v[0] * u, full = (i.w + i.h) / PI * g, out = full + in; const int n = std::min(k.limit, std::max(2, int(std::ceil(out * 2)))); Pic o(n, n); const double c = (n - 1) / 2.0, spin = v[2] / 360, twist = v[3]; const Pic &q = i;
        each(o, [&](Px &p, int x, int y) { const double dx = x - c, dy = y - c, r = (std::hypot(dx, dy) - in) / full * q.h; if (r < 0 || r >= q.h) return; double t = std::atan2(-dx, -dy) / (2 * PI) + spin + twist * (1 - r / q.h); t -= std::floor(t); double fx = t * q.w - 0.5; const int a = int(std::floor(fx)), b = std::max(0, std::min(q.h - 1, int(r))), b2 = std::min(q.h - 1, b + 1); const float e = float(fx - a), f = float(r - b); auto get = [&](int xx, int yy) { return q.row(yy)[((xx % q.w) + q.w) % q.w]; };
            p = (get(a, b) * (1 - e) + get(a + 1, b) * e) * (1 - f) + (get(a, b2) * (1 - e) + get(a + 1, b2) * e) * f; const double rim = std::min(q.h - r, 1.0); if (rim < 1) p = p * float(std::max(0.0, rim)); });
        o.ox = i.ox + (n - i.w) / 2.0; o.oy = i.oy + (n - i.h) / 2.0; i = std::move(o); break;
    }
    case KF_SPLIT: {
        const double r = v[0] * u, a = v[1] * PI / 180, dx = std::sin(a) * r, dy = -std::cos(a) * r; grow(k, int(std::ceil(std::fabs(dx))), int(std::ceil(std::fabs(dy)))); const Pic o = i; const float g = float(v[2] / 100);
        // 2色を前後にずらす。組み合わせは6通り
        static const int which[3][3] = {{0, 2, 1}, {0, 1, 2}, {1, 0, 2}}; const int *m = which[std::max(0, std::min(5, s.pick)) % 3]; const bool thick = s.pick >= 3;
        each(i, [&](Px &p, int x, int y) { const Px q[3] = {o.at(float(x - dx), float(y - dy)), o.at(float(x), float(y)), o.at(float(x + dx), float(y + dy))}; auto ch = [](const Px &c, int n) { return n == 0 ? c.r : n == 1 ? c.g : c.b; }; const float A = thick ? std::max(q[0].a, std::max(q[1].a, q[2].a)) : (q[0].a + q[1].a + q[2].a) / 3; auto one = [&](int c) { const Px &e = q[m[c]]; return e.a > 1e-4f ? ch(e, c) / e.a * A : 0.f; }; const Px n{one(0), one(1), one(2), A}; p = p * (1 - g) + n * g; }); break;
    }
    case KF_MONO: {
        const float g = float(v[0] / 100), ty = luma(tint);
        each(i, [&](Px &p, int, int) { const float y = luma(p); const Px q = s.flag ? Px{y + (tint.r - ty) * p.a * 0, 0, 0, p.a} : tint * p.a; Px n = q; if (s.flag) { const float k = y - ty * p.a; n = {std::max(0.f, tint.r * p.a + k), std::max(0.f, tint.g * p.a + k), std::max(0.f, tint.b * p.a + k), p.a}; } p = p * (1 - g) + n * g; }); break;
    }
    case KF_GRADIENT: {
        double cx, cy; mid(cx, cy); cx += v[1] * u; cy += v[2] * u; const double a = v[3] * PI / 180, nx = -std::sin(a), ny = std::cos(a), w = std::max(1.0, v[4] * u); const float g = float(v[0] / 100); const int shape = s.pick % 10, mode = s.pick / 10;
        each(i, [&](Px &p, int x, int y) { const double dx = x - cx, dy = y - cy, n = dx * nx + dy * ny, e = -dx * ny + dy * nx; double t; switch (shape) { case 0: t = n / w + 0.5; break; case 1: t = std::hypot(dx, dy) / w; break; case 2: t = 0; break; default: t = std::fabs(n) / w; }
            auto ease = [](double t) { t = std::max(0.0, std::min(1.0, t)); return 0.5 - 0.5 * std::cos(PI * t); };
            const float m = shape == 2 ? float(1 - (1 - ease(std::fabs(n) / w)) * (1 - ease(std::fabs(e) / w))) : float(ease(t)); const Px c = tint * (1 - m) + other * m; const Px b = bare(p); auto mix = [&](float d, float q) { float o = q; switch (mode) { case 1: o = d + q; break; case 2: o = d * q; break; case 3: o = d + q - d * q; break; default: break; } return d + (o - d) * g; }; p = {mix(b.r, c.r) * p.a, mix(b.g, c.g) * p.a, mix(b.b, c.b) * p.a, p.a}; }); break;
    }
    case KF_NOISE: {
        const float g = float(v[0] / 100), fx = float(std::max(0.01, v[1]) / u / 64), fy = float(std::max(0.01, v[2]) / u / 64), low = float(v[3] / 100), z = float(s.t * v[4]); const int seed = int(v[5]), kind = s.pick; const double cx = i.w / 2.0, cy = i.h / 2.0;
        each(i, [&](Px &p, int x, int y) { if (p.a <= 0) return; float n = 0, k = 0.5f, sum = 0, a = float(x - cx) * fx + 500, b = float(y - cy) * fy + 500, c = z; for (int q = 0; q < 4; q++) { const float e = cloud(a, b, c, seed + q); n += (kind == 1 ? 1 - std::fabs(e * 2 - 1) : e) * k; sum += k; a *= 2; b *= 2; c *= 1.3f; k *= 0.5f; } n /= sum; n = unit1((n - 0.5f) * 1.7f + 0.5f); if (low > 0) n = unit1((n - low) / std::max(0.05f, 1 - low));
            const float m = 1 - g + g * n; if (s.flag) { p.r *= m; p.g *= m; p.b *= m; } else p = p * m; }); break;
    }
    case KF_WIPE: {
        const double in = v[0], out = v[1]; const bool a = in > 0 && s.t < in, b = out > 0 && s.left < out; if (!a && !b) break; const double q = std::min(1.0, a ? (s.t + 1 / 30.0) / in : std::max(0.0, s.left / out)), w = i.w, h = i.h, soft = std::max(1.0, v[2] * u), cx = (w - 1) / 2, cy = (h - 1) / 2; const bool back = s.flag != 0;
        each(i, [&](Px &p, int x, int y) { const double dx = x - cx, dy = y - cy; double d, top; switch (s.pick) { case 0: d = dx * dx + dy * dy; top = (w * w + h * h) / 4; break; case 1: d = std::fabs(dx) + std::fabs(dy); top = (w + h) / 2; break; case 2: { double t = std::atan2(dx, -dy); if (t < 0) t += 2 * PI; d = t; top = 2 * PI; break; } case 3: d = x; top = w; break; case 4: d = y; top = h; break; default: d = std::max(std::fabs(dx) / w, std::fabs(dy) / h) * w; top = w / 2; }
            const double s1 = s.pick == 2 ? soft / std::max(8.0, std::hypot(dx, dy)) : s.pick == 0 ? soft * 2 * std::max(8.0, std::hypot(dx, dy)) : soft; const double m = std::max(0.0, std::min(1.0, back ? (d - (1 - q) * top) / s1 + q : (q * top - d) / s1 + q)); p = p * float(m); }); break;
    }
    case KF_INVERT: {
        const int f = s.flag; if (f & 3) { const Pic o = i; each(i, [&](Px &p, int x, int y) { p = o.row(f & 1 ? o.h - 1 - y : y)[f & 2 ? o.w - 1 - x : x]; }); }
        if (f & 28) each(i, [&](Px &p, int, int) { float y = luma(p), cb = p.b - y, cr = p.r - y; if (f & 4) y = p.a - y; if (f & 8) { cb = -cb; cr = -cr; } p.r = y + cr; p.b = y + cb; p.g = (y - 0.299f * p.r - 0.114f * p.b) / 0.587f; if (f & 16) { const Px c = bare(p); const float a = 1 - p.a; p = {c.r * a, c.g * a, c.b * a, a}; } }); break;
    }
    case KF_TILE: {
        const int w = i.w, h = i.h, nx = std::max(1, std::min(int(v[0]), k.limit / w)), ny = std::max(1, std::min(int(v[1]), k.limit / h)); Pic o(w * nx, h * ny); const int mx = int(std::lround(v[2] * u * s.t)), my = int(std::lround(v[3] * u * s.t)); auto fold = [](int a, int n) { a %= n; return a < 0 ? a + n : a; };
        each(o, [&](Px &p, int x, int y) { p = i.row(fold(y - my, h))[fold(x - mx, w)]; }); o.ox = i.ox + w * (nx - 1) / 2.0; o.oy = i.oy + h * (ny - 1) / 2.0; i = std::move(o); break;
    }
    case KF_TUNE: {
        const float l = float(v[0] / 100 - 1), c = float(v[1] / 100), br = float(v[3] / 100), sa = float(v[4] / 100), co = float(std::cos(v[2] * PI / 180)), si = float(std::sin(v[2] * PI / 180));
        each(i, [&](Px &p, int, int) { float y = luma(p), cb = (p.b - y) / 1.772f, cr = (p.r - y) / 1.402f; y = ((y - 0.5f * p.a) * c + 0.5f * p.a + l * p.a) * br; const float a = (cb * co - cr * si) * sa, b = (cb * si + cr * co) * sa; p.r = y + 1.402f * b; p.b = y + 1.772f * a; p.g = y - 0.344136f * a - 0.714136f * b; }); break;
    }
    case KF_SPREAD: {
        const int w = i.w, h = i.h; const double tw = std::max(1.0, w * v[2] / 100), th = std::max(1.0, h * v[3] / 100), cx = w / 2.0, cy = h / 2.0;
        // 敷く範囲のうち、画面に見える所だけを作る。あとの効果のために、少し広めにしておく
        double a = cx - w * v[4] / 200, b = cy - h * v[5] / 200, c = cx + w * v[4] / 200, d = cy + h * v[5] / 200; const double lim = k.limit;
        if (s.seen) { const double px = (s.view[2] - s.view[0]) * 0.1 + 8, py = (s.view[3] - s.view[1]) * 0.1 + 8; a = std::max(a, s.view[0] + i.ox - px); b = std::max(b, s.view[1] + i.oy - py); c = std::min(c, s.view[2] + i.ox + px); d = std::min(d, s.view[3] + i.oy + py); }
        if (c - a > lim) { const double m = (a + c) / 2; a = m - lim / 2; c = m + lim / 2; } if (d - b > lim) { const double m = (b + d) / 2; b = m - lim / 2; d = m + lim / 2; }
        const int x0 = int(std::lround(a)), y0 = int(std::lround(b)), W = int(std::lround(c)) - x0, H = int(std::lround(d)) - y0; if (W < 1 || H < 1) { Pic o(1, 1); o.ox = i.ox; o.oy = i.oy; i = std::move(o); break; }
        Pic o(W, H); o.ox = i.ox - x0; o.oy = i.oy - y0; const double sx = v[0] * u + v[7] * u * s.t, sy = v[1] * u + v[8] * u * s.t, lag = v[6] / 100;
        const int nx = std::min(4, std::max(1, int(std::ceil(w / tw - 0.3)))), ny = std::min(4, std::max(1, int(std::ceil(h / th - 0.3))));
        each(o, [&](Px &p, int x, int y) {
            Px sum{0, 0, 0, 0};
            for (int j = 0; j < ny; j++) for (int q = 0; q < nx; q++) {
                double X = (x + x0 + (q + 0.5) / nx - cx - sx) / tw + 0.5, Y = (y + y0 + (j + 0.5) / ny - cy - sy) / th + 0.5;
                if (s.pick == 0) X -= lag * (((long long)std::floor(Y) & 1) ? 1 : 0); else Y -= lag * (((long long)std::floor(X) & 1) ? 1 : 0);
                const double fx = std::floor(X), fy = std::floor(Y); X -= fx; Y -= fy; if (s.flag) { if ((long long)fx & 1) X = 1 - X; if ((long long)fy & 1) Y = 1 - Y; }
                sum = sum + i.at(float(std::max(0.0, std::min(w - 1.0, X * w - 0.5))), float(std::max(0.0, std::min(h - 1.0, Y * h - 0.5))));
            }
            p = sum * (1.f / float(nx * ny));
        });
        i = std::move(o); break;
    }
    default: break;
    }
}
}

void *kf_open(kp_image s, const double *b, double unit, int limit) {
    const int x0 = std::max(0, std::min(s.w - 1, int(std::lround(b[0])))), y0 = std::max(0, std::min(s.h - 1, int(std::lround(b[1])))), x1 = std::max(x0 + 1, std::min(s.w, int(std::lround(b[2])))), y1 = std::max(y0 + 1, std::min(s.h, int(std::lround(b[3]))));
    auto *k = new Work{Pic(x1 - x0, y1 - y0), unit, limit}; const int hw = s.w / 2; k->i.ox = -x0; k->i.oy = -y0;
    rows(k->i.h, [&](int a, int z) { for (int y = a; y < z; y++) { Px *o = k->i.row(y); const int sy = y + y0; const uint8_t *l = s.y + size_t(sy) * s.w, *u = s.u + size_t(std::min(s.h / 2 - 1, sy / 2)) * hw, *v = s.v + size_t(std::min(s.h / 2 - 1, sy / 2)) * hw, *t = s.a ? s.a + size_t(sy) * s.w : nullptr;
        for (int x = 0; x < k->i.w; x++) { const int sx = x + x0, c = std::min(hw - 1, sx / 2); const float Y = (float(l[sx]) - 16) / 219, U = (float(u[c]) - 128) / 224, V = (float(v[c]) - 128) / 224, A = t ? float(t[sx]) / 255 : 1; o[x] = {unit1(Y + 1.5748f * V) * A, unit1(Y - 0.187324f * U - 0.468124f * V) * A, unit1(Y + 1.8556f * U) * A, A}; } } });
    return k;
}
void *kf_open_rgba(const uint8_t *p, int w, int h, double unit, int limit) {
    auto *k = new Work{Pic(w, h), unit, limit}; for (size_t i = 0; i < size_t(w) * h; i++) { const float a = float(p[i * 4 + 3]) / 255; k->i.p[i] = {float(p[i * 4]) / 255 * a, float(p[i * 4 + 1]) / 255 * a, float(p[i * 4 + 2]) / 255 * a, a}; } return k;
}
void kf_run(void *k, const kf_step *s) { run(*static_cast<Work *>(k), *s); }
void kf_size(void *k, int *w, int *h, double *ox, double *oy) { const Pic &i = static_cast<Work *>(k)->i; *w = i.w; *h = i.h; *ox = i.ox; *oy = i.oy; }
void kf_read(void *k, float *out) { const Pic &i = static_cast<Work *>(k)->i; memcpy(out, i.p.data(), sizeof(Px) * i.p.size()); }
void kf_close(void *q, kp_image *d) {
    auto *k = static_cast<Work *>(q);
    if (d && d->a) { const Pic &i = k->i; const int w = d->w, h = d->h, hw = w / 2; uint8_t *ha = d->a + size_t(w) * h;
        auto byte = [](float v) { return uint8_t(v < 0 ? 0 : v > 255 ? 255 : v + 0.5f); };
        rows(h / 2, [&](int a, int z) { for (int y = a; y < z; y++) for (int x = 0; x < hw; x++) { float cu = 0, cv = 0, sa = 0;
            for (int j = 0; j < 2; j++) for (int t = 0; t < 2; t++) { Px p = i.get(x * 2 + t, y * 2 + j); const float A = unit1(p.a), m = A > 1e-4f ? 1 / A : 0; p = {unit1(p.r * m), unit1(p.g * m), unit1(p.b * m), A}; const float Y = 0.2126f * p.r + 0.7152f * p.g + 0.0722f * p.b; const size_t n = size_t(y * 2 + j) * w + x * 2 + t; d->y[n] = byte(16 + 219 * Y); d->a[n] = byte(A * 255); cu += (p.b - Y) / 1.8556f * A; cv += (p.r - Y) / 1.5748f * A; sa += A; }
            const size_t n = size_t(y) * hw + x; const float m = sa > 1e-4f ? 1 / sa : 0; d->u[n] = byte(128 + 224 * cu * m); d->v[n] = byte(128 + 224 * cv * m); ha[n] = byte(sa / 4 * 255); } }); }
    delete k;
}
