#ifndef KB_H
#define KB_H
#ifdef __cplusplus
extern "C" {
#endif
/// 曲から拍と小節頭の手がかりを出す計算。22050Hzのモノラルを入れ、1秒50コマで返す
typedef struct kb_model kb_model;
kb_model *kb_open(const char *path);
void kb_close(kb_model *m);
int kb_frames(int samples);
/// keep が0を返したら途中でやめて1を返す
int kb_run(kb_model *m, const float *pcm, int n, float *beat, float *down, int (*keep)(void *, float), void *user);
#ifdef __cplusplus
}
#endif
#endif
