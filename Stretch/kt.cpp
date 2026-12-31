// SoundTouch（LGPL v2.1以降）をそのまま使う
#define SOUNDTOUCH_FLOAT_SAMPLES 1
#define SOUNDTOUCH_DISABLE_X86_OPTIMIZATIONS 1
#include <algorithm>
#include <vector>
#include <cmath>
#include <cstring>
#include <cstdlib>
#include "third/st/AAFilter.cpp"
#undef PI
#undef TWOPI
#include "third/st/FIFOSampleBuffer.cpp"
#include "third/st/FIRFilter.cpp"
#include "third/st/InterpolateCubic.cpp"
#include "third/st/InterpolateLinear.cpp"
#undef PI
#include "third/st/InterpolateShannon.cpp"
#undef PI
#include "third/st/RateTransposer.cpp"
#include "third/st/TDStretch.cpp"
#include "third/st/SoundTouch.cpp"
#include "include/ks.h"
/// 機種ごとの高速化は使わない
uint detectCPUextensions(void) { return 0; }
void disableExtensions(uint) {}
#include <vector>

void ks_touch(const float *inL, const float *inR, int inFrames, float *outL, float *outR, int outFrames,
              float sampleRate, float pitchFactor) {
    if (inFrames <= 0 || outFrames <= 0) return;
    soundtouch::SoundTouch s;
    s.setSampleRate(uint(sampleRate)); s.setChannels(2);
    s.setTempo(double(inFrames) / outFrames); s.setPitch(pitchFactor);
    std::vector<float> x(4096 * 2), y(4096 * 2);
    int done = 0;
    auto drain = [&] {
        while (uint n = s.receiveSamples(y.data(), 4096))
            for (uint i = 0; i < n; ++i, ++done) if (done < outFrames) { outL[done] = y[i * 2]; outR[done] = y[i * 2 + 1]; }
    };
    for (int at = 0; at < inFrames; at += 4096) {
        const int n = std::min(4096, inFrames - at);
        for (int i = 0; i < n; ++i) { x[i * 2] = inL[at + i]; x[i * 2 + 1] = inR[at + i]; }
        s.putSamples(x.data(), uint(n)); drain();
    }
    s.flush(); drain();
    for (int i = done; i < outFrames; ++i) outL[i] = outR[i] = 0;
}
