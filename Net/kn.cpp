#include "include/kn.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <memory>
#include <string>
#include <vector>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include "ops.h"

namespace {

// MARK: ファイル

struct Tensor { std::string type; std::vector<long long> shape; size_t from = 0, to = 0;
    size_t count() const { size_t n = 1; for (auto s : shape) n *= size_t(s); return n; } };

/// 必要な分だけのJSON読み取り（見出しは {"名前":{"dtype":..,"shape":[..],"data_offsets":[a,b]}} の形）
struct Header {
    const char *p, *e; bool ok = true;
    void ws() { while (p < e && (*p == ' ' || *p == '\n' || *p == '\t' || *p == '\r')) p++; }
    bool take(char c) { ws(); if (p < e && *p == c) { p++; return true; } return false; }
    std::string str() { std::string s; if (!take('"')) { ok = false; return s; }
        while (p < e && *p != '"') { if (*p == '\\' && p + 1 < e) p++; s += *p++; } if (p < e) p++; else ok = false; return s; }
    std::vector<long long> nums() { std::vector<long long> v; if (!take('[')) { ok = false; return v; }
        while (ok && !take(']')) { ws(); long long n = 0; bool any = false;
            while (p < e && *p >= '0' && *p <= '9' && n < (1LL << 50)) { n = n * 10 + (*p++ - '0'); any = true; }
            if (!any) { ok = false; break; } v.push_back(n); take(','); }
        return v; }
    void skip(int depth = 0) { ws(); if (p >= e || depth > 20) { ok = false; return; }
        if (*p == '"') { str(); return; }
        if (*p == '{' || *p == '[') { char c = *p == '{' ? '}' : ']'; p++;
            while (ok && !take(c)) { skip(depth + 1); take(':'); take(','); } return; }
        const char *q = p; while (p < e && !strchr(",]}", *p)) p++; if (p == q) ok = false; }
    bool parse(std::map<std::string, Tensor> &out) {
        if (!take('{')) return false;
        while (ok && !take('}')) { std::string name = str(); if (!take(':')) return false;
            if (name == "__metadata__") { skip(); take(','); continue; }
            Tensor t; if (!take('{')) return false;
            while (ok && !take('}')) { std::string k = str(); if (!take(':')) return false;
                if (k == "dtype") t.type = str();
                else if (k == "shape") t.shape = nums();
                else if (k == "data_offsets") { auto v = nums(); if (v.size() != 2) return false; t.from = size_t(v[0]); t.to = size_t(v[1]); }
                else skip();
                take(','); }
            out[name] = t; take(','); }
        return ok; }
};

struct Mapped {
    const char *base = nullptr; size_t size = 0; const char *data = nullptr; size_t body = 0; std::map<std::string, Tensor> t; std::string error;
    ~Mapped() { if (base) munmap((void *)base, size); }
    bool open(const char *path) {
        int fd = ::open(path, O_RDONLY); struct stat s;
        if (fd < 0 || fstat(fd, &s) != 0 || s.st_size < 16) { if (fd >= 0) ::close(fd); error = "ファイルを開けません"; return false; }
        size = size_t(s.st_size); void *m = mmap(nullptr, size, PROT_READ, MAP_PRIVATE, fd, 0); ::close(fd);
        if (m == MAP_FAILED) { error = "ファイルを読めません"; return false; }
        base = (const char *)m;
        uint64_t n; memcpy(&n, base, 8);
        if (n > size - 8 || n > 50'000'000) { error = "モデルのファイルではありません"; return false; }
        data = base + 8 + n; body = size - 8 - n;
        Header h{base + 8, base + 8 + n};
        if (!h.parse(t)) { error = "モデルのファイルではありません"; return false; }
        for (auto &k : t) {
            size_t w = k.second.type == "F32" ? 4 : (k.second.type == "F16" || k.second.type == "BF16") ? 2 : 0;
            if (k.second.to < k.second.from || k.second.to > body || (w && k.second.to - k.second.from != k.second.count() * w)) { error = "ファイルが途中で切れています"; return false; }
        }
        return true;
    }
    /// 名前が2通りあるので順に探す
    const Tensor *find(const std::string &a, const std::string &b = "") const {
        auto i = t.find(a); if (i == t.end() && !b.empty()) i = t.find(b); return i == t.end() ? nullptr : &i->second; }
};

const std::string WAV = "condition_provider.conditioners.self_wav.", INS = "condition_provider.conditioners.instrument_group.embed.weight",
    SET = "condition_provider.conditioners.dataset_name.embed.weight";

/// 計算に使う行列の一覧と形。足りないものがあれば、そのファイルは使えない
struct Plan { int dim = 0, layers = 0, card = 0, mels = 0; std::vector<std::pair<std::string, std::vector<long long>>> want; };
bool plan(const Mapped &f, Plan &p, std::string &err) {
    auto *e = f.find("emb.weight", "emb.0.weight"), *mel = f.find(WAV + "output_proj.weight");
    if (!e || e->shape.size() != 2 || !mel || mel->shape.size() != 2) { err = "対応していないモデルです"; return false; }
    p.dim = int(e->shape[1]); p.card = int(e->shape[0]) - 1; p.mels = int(mel->shape[1]);
    while (f.find("transformer.layers." + std::to_string(p.layers) + ".norm1.weight")) p.layers++;
    if (p.dim < 64 || p.dim % 64 || p.dim > 4096 || p.layers < 1 || p.card < 1393 || p.card > 4096) { err = "対応していないモデルです"; return false; }
    long long d = p.dim; auto &w = p.want;
    w.push_back({"emb.weight", {p.card + 1, d}});
    for (int i = 0; i < p.layers; i++) {
        std::string s = "transformer.layers." + std::to_string(i) + ".";
        w.push_back({s + "norm1.weight", {d}}); w.push_back({s + "norm1.bias", {d}});
        w.push_back({s + "self_attn.in_proj_weight", {3 * d, d}}); w.push_back({s + "self_attn.out_proj.weight", {d, d}});
        w.push_back({s + "norm2.weight", {d}}); w.push_back({s + "norm2.bias", {d}});
        w.push_back({s + "linear1.weight", {4 * d, d}}); w.push_back({s + "linear2.weight", {d, 4 * d}});
    }
    w.push_back({"out_norm.weight", {d}}); w.push_back({"out_norm.bias", {d}}); w.push_back({"linear.weight", {p.card, d}});
    w.push_back({WAV + "output_proj.weight", {d, p.mels}}); w.push_back({WAV + "output_proj.bias", {d}});
    w.push_back({WAV + "mel_spec_transform.spectrogram.window", {2048}}); w.push_back({WAV + "mel_spec_transform.mel_scale.fb", {1025, p.mels}});
    w.push_back({INS, {-1, d}}); w.push_back({SET, {-1, d}});
    return true;
}
const Tensor *source(const Mapped &f, const std::string &n) {
    return f.find(n, n == "emb.weight" ? "emb.0.weight" : n == "linear.weight" ? "linears.0.weight" : "");
}
bool matches(const Tensor *t, const std::vector<long long> &s) {
    if (!t || t->shape.size() != s.size()) return false;
    for (size_t i = 0; i < s.size(); i++) if (s[i] >= 0 ? t->shape[i] != s[i] : t->shape[i] < 2) return false;
    return true;
}
void say(char *err, int n, const std::string &s) { if (err && n > 0) snprintf(err, size_t(n), "%s", s.c_str()); }

}

