// Rubber Band Library（GPL v2以降）をそのまま使う
#include "third/rb/single/RubberBandSingle.cpp"
#include "include/ks.h"
#include <algorithm>
#include <vector>

void ks_band(const float *inL, const float *inR, int inFrames, float *outL, float *outR, int outFrames,
             float sampleRate, float pitchFactor, float formantFactor, int keepFormant, int fine) {
    if (inFrames <= 0 || outFrames <= 0) return;
    using RB = RubberBand::RubberBandStretcher;
    int opt = RB::OptionProcessOffline | RB::OptionChannelsTogether | RB::OptionThreadingNever | RB::OptionPitchHighQuality;
    opt |= fine ? RB::OptionEngineFiner : RB::OptionEngineFaster;
    if (keepFormant) opt |= RB::OptionFormantPreserved;
    RB s(size_t(sampleRate), 2, opt, double(outFrames) / inFrames, pitchFactor);
    s.setExpectedInputDuration(size_t(inFrames));
    // 声質だけを動かせるのは高音質の方だけ
    if (fine && (formantFactor > 1.0001f || formantFactor < 0.9999f)) s.setFormantScale(keepFormant ? formantFactor / pitchFactor : formantFactor);
    const float *in[2] = {inL, inR};
    s.study(in, size_t(inFrames), true);
    std::vector<float> a(4096), b(4096);
    float *out[2] = {a.data(), b.data()};
    int done = 0, fed = 0;
    auto drain = [&] {
        while (s.available() > 0) {
            const int got = int(s.retrieve(out, 4096)), use = std::min(got, outFrames - done);
            if (use > 0) { std::copy_n(a.data(), use, outL + done); std::copy_n(b.data(), use, outR + done); done += use; }
            if (got <= 0) break;
        }
    };
    while (fed < inFrames) {
        const int n = std::min(4096, inFrames - fed);
        const float *p[2] = {inL + fed, inR + fed};
        s.process(p, size_t(n), fed + n >= inFrames);
        fed += n; drain();
    }
    drain();
    std::fill(outL + done, outL + outFrames, 0.f); std::fill(outR + done, outR + outFrames, 0.f);
}
