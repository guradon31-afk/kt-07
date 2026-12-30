#ifndef KD_H
#define KD_H
#ifdef __cplusplus
extern "C" {
#endif
/// 声から、音素の変わり目の手がかりを出す計算。16kHzのモノラルを入れ、1秒100コマで返す
typedef struct kd_model kd_model;
enum { KD_WIDTH = 558 };            // 1コマの個数。最後の1つは「変わらない」
kd_model *kd_open(const char *path);
void kd_close(kd_model *m);
int kd_frames(int samples);
/// out は kd_frames(n)×KD_WIDTH 個。確率の対数。一度に渡すのは20秒くらいまで
void kd_run(const kd_model *m, const float *pcm, int n, float *out);
#ifdef __cplusplus
}
#endif
#endif
