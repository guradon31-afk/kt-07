#ifndef KN_H
#define KN_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/// 音から音符の記号を順に作る計算（1区間 = 16kHzで80000サンプル = 5秒）
typedef struct kn_model kn_model;
enum { KN_SAMPLES = 80000, KN_LIMIT = 2000 };

/// 配布ファイルを確かめ、すぐ読める形にして dst に書く。0で成功
int kn_import(const char *src, const char *dst, char *err, int errLen);
kn_model *kn_open(const char *path, char *err, int errLen);
void kn_close(kn_model *m);
void kn_info(const kn_model *m, int *dim, int *layers, int *card);
/// 新しい区間を始める。groups は楽器の指定（なければ n=0）
void kn_begin(kn_model *m, const float *pcm, const int32_t *groups, int n);
/// 記号を入れて次の記号を得る。区間の最初は card（開始の記号）から始める。長すぎるときは -1
int kn_step(kn_model *m, const int32_t *tokens, int n, const uint8_t *banned);
const float *kn_logits(const kn_model *m);
#ifdef __cplusplus
}
#endif
#endif
