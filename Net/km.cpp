#include "include/km.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <vector>

namespace {
const int SS = 2; const float NEAR = 16;
struct Mip { int w, h; std::vector<uint8_t> px; };
struct Model { int n, f; bool tinted; std::vector<float> pos, nrm, uv; std::vector<uint8_t> col; std::vector<uint32_t> ix; std::vector<int32_t> paint; std::vector<km_paint> paints; std::vector<std::vector<Mip>> pics; };
struct Vert { float x, y, z, n[3], u, v, c[4]; };
struct Tri { uint32_t a, b, c; int paint; float gx, gy, gz, far, lod, top, low; };      // g は手前を向いた面の向き
struct Plan { const Model *m; km_view v; int w, h; std::vector<Vert> p; std::vector<float> sx, sy, iz; std::vector<Tri> solid, clear; float sun[3]; };

void sample(const std::vector<Mip> &pic, float lod, float u, float v, float *o) {
    const Mip &t = pic[size_t(std::max(0, std::min(int(pic.size()) - 1, int(lod + 0.5f))))];
    u -= std::floor(u); v -= std::floor(v); const float x = u * float(t.w) - 0.5f, y = v * float(t.h) - 0.5f, fx = std::floor(x), fy = std::floor(y), a = x - fx, b = y - fy;
    const int x0 = (int(fx) + t.w) % t.w, y0 = (int(fy) + t.h) % t.h, x1 = (x0 + 1) % t.w, y1 = (y0 + 1) % t.h;
    const uint8_t *p = &t.px[(size_t(y0) * t.w + x0) * 4], *q = &t.px[(size_t(y0) * t.w + x1) * 4], *r = &t.px[(size_t(y1) * t.w + x0) * 4], *s = &t.px[(size_t(y1) * t.w + x1) * 4];
    for (int k = 0; k < 4; k++) { const float e = float(p[k]) + float(q[k] - p[k]) * a, f = float(r[k]) + float(s[k] - r[k]) * a; o[k] = (e + (f - e) * b) * (1 / 255.f); }
}
/// 1つの三角形を、buf（x0 から幅 W、y0 から高さ H の細かい画素）へ描く
void fill(const Plan &g, const Tri &t, uint8_t *buf, float *deep, int x0, int y0, int W, int H, bool clear) {
    const Model &m = *g.m; const Vert *V[3] = {&g.p[t.a], &g.p[t.b], &g.p[t.c]}; const double X[3] = {g.sx[t.a], g.sx[t.b], g.sx[t.c]}, Y[3] = {g.sy[t.a], g.sy[t.b], g.sy[t.c]}; const double Z[3] = {g.iz[t.a], g.iz[t.b], g.iz[t.c]};
    const double area = (X[1] - X[0]) * (Y[2] - Y[0]) - (X[2] - X[0]) * (Y[1] - Y[0]); if (!(std::abs(area) > 1e-9)) return; const double ia = 1 / area;
    const double top = std::min(Y[0], std::min(Y[1], Y[2])), low = std::max(Y[0], std::max(Y[1], Y[2])); const int ya = std::max(y0, int(std::ceil(std::max(-1e7, top) - 0.5))), yb = std::min(y0 + H, int(std::ceil(std::min(1e7, low) - 0.5))); if (ya >= yb) return;
    const km_paint &k = m.paints[size_t(t.paint)]; const bool pic = k.image >= 0; const int N = m.tinted ? 10 : 6; double A[10][3];
    auto plane = [&](int i, double a, double b, double c) { a *= Z[0]; b *= Z[1]; c *= Z[2]; A[i][0] = ((b - a) * (Y[2] - Y[0]) - (c - a) * (Y[1] - Y[0])) * ia; A[i][1] = ((c - a) * (X[1] - X[0]) - (b - a) * (X[2] - X[0])) * ia; A[i][2] = a - A[i][0] * X[0] - A[i][1] * Y[0]; };
    plane(0, 1, 1, 1); plane(1, V[0]->u, V[1]->u, V[2]->u); plane(2, V[0]->v, V[1]->v, V[2]->v); for (int i = 0; i < 3; i++) plane(3 + i, V[0]->n[i], V[1]->n[i], V[2]->n[i]); if (m.tinted) for (int i = 0; i < 4; i++) plane(6 + i, V[0]->c[i], V[1]->c[i], V[2]->c[i]);
    const float shade = float(g.v.shade), gloss = float(g.v.gloss), *s = g.sun, *q = g.v.tint; const double ik = 1 / (g.v.focal * g.v.scale * SS), cx = (g.w / 2.0 + g.v.x * g.v.scale) * SS, cy = (g.h / 2.0 + g.v.y * g.v.scale) * SS;
    for (int y = ya; y < yb; y++) {
        const double py = y + 0.5; double lo = -1e18, hi = 1e18;
        for (int i = 0; i < 3; i++) { const int j = (i + 1) % 3; const double dy = Y[j] - Y[i]; const double a = -dy, c = (X[j] - X[i]) * (py - Y[i]) + dy * X[i]; const double d = area > 0 ? a : -a, e = area > 0 ? c : -c; if (d > 0) lo = std::max(lo, -e / d); else if (d < 0) hi = std::min(hi, -e / d); else if (e < 0) hi = -1e18; }
        const int xa = int(std::ceil(std::max(lo, double(x0)) - 0.5)), xb = int(std::ceil(std::min(hi, double(x0 + W)) - 0.5)); if (xa >= xb) continue;
        double at[10]; for (int i = 0; i < N; i++) at[i] = A[i][0] * (std::max(xa, x0) + 0.5) + A[i][1] * py + A[i][2]; const size_t row = size_t(y - y0) * W;
        for (int x = std::max(xa, x0); x < xb; x++) {
            const float z = float(at[0]); const size_t o = row + size_t(x - x0);
            if (z > deep[o]) {
                const float r = 1 / z; float c[4] = {k.color[0], k.color[1], k.color[2], k.color[3]};
                if (pic) { float e[4]; sample(m.pics[size_t(k.image)], t.lod, float(at[1]) * r, float(at[2]) * r, e); for (int i = 0; i < 4; i++) c[i] *= e[i]; }
                if (m.tinted) for (int i = 0; i < 4; i++) c[i] *= float(at[6 + i]) * r;
                if (k.mode == 1 ? c[3] >= 0.5f : k.mode == 0 || c[3] > 0.003f) {
                    if (k.mode < 2) c[3] = 1;
                    if (q[3] > 0) for (int i = 0; i < 3; i++) c[i] += (q[i] - c[i]) * q[3];
                    float nx = float(at[3]), ny = float(at[4]), nz = float(at[5]), l = nx * nx + ny * ny + nz * nz; if (l < 1e-20f) { nx = t.gx; ny = t.gy; nz = t.gz; l = nx * nx + ny * ny + nz * nz; }
                    l = (nx * t.gx + ny * t.gy + nz * t.gz < 0 ? -1.f : 1.f) / std::sqrt(l); nx *= l; ny *= l; nz *= l;
                    const float light = 1 - shade + shade * std::max(0.f, std::min(1.f, (nx * s[0] + ny * s[1] + nz * s[2]) * 1.15f)); float shine = 0;
                    if (gloss > 0) { const float vx = -float((x + 0.5 - cx) * ik), vy = -float((py - cy) * ik), vl = 1 / std::sqrt(vx * vx + vy * vy + 1); float hx = s[0] + vx * vl, hy = s[1] + vy * vl, hz = s[2] - vl; const float hl = 1 / std::max(1e-6f, std::sqrt(hx * hx + hy * hy + hz * hz)); float d = std::max(0.f, (nx * hx + ny * hy + nz * hz) * hl); d *= d; d *= d; d *= d; d *= d; shine = d * d * gloss; }
                    uint8_t *w = buf + o * 4; const float a = c[3];
                    if (clear) { for (int i = 0; i < 3; i++) w[i] = uint8_t(std::min(255.f, float(w[i]) * (1 - a) + std::min(1.f, c[i] * light + shine) * a * 255 + 0.5f)); w[3] = uint8_t(float(w[3]) * (1 - a) + a * 255 + 0.5f); }
                    else { for (int i = 0; i < 3; i++) w[i] = uint8_t(std::max(0.f, std::min(1.f, c[i] * light + shine)) * 255 + 0.5f); w[3] = 255; deep[o] = z; }
                }
            }
            for (int i = 0; i < N; i++) at[i] += A[i][0];
        }
    }
}
}