struct kn_model {
    Mapped file; Plan p; int heads = 0, cap = 0, pos = 0;
    struct Layer { const float *n1w, *n1b, *in, *out, *n2w, *n2b, *f1, *f2; };
    std::vector<Layer> layers;
    const float *emb, *outw, *outb, *head, *mw, *mb, *win, *fb, *ins, *set; int insCount = 0;
    float *keys = nullptr, *vals = nullptr;      // [層][頭][時刻][64]。使った分だけ実メモリになる
    std::vector<float> prefix, logits, x, h, qkv, a, ff, period; FFT fft{2048};
    ~kn_model() { free(keys); free(vals); }
    const float *at(const std::string &n) const { return (const float *)(file.data + file.find(n)->from); }

    void mel(const float *pcm, float *out) {     // 501 × dim
        const int N = 2048, T = 501, hop = 160, S = KN_SAMPLES; std::vector<float> mag(size_t(T) * 1025), re(N), im(N), m(size_t(T) * p.mels);
        auto sample = [&](int i) { if (i < 0) i = -i; if (i >= S) i = 2 * (S - 1) - i; return pcm[i]; };
        for (int t = 0; t < T; t += 2) {
            for (int i = 0; i < N; i++) { re[i] = sample(t * hop - N / 2 + i) * win[i]; im[i] = t + 1 < T ? sample((t + 1) * hop - N / 2 + i) * win[i] : 0; }
            fft.magnitudes(re.data(), im.data(), &mag[size_t(t) * 1025], t + 1 < T ? &mag[size_t(t + 1) * 1025] : nullptr);
        }
        matmul(T, p.mels, 1025, mag.data(), 1025, fb, p.mels, false, m.data(), p.mels);
        for (auto &v : m) v = std::log(v + 1e-6f);
        matmul(T, p.dim, p.mels, m.data(), p.mels, mw, p.mels, true, out, p.dim);
        for (int t = 0; t < T; t++) for (int i = 0; i < p.dim; i++) out[size_t(t) * p.dim + i] = t < 500 ? out[size_t(t) * p.dim + i] + mb[i] : 0;
    }

