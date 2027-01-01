#include "include/kg.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <vector>

namespace {
struct Gif {
    FILE *f = nullptr; int w = 0, h = 0; bool ok = true, first = true;
    std::vector<uint8_t> last, wait; size_t slot = 0; int delay = 0, clear = 0;    // 前のコマと、まだ書いていない分
    void put(const void *p, size_t n) { if (fwrite(p, 1, n, f) != n) ok = false; }
};
void two(std::vector<uint8_t> &o, int v) { o.push_back(uint8_t(v)); o.push_back(uint8_t(v >> 8)); }
void flush(Gif &g) {
    if (g.wait.empty()) return;
    const int d = std::min(65535, std::max(1, g.delay)); g.wait[g.slot] = uint8_t(d); g.wait[g.slot + 1] = uint8_t(d >> 8);
    g.put(g.wait.data(), g.wait.size()); g.wait.clear();
}

/// 使われている色を、255個までの代表に分ける
struct Palette {
    struct Bin { uint32_t n, r, g, b; }; struct Box { std::vector<int> v; double score; int axis; };
    std::vector<uint8_t> color; std::vector<int16_t> near;
    static int chan(int k, int a) { return a == 0 ? k >> 10 : a == 1 ? k >> 5 & 31 : k & 31; }
    static void weigh(Box &b, const std::vector<Bin> &h) {
        double best = -1; double n = 0; for (int k : b.v) n += h[size_t(k)].n;
        for (int a = 0; a < 3; a++) { double s = 0, q = 0; for (int k : b.v) { const double c = chan(k, a), m = h[size_t(k)].n; s += c * m; q += c * c * m; } const double var = (q - s * s / n) * (a == 0 ? 0.6 : a == 1 ? 1.0 : 0.35); if (var > best) { best = var; b.axis = a; } }
        b.score = b.v.size() > 1 ? best : -1;
    }
    explicit Palette(const std::vector<Bin> &h) : near(1 << 18, -1) {
        Box all; for (int k = 0; k < 32768; k++) if (h[size_t(k)].n) all.v.push_back(k);
        std::vector<Box> boxes;
        if (!all.v.empty()) { weigh(all, h); boxes.push_back(std::move(all)); }
        while (!boxes.empty() && boxes.size() < 255) {
            size_t at = 0; for (size_t i = 1; i < boxes.size(); i++) if (boxes[i].score > boxes[at].score) at = i;
            if (boxes[at].score < 0) break;
            Box &b = boxes[at]; const int a = b.axis; std::sort(b.v.begin(), b.v.end(), [&](int x, int y) { const int p = chan(x, a), q = chan(y, a); return p != q ? p < q : x < y; });
            // 分けたあとの、ばらつきの合計が一番小さくなる所で切る
            double n = 0, s = 0, N = 0, S = 0; for (int k : b.v) { N += h[size_t(k)].n; S += double(chan(k, a)) * h[size_t(k)].n; }
            size_t cut = 1; double top = -1; for (size_t i = 0; i + 1 < b.v.size(); i++) { const int k = b.v[i]; n += h[size_t(k)].n; s += double(chan(k, a)) * h[size_t(k)].n; const double v = s * s / n + (S - s) * (S - s) / (N - n); if (v > top + 1e-9) { top = v; cut = i + 1; } }
            Box o; o.v.assign(b.v.begin() + long(cut), b.v.end()); b.v.resize(cut); weigh(b, h); weigh(o, h); boxes.push_back(std::move(o));
        }
        for (auto &b : boxes) { double n = 0, c[3] = {0, 0, 0}; for (int k : b.v) { const Bin &q = h[size_t(k)]; n += q.n; c[0] += q.r; c[1] += q.g; c[2] += q.b; } for (double v : c) color.push_back(uint8_t(std::lround(v / n))); }
        if (color.empty()) color.assign(3, 0);
    }
    int find(int r, int g, int b) {
        int16_t &q = near[size_t(r >> 2 << 12 | g >> 2 << 6 | b >> 2)];
        if (q >= 0) return q;
        r = (r & ~3) + 2; g = (g & ~3) + 2; b = (b & ~3) + 2; int best = 1 << 30;
        for (size_t i = 0; i * 3 < color.size(); i++) { const int x = r - color[i * 3], y = g - color[i * 3 + 1], z = b - color[i * 3 + 2], d = 3 * x * x + 5 * y * y + 2 * z * z; if (d < best) { best = d; q = int16_t(i); } }
        return q;
    }
};

void squeeze(std::vector<uint8_t> &o, const std::vector<uint8_t> &p) {
    const int clear = 256, end = 257; o.push_back(8);
    std::vector<uint8_t> out; uint32_t hold = 0; int bits = 0, size = 9, next = 258;
    auto code = [&](int c) { hold |= uint32_t(c) << bits; bits += size; while (bits >= 8) { out.push_back(uint8_t(hold)); hold >>= 8; bits -= 8; } };
    std::vector<int32_t> key(8192, -1); std::vector<int16_t> val(8192); code(clear); int cur = p[0];
    for (size_t i = 1; i < p.size(); i++) {
        const int k = cur << 8 | p[i]; size_t s = size_t((uint32_t(k) * 2654435761u) >> 19);
        while (key[s] >= 0 && key[s] != k) s = (s + 1) & 8191;
        if (key[s] == k) { cur = val[s]; continue; }
        code(cur); cur = p[i];
        if (next < 4096) { key[s] = k; val[s] = int16_t(next); if (next == 1 << size && size < 12) size++; next++; }
        else { code(clear); std::fill(key.begin(), key.end(), -1); next = 258; size = 9; }
    }
    code(cur); if (next == 1 << size && size < 12) size++; code(end); if (bits) out.push_back(uint8_t(hold));
    for (size_t i = 0; i < out.size(); i += 255) { const size_t n = std::min<size_t>(255, out.size() - i); o.push_back(uint8_t(n)); o.insert(o.end(), out.begin() + long(i), out.begin() + long(i + n)); }
    o.push_back(0);
}
const int BAYER[64] = {0, 32, 8, 40, 2, 34, 10, 42, 48, 16, 56, 24, 50, 18, 58, 26, 12, 44, 4, 36, 14, 46, 6, 38, 60, 28, 52, 20, 62, 30, 54, 22, 3, 35, 11, 43, 1, 33, 9, 41, 51, 19, 59, 27, 49, 17, 57, 25, 15, 47, 7, 39, 13, 45, 5, 37, 63, 31, 55, 23, 61, 29, 53, 21};
}

