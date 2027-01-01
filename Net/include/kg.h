#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
/// GIFの書き出し。色はコマごとに255色へ減らす。1色は透明に使う
void *kg_open(const char *path, int w, int h, int loop);
/// 透明度を掛けていないRGBAを1コマ足す。clear が1なら半分より薄い所を透明にする。delay は1/100秒
int kg_add(void *g, const uint8_t *rgba, int stride, int delay, int clear, int dither);
/// 書けなかったときは0
int kg_close(void *g);
#ifdef __cplusplus
}
#endif
