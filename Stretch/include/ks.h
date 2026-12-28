#pragma once
#ifdef __cplusplus
extern "C" {
#endif
/// 和音も扱える伸縮・音程変更。inFrames個をoutFrames個に変える。左右の位相はそろう。blockSecondsが0なら標準
void ks_stretch(const float *inL, const float *inR, int inFrames, float *outL, float *outR, int outFrames,
                float sampleRate, float pitchFactor, float formantFactor, int keepFormant, float blockSeconds);
/// 位相をばらして極端に伸ばす。輪郭が溶けて持続音になる
void ks_smear(const float *inL, const float *inR, int inFrames, float *outL, float *outR, int outFrames);
#ifdef __cplusplus
}
#endif
