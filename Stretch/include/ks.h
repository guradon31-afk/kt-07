#pragma once
#ifdef __cplusplus
extern "C" {
#endif
/// 和音も扱える伸縮・音程変更。inFrames個をoutFrames個に変える。左右の位相はそろう
void ks_stretch(const float *inL, const float *inR, int inFrames, float *outL, float *outR, int outFrames,
                float sampleRate, float pitchFactor, float formantFactor, int keepFormant);
#ifdef __cplusplus
}
#endif
