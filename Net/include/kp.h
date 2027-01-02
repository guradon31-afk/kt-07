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
/// blend 0:通常 1:加算 2:乗算 3:スクリーン
/// m: 画面の点→元映像の点。box: 元映像の使う範囲。clip: 画面側で描いてよい範囲。
/// 画面を縦に count 等分した index 番目だけを描く（複数のCPUで分担するため）
void kp_draw(kp_image d, kp_image s, const double *m, const double *box, const double *clip, double opacity, int blend, int index, int count);
/// 絵の濃い所の形について、ふちまでの距離（画素）を求める。中は負。k 画素ごとにまとめ、まわりに2つずつ余白を付けた ew×eh に書く
void kp_field(const uint8_t *alpha, int w, int h, int k, double level, float *out, int ew, int eh);
typedef struct {
    double near[9], rear[9];        // 画面の点→表・裏の面の上の、元映像の点
    double box[4], skew[4];         // 使う範囲と、板の上の向き→元映像の向き（2×2）
    double light[3], shade;         // 板の横・縦・表向きに対する光の当たり方と、明るさの差
    int face, tint; double cy, cu, cv;
    double opacity; int blend;
    const float *edge; int ew, eh; double step;
    int area[4];                    // 描く範囲。偶数にそろえる
} kp_block;
/// 厚みのある絵を描く。画面の点ごとに、表の面から裏の面まで進んで最初に当たった所の色を置く
void kp_solid(kp_image d, kp_image s, const kp_block *b, int index, int count);
/// 遠近のある置き方で描く。m は画面の点→元映像の点の3×3の式。flat があれば、その式で移した先が frame の中にある所だけを描く
void kp_tilt(kp_image d, kp_image s, const double *m, const double *box, const double *flat, const double *frame, double opacity, int blend, int index, int count);
typedef struct { double bright, contrast, saturation, hue, ty, tu, tv, ku, kv, range, soft; int mono, key, blur, mosaic; } kp_look;
/// 色や輪郭の効果。dは同じ大きさで、抜き色を使うときは透明度も用意しておく
void kp_paint(kp_image s, const kp_look *k, kp_image d);
/// 画面全体のゆがみ。中心からの距離 r（対角線の半分がおよそ1.15）の点に、元の atan(lens·r)/lens·shrink の点を映す。lensが0ならただの拡大縮小
/// blur と swirl は、中心へ向かう向きと回る向きに、どこまでの点を混ぜるか。gain は明るさ
typedef struct { double cx, cy, lens, shrink, turn, blur, swirl, gain; } kp_warp;
/// 2回に分けて混ぜる。step 0で sからd、step 1で もう一度 sからd。kp_smears が0なら step 0だけでよい
int kp_smears(const kp_warp *k);
void kp_bend(kp_image s, const kp_warp *k, int step, kp_image d, int index, int count);
/// 横の帯ずれと色ずれ。rows は上から下までを等分した段ごとのずれ、cells は across×down の四角ごとに足すずれ、tint は赤・緑・青のずれ。どれも画面の幅を1とし、はみ出した分は反対側から出る
/// 横へ流す。shift と spread（ぶれの幅）と tint（赤・緑・青のずれ）は画面の幅に対する割合。外にはみ出した所は鏡のように折り返す
void kp_slide(kp_image s, double shift, double spread, const float *tint, kp_image d, int index, int parts);
/// 一色の四角を置く。場所は0〜1
void kp_patch(kp_image d, double x0, double y0, double x1, double y1, int y, int u, int v);
/// 四角の左端の色を、そのまま右まで引き伸ばす
void kp_streak(kp_image d, double x0, double y0, double x1, double y1);
void kp_glitch(kp_image s, const float *rows, int count, const float *cells, int across, int down, const float *tint, kp_image d, int index, int parts);
/// 色に透明度を掛けたRGBAを取り込む
void kp_alpha(const uint8_t *rgba, int stride, kp_image d);
/// 画面の一部（座標は偶数）を取り分ける・戻す・重さを掛けて足し込む・足したものを書き戻す。重さの合計は65536
void kp_keep(kp_image d, int x0, int y0, int x1, int y1, uint8_t *to);
void kp_back(kp_image d, int x0, int y0, int x1, int y1, const uint8_t *from);
void kp_gather(kp_image d, int x0, int y0, int x1, int y1, uint32_t weight, uint32_t *sum);
void kp_settle(kp_image d, int x0, int y0, int x1, int y1, const uint32_t *sum);
/// 同じ絵を黒と白の背景に描いたものから、透明度つきのRGBAを求める。mult が1なら色に透明度を掛けたまま渡す
void kp_matte(kp_image black, kp_image white, uint8_t *rgba, int stride, int mult);
/// 透明なことを示す市松模様
void kp_checker(kp_image d, int cell);
/// 透明度つきのBGRAを、縮めて回して取り込む。straight は色に透明度が掛かっていないとき1
void kp_import4(const uint8_t *bgra, int stride, int w, int h, int shift, int turn, int straight, kp_image d);
/// 2つの波形の似ている度合い
void kv_dot(const float *a, const float *b, int n, float *out);
void kp_rgba(kp_image s, uint8_t *out, int stride);
void kp_nv12(kp_image s, uint8_t *y, int ys, uint8_t *uv, int uvs);
#ifdef __cplusplus
}
#endif
#endif
