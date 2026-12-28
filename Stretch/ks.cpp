#include "include/ks.h"
#include "third/signalsmith-stretch.h"
#include <cmath>

/// 窓付きsincによる読み直し。step倍の速さになる。上げるときは折り返しを除く
static void resample(const std::vector<float> &x, double step, float *out, int n) {
    const int half = 24, fine = 512;
    const double cut = step > 1 ? 1 / step : 1, reach = half / cut;
    std::vector<float> table(half * fine + 2, 0.f);
    for (int i = 0; i <= half * fine; ++i) {
        const double t = double(i) / fine, p = M_PI * t;
        table[i] = float((i ? std::sin(p) / p : 1) * (0.5 + 0.5 * std::cos(p / half)));
    }
    for (int i = 0; i < n; ++i) {
        const double c = i * step;
        const int a = std::max(0, int(std::ceil(c - reach))), b = std::min(int(x.size()) - 1, int(std::floor(c + reach)));
        double sum = 0;
        for (int k = a; k <= b; ++k) {
            const double t = std::fabs(k - c) * cut * fine;
            const int j = int(t);
            const float f = float(t - j);
            sum += x[k] * (table[j] * (1 - f) + table[j + 1] * f);
        }
        out[i] = float(sum * cut);
    }
}

void ks_stretch(const float *inL, const float *inR, int inFrames, float *outL, float *outR, int outFrames,
                float sampleRate, float pitchFactor, float formantFactor, int keepFormant, float blockSeconds) {
    if (inFrames <= 0 || outFrames <= 0) return;
    // ライブラリには伸縮だけを任せ、音程は読み直しで変える。低い和音でも音がずれない
    const double pitch = pitchFactor, formant = keepFormant ? formantFactor / pitch : formantFactor;
    const int mid = int(std::ceil(outFrames * pitch));
    const double rate = double(inFrames) / (outFrames * pitch);
    signalsmith::stretch::SignalsmithStretch<float> s(1);      // 乱数を固定し、毎回同じ音にする
    if (blockSeconds > 0) s.configure(2, int(sampleRate * blockSeconds), int(sampleRate * blockSeconds / 4));
    else s.presetDefault(2, sampleRate);
    if (std::fabs(formant - 1) > 1e-4) s.setFormantFactor(float(formant), false);
    // 短い音でも処理できるよう、後ろに無音を足して最後に切り落とす
    const int extra = int((s.blockSamples() * 2 + s.outputSeekLength(float(rate))) / rate) + 64;
    const int m = mid + extra, n = int(std::lround(m * rate));
    std::vector<std::vector<float>> in(2, std::vector<float>(n, 0.f)), out(2, std::vector<float>(m, 0.f));
    std::copy(inL, inL + std::min(inFrames, n), in[0].begin());
    std::copy(inR, inR + std::min(inFrames, n), in[1].begin());
    s.exact(in, n, out, m);
    resample(out[0], pitch, outL, outFrames);
    resample(out[1], pitch, outR, outFrames);
}

static void fft(std::vector<std::complex<float>> &a, bool inverse) {
    const size_t n = a.size();
    for (size_t i = 1, j = 0; i < n; ++i) {
        size_t bit = n >> 1;
        for (; j & bit; bit >>= 1) j ^= bit;
        j ^= bit;
        if (i < j) std::swap(a[i], a[j]);
    }
    for (size_t len = 2; len <= n; len <<= 1) {
        const double ang = 2 * M_PI / len * (inverse ? 1 : -1);
        std::vector<std::complex<float>> w(len / 2);
        for (size_t k = 0; k < len / 2; ++k) w[k] = {float(std::cos(ang * k)), float(std::sin(ang * k))};
        for (size_t i = 0; i < n; i += len) for (size_t k = 0; k < len / 2; ++k) {
            const auto u = a[i + k], v = a[i + k + len / 2] * w[k];
            a[i + k] = u + v; a[i + k + len / 2] = u - v;
        }
    }
}

void ks_smear(const float *inL, const float *inR, int inFrames, float *outL, float *outR, int outFrames) {
    if (inFrames <= 0 || outFrames <= 0) return;
    int W = 16384;                                   // 約0.34秒。短い素材では縮める
    while (W > 1024 && W > inFrames) W /= 2;
    const int hop = W / 4;
    const double rate = double(inFrames) / outFrames;
    std::mt19937 rng(1);
    std::uniform_real_distribution<float> turn(0, float(2 * M_PI));
    std::vector<float> win(W), phase(W / 2 + 1);
    for (int i = 0; i < W; ++i) win[i] = float(0.5 - 0.5 * std::cos(2 * M_PI * i / W));
    std::vector<float> sum[2] = {std::vector<float>(outFrames + W * 2, 0.f), std::vector<float>(outFrames + W * 2, 0.f)};
    const float *in[2] = {inL, inR};
    float *out[2] = {outL, outR};
    std::vector<std::complex<float>> buf(W);
    for (int at = -W / 2; at < outFrames; at += hop) {
        for (auto &p : phase) p = turn(rng);
        // 読む位置を素材の中に収め、端で音が細らないようにする
        const double c = std::min(std::max((at + W / 2) * rate, W / 2.0), std::max(W / 2.0, inFrames - W / 2.0));
        const int s = int(c) - W / 2;
        for (int ch = 0; ch < 2; ++ch) {
            for (int i = 0; i < W; ++i) buf[i] = s + i < inFrames ? in[ch][s + i] * win[i] : 0.f;
            fft(buf, false);
            for (int k = 1; k < W / 2; ++k) { buf[k] *= std::polar(1.f, phase[k]); buf[W - k] = std::conj(buf[k]); }
            buf[0] = buf[W / 2] = 0;
            fft(buf, true);
            for (int i = 0; i < W; ++i) sum[ch][at + W / 2 + i] += buf[i].real() / W * win[i];
        }
    }
    // 位相をばらすと音量が変わるので、元の大きさに合わせる
    double a = 0, b = 0;
    for (int ch = 0; ch < 2; ++ch) {
        for (int i = 0; i < inFrames; ++i) a += double(in[ch][i]) * in[ch][i];
        for (int i = 0; i < outFrames; ++i) b += double(sum[ch][W / 2 + i]) * sum[ch][W / 2 + i];
    }
    const float g = b > 0 ? float(std::sqrt(a / inFrames / (b / outFrames))) : 0.f;
    for (int ch = 0; ch < 2; ++ch) for (int i = 0; i < outFrames; ++i) out[ch][i] = sum[ch][W / 2 + i] * g;
}

#include "third/w1/w1fastlimiter.h"
void *ks_limiter_new(void) { return new W1FastLimiter(); }
void ks_limiter_free(void *u) { delete static_cast<W1FastLimiter *>(u); }
void ks_limiter_reset(void *u) { static_cast<W1FastLimiter *>(u)->reset(); }
void ks_limiter_set(void *u, double t, double c, double rel, double sr) { static_cast<W1FastLimiter *>(u)->update(t, c, rel, sr); }
void ks_limiter_run(void *u, float *l, float *r, int n) { static_cast<W1FastLimiter *>(u)->process(l, r, l, r, n); }