    /// x に入った n 個を通し、最後の1個の結果から logits を作る
    void run(int n) {
        const int D = p.dim, H = heads, K = 64;
        for (int t = 0; t < n; t++) { float *v = &x[size_t(t) * D]; for (int i = 0; i < D / 2; i++) { float f = float(pos + t) / period[i]; v[i] += std::cos(f); v[D / 2 + i] += std::sin(f); } }
        int total = pos + n; h.resize(size_t(n) * D); qkv.resize(size_t(n) * 3 * D); ff.resize(size_t(n) * 4 * D); a.resize(size_t(n) * total);
        std::vector<float> q(size_t(n) * K), y(size_t(n) * D), g(size_t(n) * K);
        for (int l = 0; l < p.layers; l++) { auto &w = layers[l];
            for (int t = 0; t < n; t++) norm(&x[size_t(t) * D], &h[size_t(t) * D], D, w.n1w, w.n1b);
            if (n == 1) matvec(3 * D, D, w.in, D, h.data(), qkv.data()); else matmul(n, 3 * D, D, h.data(), D, w.in, D, true, qkv.data(), 3 * D);
            for (int j = 0; j < H; j++) {
                float *k = keys + (size_t(l) * H + j) * cap * K, *v = vals + (size_t(l) * H + j) * cap * K;
                for (int t = 0; t < n; t++) { const float *s = &qkv[size_t(t) * 3 * D];
                    memcpy(&q[size_t(t) * K], s + j * K, K * 4); memcpy(k + size_t(pos + t) * K, s + D + j * K, K * 4); memcpy(v + size_t(pos + t) * K, s + 2 * D + j * K, K * 4); }
                if (n == 1) matvec(total, K, k, K, q.data(), a.data()); else matmul(n, total, K, q.data(), K, k, K, true, a.data(), total);
                for (int t = 0; t < n; t++) { float *r = &a[size_t(t) * total]; int c = pos + t + 1; for (int i = 0; i < c; i++) r[i] *= 0.125f; softmax(r, c); for (int i = c; i < total; i++) r[i] = 0; }
                if (n == 1) vecmat(total, K, a.data(), v, K, g.data()); else matmul(n, K, total, a.data(), total, v, K, false, g.data(), K);
                for (int t = 0; t < n; t++) memcpy(&h[size_t(t) * D + j * K], &g[size_t(t) * K], K * 4);
            }
            if (n == 1) matvec(D, D, w.out, D, h.data(), y.data()); else matmul(n, D, D, h.data(), D, w.out, D, true, y.data(), D);
            for (size_t i = 0; i < y.size(); i++) x[i] += y[i];
            for (int t = 0; t < n; t++) norm(&x[size_t(t) * D], &h[size_t(t) * D], D, w.n2w, w.n2b);
            if (n == 1) matvec(4 * D, D, w.f1, D, h.data(), ff.data()); else matmul(n, 4 * D, D, h.data(), D, w.f1, D, true, ff.data(), 4 * D);
            gelu(ff.data(), n * 4 * D);
            if (n == 1) matvec(D, 4 * D, w.f2, 4 * D, ff.data(), y.data()); else matmul(n, D, 4 * D, ff.data(), 4 * D, w.f2, 4 * D, true, y.data(), D);
            for (size_t i = 0; i < y.size(); i++) x[i] += y[i];
        }
        norm(&x[size_t(n - 1) * D], h.data(), D, outw, outb);
        matvec(p.card, D, head, D, h.data(), logits.data());
        pos = total;
    }
};