void *km_open(const float *pos, const float *nrm, const float *uv, const uint8_t *col, int n, const uint32_t *ix, const int32_t *paint, int f, const km_paint *paints, int np, const km_picture *pics, int nt) {
    if (n < 1 || f < 1 || np < 1) return nullptr; for (int i = 0; i < f * 3; i++) if (ix[i] >= uint32_t(n)) return nullptr; for (int i = 0; i < f; i++) if (paint[i] < 0 || paint[i] >= np) return nullptr;
    auto *m = new Model; m->n = n; m->f = f; m->tinted = col != nullptr; m->pos.assign(pos, pos + size_t(n) * 3); m->nrm.assign(nrm, nrm + size_t(n) * 3); m->uv.assign(uv, uv + size_t(n) * 2); if (col) m->col.assign(col, col + size_t(n) * 4);
    m->ix.assign(ix, ix + size_t(f) * 3); m->paint.assign(paint, paint + f); m->paints.assign(paints, paints + np);
    for (int i = 0; i < nt; i++) {
        std::vector<Mip> v; Mip a{pics[i].w, pics[i].h, {}}; a.px.assign(pics[i].px, pics[i].px + size_t(a.w) * a.h * 4); v.push_back(std::move(a));
        while (v.back().w > 1 || v.back().h > 1) {
            const Mip &s = v.back(); Mip d{std::max(1, s.w / 2), std::max(1, s.h / 2), {}}; d.px.resize(size_t(d.w) * d.h * 4);
            for (int y = 0; y < d.h; y++) for (int x = 0; x < d.w; x++) { int sum[4] = {0, 0, 0, 0}, flat[3] = {0, 0, 0}; for (int j = 0; j < 2; j++) for (int e = 0; e < 2; e++) { const uint8_t *p = &s.px[(size_t(std::min(s.h - 1, y * 2 + j)) * s.w + std::min(s.w - 1, x * 2 + e)) * 4]; for (int c = 0; c < 3; c++) { sum[c] += p[c] * p[3]; flat[c] += p[c]; } sum[3] += p[3]; } uint8_t *o = &d.px[(size_t(y) * d.w + x) * 4]; for (int c = 0; c < 3; c++) o[c] = uint8_t(sum[3] ? sum[c] / sum[3] : flat[c] / 4); o[3] = uint8_t((sum[3] + 2) / 4); }
            v.push_back(std::move(d));
        }
        m->pics.push_back(std::move(v));
    }
    for (auto &p : m->paints) if (p.image >= nt) p.image = -1;
    return m;
}
void km_close(void *m) { delete static_cast<Model *>(m); }

