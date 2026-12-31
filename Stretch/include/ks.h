#pragma once
#ifdef __cplusplus
extern "C" {
#endif
/// 和音も扱える伸縮・音程変更。inFrames個をoutFrames個に変える。左右の位相はそろう。blockSecondsが0なら標準
void ks_stretch(const float *inL, const float *inR, int inFrames, float *outL, float *outR, int outFrames,
                float sampleRate, float pitchFactor, float formantFactor, int keepFormant, float blockSeconds);
/// 山ごとに位相をまとめて進める伸縮・音程変更。音の出だしがにじまない
void ks_peak(const float *inL, const float *inR, int inFrames, float *outL, float *outR, int outFrames,
             float sampleRate, float pitchFactor, float formantFactor, int keepFormant);
/// Rubber Band Library。fineが1なら新しい高音質の方式、0なら標準の方式
void ks_band(const float *inL, const float *inR, int inFrames, float *outL, float *outR, int outFrames,
             float sampleRate, float pitchFactor, float formantFactor, int keepFormant, int fine);
/// SoundTouch
void ks_touch(const float *inL, const float *inR, int inFrames, float *outL, float *outR, int outFrames,
              float sampleRate, float pitchFactor);
/// 位相をばらして極端に伸ばす。輪郭が溶けて持続音になる
void ks_smear(const float *inL, const float *inR, int inFrames, float *outL, float *outR, int outFrames);
/// W1 Limiter。64サンプル遅れる
void *ks_limiter_new(void);
void ks_limiter_free(void *unit);
void ks_limiter_reset(void *unit);
void ks_limiter_set(void *unit, double threshold, double ceiling, double release, double sampleRate);
void ks_limiter_run(void *unit, float *l, float *r, int frames);
#ifdef __cplusplus
}
#endif