int kn_import(const char *src, const char *dst, char *err, int errLen) {
    Mapped f; Plan p; std::string e;
    if (!f.open(src)) { say(err, errLen, f.error); return 1; }
    if (!plan(f, p, e)) { say(err, errLen, e); return 1; }
    std::string head = "{"; size_t at = 0;
    for (auto &w : p.want) { auto *t = source(f, w.first);
        if (!matches(t, w.second) || (t->type != "F32" && t->type != "F16" && t->type != "BF16")) { say(err, errLen, "対応していないモデルです（" + w.first + "）"); return 1; }
        std::string s; for (auto v : t->shape) s += (s.empty() ? "" : ",") + std::to_string(v);
        size_t n = t->count() * 4;
        head += (at ? "," : "") + std::string("\"") + w.first + "\":{\"dtype\":\"F32\",\"shape\":[" + s + "],\"data_offsets\":[" + std::to_string(at) + "," + std::to_string(at + n) + "]}"; at += n; }
    head += "}"; while ((8 + head.size()) % 64) head += ' ';
    FILE *o = fopen(dst, "wb"); if (!o) { say(err, errLen, "書き込めません"); return 1; }
    uint64_t n = head.size(); bool ok = fwrite(&n, 8, 1, o) == 1 && fwrite(head.data(), 1, head.size(), o) == head.size();
    std::vector<float> buf(65536);
    for (auto &w : p.want) { auto *t = source(f, w.first); const char *s = f.data + t->from; size_t c = t->count();
        for (size_t i = 0; ok && i < c; i += buf.size()) { size_t k = std::min(buf.size(), c - i);
            if (t->type == "F32") memcpy(buf.data(), s + i * 4, k * 4);
            else for (size_t j = 0; j < k; j++) { uint16_t v; memcpy(&v, s + (i + j) * 2, 2);
                if (t->type == "F16") buf[j] = half(v); else { uint32_t u = uint32_t(v) << 16; memcpy(&buf[j], &u, 4); } }
            ok = fwrite(buf.data(), 4, k, o) == k; } }
    if (fclose(o) != 0) ok = false;
    if (!ok) { unlink(dst); say(err, errLen, "書き込めませんでした。空き容量を確かめてください"); return 1; }
    return 0;
}

