#!/bin/bash
# WSL：編 axicrypt_drv.ko 和 axicrypt，輸出到 final/build/<kernel 版本>/
#   bash sw/build_wsl.sh                      課堂 Debian 卡（ADI 4.0.0，source 由 HW4/setup_wsl_40.sh 準備）
#   KDIR=~/linux-xlnx bash sw/build_wsl.sh    4.19 的卡（source 由 HW4/setup_wsl.sh 準備）
# 換成其他 kernel：先準備好同版本、同 config、已 prepare 的 source，KDIR 指過去即可
set -e
SW="$(cd "$(dirname "$0")" && pwd)"
KDIR="${KDIR:-$HOME/linux-adi40}"
CROSS="${CROSS:-$HOME/gcc-arm-8.3/bin/arm-linux-gnueabihf-}"
REL=$(cat "$KDIR/include/config/kernel.release")
W=~/axicrypt_sw && rm -rf "$W" && mkdir -p "$W" && cp "$SW"/{axicrypt_drv.c,axicrypt.h,axicrypt.c,stb_image.h,Makefile} "$W"/
make -C "$W" KDIR="$KDIR" CROSS="$CROSS"
OUT="$SW/../build/$REL" && mkdir -p "$OUT"
cp "$W/axicrypt_drv.ko" "$W/axicrypt" "$OUT/"
modinfo "$OUT/axicrypt_drv.ko" | grep -E "vermagic|parm"
md5sum "$OUT"/*
echo "SW_OK $OUT"
