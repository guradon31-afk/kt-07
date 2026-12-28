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
                float sampleRate, float pitchFactor, float formantFactor, int keepFormant) {
    if (inFrames <= 0 || outFrames <= 0) return;
    // ライブラリには伸縮だけを任せ、音程は読み直しで変える。低い和音でも音がずれない
    const double pitch = pitchFactor, formant = keepFormant ? formantFactor / pitch : formantFactor;
    const int mid = int(std::ceil(outFrames * pitch));
    const double rate = double(inFrames) / (outFrames * pitch);
    signalsmith::stretch::SignalsmithStretch<float> s(1);      // 乱数を固定し、毎回同じ音にする
    s.presetDefault(2, sampleRate);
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