void *km_plan(const void *q, const km_view *v, int w, int h) {
    const Model &m = *static_cast<const Model *>(q); auto *g = new Plan; g->m = &m; g->v = *v; g->w = w; g->h = h; const double *t = v->m; g->p.resize(size_t(m.n)); double l = std::sqrt(v->sun[0] * v->sun[0] + v->sun[1] * v->sun[1] + v->sun[2] * v->sun[2]); for (int i = 0; i < 3; i++) g->sun[i] = float(v->sun[i] / std::max(1e-9, l));
    for (int i = 0; i < m.n; i++) {
        const float *p = &m.pos[size_t(i) * 3], *n = &m.nrm[size_t(i) * 3]; Vert &o = g->p[size_t(i)];
        o.x = float(t[0] * p[0] + t[1] * p[1] + t[2] * p[2] + t[3]); o.y = float(t[4] * p[0] + t[5] * p[1] + t[6] * p[2] + t[7]); o.z = float(t[8] * p[0] + t[9] * p[1] + t[10] * p[2] + t[11]);
        for (int k = 0; k < 3; k++) o.n[k] = float(t[k * 4] * n[0] + t[k * 4 + 1] * n[1] + t[k * 4 + 2] * n[2]); const float s = 1 / std::max(1e-12f, std::sqrt(o.n[0] * o.n[0] + o.n[1] * o.n[1] + o.n[2] * o.n[2])); for (float &k : o.n) k *= s;
        o.u = m.uv[size_t(i) * 2]; o.v = m.uv[size_t(i) * 2 + 1]; for (int k = 0; k < 4; k++) o.c[k] = m.tinted ? float(m.col[size_t(i) * 4 + k]) / 255 : 1;
    }
    std::vector<Tri> all; all.reserve(size_t(m.f)); auto keep = [&](uint32_t a, uint32_t b, uint32_t c, int p) { all.push_back(Tri{a, b, c, p, 0, 0, 0, 0, 0, 0, 0}); };
    for (int i = 0; i < m.f; i++) {
        const uint32_t *k = &m.ix[size_t(i) * 3]; const bool in[3] = {g->p[k[0]].z > NEAR, g->p[k[1]].z > NEAR, g->p[k[2]].z > NEAR}; const int s = in[0] + in[1] + in[2]; if (s == 3) { keep(k[0], k[1], k[2], m.paint[size_t(i)]); continue; } if (s == 0) continue;
        uint32_t out[4]; int n = 0;         // カメラのすぐ前で切る
        for (int e = 0; e < 3; e++) { const int f = (e + 1) % 3; if (in[e]) out[n++] = k[e]; if (in[e] != in[f]) { const Vert a = g->p[k[e]], b = g->p[k[f]]; const float r = (NEAR - a.z) / (b.z - a.z); Vert o; const float *pa = &a.x, *pb = &b.x; float *po = &o.x; for (size_t j = 0; j < sizeof(Vert) / sizeof(float); j++) po[j] = pa[j] + (pb[j] - pa[j]) * r; o.z = NEAR; out[n++] = uint32_t(g->p.size()); g->p.push_back(o); } }
        keep(out[0], out[1], out[2], m.paint[size_t(i)]); if (n == 4) keep(out[0], out[2], out[3], m.paint[size_t(i)]);
    }
    const size_t n = g->p.size(); g->sx.resize(n); g->sy.resize(n); g->iz.resize(n);
    for (size_t i = 0; i < n; i++) { const Vert &p = g->p[i]; const double iz = 1 / std::max(double(NEAR) * 0.5, double(p.z)); g->iz[i] = float(iz); g->sx[i] = float(((v->focal * p.x * iz + v->x) * v->scale + w / 2.0) * SS); g->sy[i] = float(((v->focal * p.y * iz + v->y) * v->scale + h / 2.0) * SS); }
    for (auto &t : all) {
        const Vert &a = g->p[t.a], &b = g->p[t.b], &c = g->p[t.c]; const float xs[3] = {g->sx[t.a], g->sx[t.b], g->sx[t.c]}, ys[3] = {g->sy[t.a], g->sy[t.b], g->sy[t.c]};
        t.top = std::min(ys[0], std::min(ys[1], ys[2])); t.low = std::max(ys[0], std::max(ys[1], ys[2])); if (t.low < 0 || t.top > float(h * SS) || std::max(xs[0], std::max(xs[1], xs[2])) < 0 || std::min(xs[0], std::min(xs[1], xs[2])) > float(w * SS)) continue;
        const float ux = b.x - a.x, uy = b.y - a.y, uz = b.z - a.z, vx = c.x - a.x, vy = c.y - a.y, vz = c.z - a.z; t.gx = uy * vz - uz * vy; t.gy = uz * vx - ux * vz; t.gz = ux * vy - uy * vx; if (t.gx * a.x + t.gy * a.y + t.gz * a.z > 0) { t.gx = -t.gx; t.gy = -t.gy; t.gz = -t.gz; }
        t.far = a.z + b.z + c.z; const km_paint &k = m.paints[size_t(t.paint)];
        if (k.image >= 0) { const Mip &p = m.pics[size_t(k.image)][0]; const float s = std::abs((xs[1] - xs[0]) * (ys[2] - ys[0]) - (xs[2] - xs[0]) * (ys[1] - ys[0])), e = std::abs((b.u - a.u) * (c.v - a.v) - (c.u - a.u) * (b.v - a.v)) * float(p.w) * float(p.h); t.lod = e > 0 && s > 0 ? std::max(0.f, 0.5f * std::log2(e / s) - 0.25f) : 0; }
        (k.mode == 2 ? g->clear : g->solid).push_back(t);
    }
    std::stable_sort(g->clear.begin(), g->clear.end(), [](const Tri &a, const Tri &b) { return a.far > b.far; });
    return g;
}
void km_band(const void *q, int index, int count, uint8_t *out, int stride) {
    const Plan &g = *static_cast<const Plan *>(q); const int a = g.h * index / count, b = g.h * (index + 1) / count; if (a >= b) return;
    for (int y = a; y < b; y++) memset(out + size_t(y) * stride, 0, size_t(g.w) * 4);
    const int step = 32; std::vector<uint8_t> buf(size_t(g.w) * SS * step * SS * 4); std::vector<float> deep(size_t(g.w) * SS * step * SS); std::vector<const Tri *> use[2];
    // この帯に入る三角形を先に選んでおく
    int k = 0; for (auto *v : {&g.solid, &g.clear}) { for (auto &t : *v) if (t.low >= float(a * SS) && t.top <= float(b * SS)) use[k].push_back(&t); k++; } if (use[0].empty() && use[1].empty()) return;
    for (int y = a; y < b; y += step) {
        const int H = std::min(step, b - y), W = g.w * SS; const float y0 = float(y * SS), y1 = float((y + H) * SS); bool any = false; for (int c = 0; c < 2 && !any; c++) for (auto *t : use[c]) if (t->low >= y0 && t->top <= y1) { any = true; break; } if (!any) continue;
        memset(buf.data(), 0, size_t(W) * H * SS * 4); std::fill(deep.begin(), deep.end(), 0.f);
        for (int c = 0; c < 2; c++) for (auto *t : use[c]) if (t->low >= y0 && t->top <= y1) fill(g, *t, buf.data(), deep.data(), 0, y * SS, W, H * SS, c == 1);
        for (int j = 0; j < H; j++) { uint8_t *o = out + size_t(y + j) * stride; const uint8_t *p = &buf[size_t(j) * SS * W * 4], *r = p + size_t(W) * 4; for (int x = 0; x < g.w; x++, o += 4, p += 8, r += 8) for (int e = 0; e < 4; e++) o[e] = uint8_t((p[e] + p[e + 4] + r[e] + r[e + 4] + 2) >> 2); }
    }
}
void km_done(void *p) { delete static_cast<Plan *>(p); }
