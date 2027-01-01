#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/// 3Dモデルを描く。色は透明度を掛けないRGBA、絵は上の行から
typedef struct { float color[4]; int image; int mode; } km_paint;       // image は絵の番号（なければ-1）。mode 0:不透明 1:半分より薄い所を抜く 2:半透明
typedef struct { const uint8_t *px; int w, h; } km_picture;
/// pos と nrm は点ごとに3つ、uv は2つ、col は4つ（なければ0）。index は三角形ごとに3つ、paint は三角形ごとの塗りの番号
void *km_open(const float *pos, const float *nrm, const float *uv, const uint8_t *col, int points, const uint32_t *index, const int32_t *paint, int faces, const km_paint *paints, int npaints, const km_picture *pics, int npics);
void km_close(void *m);
typedef struct {
    double m[12];                   // モデルの点→カメラから見た位置（右・下・奥）。3行4列
    double focal, x, y, scale;      // 画面の位置 = (focal·右/奥 + x)·scale + 画面の中央
    double sun[3], shade, gloss;    // 光の来る向き（カメラから見た向き）、明るさの差、つや
    float tint[4];                  // 色を掛ける。4つ目は元の色から近づける割合
} km_view;
/// 描く準備。1つの画面を km_band で count 本に分け、別々の所から同時に呼んでよい
void *km_plan(const void *m, const km_view *v, int w, int h);
/// 透明度を掛けたRGBAに書く。何もない所は0にする
void km_band(const void *plan, int index, int count, uint8_t *rgba, int stride);
void km_done(void *plan);
#ifdef __cplusplus
}
#endif