kn_model *kn_open(const char *path, char *err, int errLen) {
    auto m = std::unique_ptr<kn_model>(new kn_model); std::string e;
    if (!m->file.open(path)) { say(err, errLen, m->file.error); return nullptr; }
    if (!plan(m->file, m->p, e)) { say(err, errLen, e); return nullptr; }
    for (auto &w : m->p.want) { auto *t = m->file.find(w.first); if (!matches(t, w.second) || t->type != "F32" || (uintptr_t(m->file.data) + t->from) % 4) { say(err, errLen, "モデルを入れ直してください"); return nullptr; } }
    auto &p = m->p; m->heads = p.dim / 64; m->cap = 540 + KN_LIMIT;
    size_t n = size_t(p.layers) * m->heads * m->cap * 64;
    m->keys = (float *)calloc(n, 4); m->vals = (float *)calloc(n, 4);
    if (!m->keys || !m->vals) { say(err, errLen, "メモリが足りません"); return nullptr; }
    for (int i = 0; i < p.layers; i++) { std::string s = "transformer.layers." + std::to_string(i) + ".";
        m->layers.push_back({m->at(s + "norm1.weight"), m->at(s + "norm1.bias"), m->at(s + "self_attn.in_proj_weight"), m->at(s + "self_attn.out_proj.weight"),
            m->at(s + "norm2.weight"), m->at(s + "norm2.bias"), m->at(s + "linear1.weight"), m->at(s + "linear2.weight")}); }
    m->emb = m->at("emb.weight"); m->outw = m->at("out_norm.weight"); m->outb = m->at("out_norm.bias"); m->head = m->at("linear.weight");
    m->mw = m->at(WAV + "output_proj.weight"); m->mb = m->at(WAV + "output_proj.bias");
    m->win = m->at(WAV + "mel_spec_transform.spectrogram.window"); m->fb = m->at(WAV + "mel_spec_transform.mel_scale.fb");
    m->ins = m->at(INS); m->set = m->at(SET); m->insCount = int(m->file.find(INS)->shape[0]);
    m->logits.resize(p.card); m->period.resize(p.dim / 2);
    for (int i = 0; i < p.dim / 2; i++) m->period[i] = std::pow(10000.0f, float(i) / float(p.dim / 2 - 1));
    return m.release();
}
void kn_close(kn_model *m) { delete m; }
void kn_info(const kn_model *m, int *d, int *l, int *c) { *d = m->p.dim; *l = m->p.layers; *c = m->p.card; }
const float *kn_logits(const kn_model *m) { return m->logits.data(); }

void kn_begin(kn_model *m, const float *pcm, const int32_t *groups, int n) {
    const int D = m->p.dim; n = std::max(0, std::min(n, 36)); int k = std::max(1, n);
    m->pos = 0; m->prefix.assign(size_t(502 + k) * D, 0);
    m->mel(pcm, m->prefix.data());
    memcpy(&m->prefix[size_t(501) * D], m->set + D, D * 4);
    for (int i = 0; i < k; i++) { int g = n ? groups[i] + 2 : 1; if (g < 1 || g >= m->insCount) g = 1; memcpy(&m->prefix[size_t(502 + i) * D], m->ins + size_t(g) * D, D * 4); }
}
int kn_step(kn_model *m, const int32_t *tokens, int n, const uint8_t *banned) {
    const int D = m->p.dim; int lead = int(m->prefix.size() / D);
    if (n < 1 || m->pos + lead + n > m->cap) return -1;
    m->x.resize(size_t(lead + n) * D);
    memcpy(m->x.data(), m->prefix.data(), m->prefix.size() * 4); m->prefix.clear();
    for (int i = 0; i < n; i++) { int t = tokens[i]; if (t < 0 || t > m->p.card) return -1; memcpy(&m->x[size_t(lead + i) * D], m->emb + size_t(t) * D, D * 4); }
    m->run(lead + n);
    int best = -1; for (int i = 0; i < 1393; i++) if (!(banned && banned[i]) && (best < 0 || m->logits[i] > m->logits[best])) best = i;
    return best;
}
