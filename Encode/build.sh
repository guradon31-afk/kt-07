#!/bin/bash
# x264をiPhone用に組み立てる。できたものは out264 に入る
set -e
cd "$(dirname "$0")/.."; ROOT=$PWD; SDK=$(xcrun --sdk iphoneos --show-sdk-path)
rm -rf out264 build264; mkdir build264; cd build264
export CC="$(xcrun --sdk iphoneos -f clang)" AR="$(xcrun --sdk iphoneos -f ar)" RANLIB="$(xcrun --sdk iphoneos -f ranlib)" STRIP="$(xcrun --sdk iphoneos -f strip)"
F="-arch arm64 -isysroot $SDK -miphoneos-version-min=18.0"
AS="$CC" bash ../Encode/x264/configure --host=aarch64-apple-darwin --enable-static --enable-pic --disable-cli --disable-opencl \
  --bit-depth=8 --chroma-format=420 --extra-cflags="$F" --extra-asflags="$F" --extra-ldflags="$F" --prefix="$ROOT/out264" > conf.txt 2>&1 || { tail -30 conf.txt config.log; exit 1; }
grep -E "^(platform|system|asm|bit depth)" conf.txt
make -j4 > make.txt 2>&1 || { grep -E "error" make.txt | head -30; tail -20 make.txt; exit 1; }
make install > /dev/null; lipo -info "$ROOT/out264/lib/libx264.a"
