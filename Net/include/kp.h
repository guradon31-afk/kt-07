#ifndef KP_H
#define KP_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/// 明るさ1面と、縦横半分の色2面。幅と高さは偶数
typedef struct { uint8_t *y, *u, *v, *a; int w, h; } kp_image;    // aは透明度（なければNULL）。続けて縦横半分のものも置く

void kp_fill(kp_image d, uint8_t y, uint8_t u, uint8_t v);
/// 取り込み。縦横を 1/2^shift に縮め、時計回りに turn×90度回す。dは kp_size の大きさ
void kp_size(int w, int h, int shift, int turn, int *dw, int *dh);
void kp_import(const uint8_t *y, int ys, const uint8_t *uv, int uvs, int w, int h, int shift, int turn, kp_image d);
/// m: 画面の点→元映像の点。box: 元映像の使う範囲。clip: 画面側で描いてよい範囲。
/// 画面を縦に count 等分した index 番目だけを描く（複数のCPUで分担するため）
void kp_draw(kp_image d, kp_image s, const double *m, const double *box, const double *clip, double opacity, int index, int count);
/// 色に透明度を掛けたRGBAを取り込む
void kp_alpha(const uint8_t *rgba, int stride, kp_image d);
void kp_rgba(kp_image s, uint8_t *out, int stride);
void kp_nv12(kp_image s, uint8_t *y, int ys, uint8_t *uv, int uvs);
#ifdef __cplusplus
}
#endif
#endif