void *kg_open(const char *path, int w, int h, int loop) {
    FILE *f = fopen(path, "wb"); if (!f || w < 1 || h < 1 || w > 65535 || h > 65535) { if (f) fclose(f); return nullptr; }
    auto *g = new Gif; g->f = f; g->w = w; g->h = h; std::vector<uint8_t> o; for (char c : {'G', 'I', 'F', '8', '9', 'a'}) o.push_back(uint8_t(c));
    two(o, w); two(o, h); o.insert(o.end(), {0x70, 0, 0});
    if (loop) { const char *n = "NETSCAPE2.0"; o.insert(o.end(), {0x21, 0xff, 11}); o.insert(o.end(), n, n + 11); o.insert(o.end(), {3, 1, 0, 0, 0}); }
    g->put(o.data(), o.size()); return g;
}
int kg_add(void *q, const uint8_t *p, int stride, int delay, int clear, int dither) {
    Gif &g = *static_cast<Gif *>(q); const int w = g.w, h = g.h; const size_t line = size_t(w) * 4;
    std::vector<uint8_t> now(line * size_t(h)); for (int y = 0; y < h; y++) memcpy(&now[size_t(y) * line], p + size_t(y) * stride, line);
    for (size_t i = 0; i < now.size(); i += 4) { if (clear && now[i + 3] < 128) now[i] = now[i + 1] = now[i + 2] = now[i + 3] = 0; else now[i + 3] = 255; }
    if (!g.first && now == g.last) { g.delay += delay; return g.ok; }
    flush(g);
    // 変わった所（透過なら絵のある所）だけを書く
    int x0 = w, y0 = h, x1 = 0, y1 = 0; const bool same = !clear && !g.first;
    auto skip = [&](size_t i) { return clear ? now[i + 3] == 0 : same && !memcmp(&now[i], &g.last[i], 4); };
    for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) if (!skip(size_t(y) * line + size_t(x) * 4)) { x0 = std::min(x0, x); x1 = std::max(x1, x + 1); y0 = std::min(y0, y); y1 = std::max(y1, y + 1); }
    if (x1 <= x0) { x0 = y0 = 0; x1 = y1 = 1; }
    std::vector<Palette::Bin> bins(32768, Palette::Bin{0, 0, 0, 0});
    for (int y = y0; y < y1; y++) for (int x = x0; x < x1; x++) { const size_t i = size_t(y) * line + size_t(x) * 4; if (skip(i)) continue; auto &b = bins[size_t(now[i] >> 3 << 10 | now[i + 1] >> 3 << 5 | now[i + 2] >> 3)]; b.n++; b.r += now[i]; b.g += now[i + 1]; b.b += now[i + 2]; }
    Palette pal(bins); std::vector<uint8_t> index(size_t(x1 - x0) * size_t(y1 - y0)); size_t at = 0;
    const bool mix = dither && pal.color.size() == 255 * 3; auto byte = [](int v) { return v < 0 ? 0 : v > 255 ? 255 : v; };
    for (int y = y0; y < y1; y++) for (int x = x0; x < x1; x++) { const size_t i = size_t(y) * line + size_t(x) * 4; if (skip(i)) { index[at++] = 255; continue; }
        const int d = mix ? (BAYER[(y & 7) * 8 + (x & 7)] * 2 - 63) * 7 / 64 : 0; index[at++] = uint8_t(pal.find(byte(now[i] + d), byte(now[i + 1] + d), byte(now[i + 2] + d))); }
    auto &o = g.wait; o.insert(o.end(), {0x21, 0xf9, 4, uint8_t((clear ? 2 : 1) << 2 | 1)}); g.slot = o.size(); o.insert(o.end(), {0, 0, 255, 0, 0x2c});
    two(o, x0); two(o, y0); two(o, x1 - x0); two(o, y1 - y0); o.push_back(0x87); pal.color.resize(768, 0); o.insert(o.end(), pal.color.begin(), pal.color.end()); squeeze(o, index);
    g.delay = delay; g.first = false; g.last.swap(now); return g.ok;
}
int kg_close(void *q) { auto *g = static_cast<Gif *>(q); flush(*g); const uint8_t end = 0x3b; g->put(&end, 1); const bool ok = fclose(g->f) == 0 && g->ok && !g->first; delete g; return ok; }
