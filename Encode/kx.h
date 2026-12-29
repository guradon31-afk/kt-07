#ifndef KX_H
#define KX_H
#include <stdint.h>
/// x264を呼ぶ窓口
typedef struct kx_encoder kx_encoder;
typedef struct {
    int w, h, fps, frames;
    const char *preset, *tune, *profile;    // tuneはなければNULL
    double crf;                             // bitrateが0のときに使う
    int bitrate;                            // kbps
    int pass;                               // 0: 1回だけ 1: 下調べ 2: 本番
    const char *stats;
    int keyint, bframes, ref;               // refは0でプリセットのまま
    const char *extra;                      // "aq-mode=3:psy-rd=0.4,0" の形。空白区切りの --名前 値 も可
} kx_options;
typedef struct { const uint8_t *data; int size; int64_t pts, dts; int key; } kx_packet;

kx_encoder *kx_open(const kx_options *o, char *err, int errLen);
void kx_sets(kx_encoder *e, const uint8_t **sps, int *spsLen, const uint8_t **pps, int *ppsLen);
/// yがNULLなら、溜まっている分を出す。1: 出力あり 0: なし -1: 失敗
int kx_encode(kx_encoder *e, const uint8_t *y, const uint8_t *u, const uint8_t *v, int64_t pts, kx_packet *out);
int kx_waiting(kx_encoder *e);
void kx_close(kx_encoder *e);
#endif
