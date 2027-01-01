#pragma once
#include "kp.h"
#ifdef __cplusplus
extern "C" {
#endif
/// 重ねがけする効果1つ。長さはどれも「元の画面での画素数」で渡し、開くときの unit で手元の画素に直す
typedef struct {
    int kind;
    double v[10];           // つまみ
    int pick, flag;         // 種類と切り替え
    double tint[3], other[3]; int tinted;      // 色（0〜1）。tinted が0なら元の色を使う
    int seen; double view[4];       // 画面に見えている範囲（元の絵の画素）。敷き詰めるときに、見える所だけを作る
    double t, left;         // 始まってからの秒と、終わりまでの秒
} kf_step;
enum { KF_GLOW = 1, KF_SHINE, KF_FLASH, KF_DIFFUSE, KF_SLANT, KF_BLUR, KF_EDGE, KF_MOSAIC, KF_LUMA, KF_LIGHT, KF_SHADOW, KF_RIM, KF_BEVEL, KF_OUTLINE, KF_SHARP, KF_MASK, KF_RADIAL, KF_ALONG, KF_LENS, KF_MIRROR, KF_RASTER, KF_RIPPLE, KF_POLAR, KF_SPLIT, KF_MONO, KF_GRADIENT, KF_NOISE, KF_WIPE, KF_INVERT, KF_TILE, KF_TUNE, KF_SPREAD };
/// box は使う範囲（左・上・右・下）。limit は広げてよい大きさ
void *kf_open(kp_image s, const double *box, double unit, int limit);
void *kf_open_rgba(const uint8_t *p, int w, int h, double unit, int limit);
void kf_run(void *k, const kf_step *s);
/// 広がったあとの大きさと、元の左上の角の位置
void kf_size(void *k, int *w, int *h, double *ox, double *oy);
void kf_read(void *k, float *out);
void kf_close(void *k, kp_image *out);
#ifdef __cplusplus
}
#endif
