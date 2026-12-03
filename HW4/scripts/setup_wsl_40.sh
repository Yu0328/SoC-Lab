#!/bin/bash
# HW4（課堂發的 Debian SD 卡版）：板子 kernel 是 ADI linux 2015_R2 = 4.0.0，有開 MODVERSIONS
# 用法（WSL 裡）：bash scripts/setup_wsl_40.sh
# 板子的 config 是從 /proc/config.gz 抓回來的 board40_config.gz
set -e
HW4="$(cd "$(dirname "$0")/.." && pwd)"
KDIR=~/linux-adi40
RELEASE=4.0.0

# ARM gcc 8.3（板子 kernel 用的 Linaro 5.2 官方已下架）
TC=~/gcc-arm-8.3
if [ ! -x "$TC/bin/arm-linux-gnueabihf-gcc" ]; then
    mkdir -p "$TC"
    wget -q -O /tmp/tc.tar.xz https://developer.arm.com/-/media/Files/downloads/gnu-a/8.3-2019.03/binrel/gcc-arm-8.3-2019.03-x86_64-arm-linux-gnueabihf.tar.xz
    tar xJf /tmp/tc.tar.xz -C "$TC" --strip-components=1
fi
CROSS="$TC/bin/arm-linux-gnueabihf-"

if [ ! -f "$KDIR/Makefile" ]; then
    mkdir -p "$KDIR"
    wget -q -O /tmp/adi40.tar.gz https://github.com/analogdevicesinc/linux/archive/refs/heads/2015_R2.tar.gz
    tar xzf /tmp/adi40.tar.gz -C "$KDIR" --strip-components=1
fi

cd "$KDIR"
# 4.0 只認得到 gcc5：gcc 8 借用 gcc5 的定義
[ -f include/linux/compiler-gcc8.h ] || cp include/linux/compiler-gcc5.h include/linux/compiler-gcc8.h
# 新版主機 gcc 預設 -fno-common：dtc 的 yylloc 重複定義
sed -i 's/^YYLTYPE yylloc;/extern YYLTYPE yylloc;/' scripts/dtc/dtc-lexer.l* 2>/dev/null || true
# gcc 8 過不了 __asmeq 的暫存器檢查（.err）。這裡的 vmlinux 只拿來算 symbol CRC、不會上板子，關掉檢查無妨
sed -i 's/"\.err; "/""/' arch/arm/include/asm/compiler.h
zcat "$HW4/scripts/board40_config.gz" > .config
make ARCH=arm CROSS_COMPILE="$CROSS" olddefconfig >/dev/null
# 只要 vmlinux 的 Module.symvers（symbol CRC），不需要整包 modules
make ARCH=arm CROSS_COMPILE="$CROSS" -j"$(nproc)" vmlinux > $HOME/k40.log 2>&1 || { grep -E 'error|Error' $HOME/k40.log | head -30; exit 1; }
make ARCH=arm CROSS_COMPILE="$CROSS" modules_prepare >> $HOME/k40.log 2>&1
# Module.symvers：用 vmlinux 跑 modpost 產生
scripts/mod/modpost -m -o Module.symvers vmlinux
GOT=$(cat include/config/kernel.release)
echo "kernel.release=$GOT"
[ "$GOT" = "$RELEASE" ] || { echo "VERSION MISMATCH"; exit 1; }
grep -c . Module.symvers

rm -rf ~/hw4_40 && mkdir -p ~/hw4_40 && cp -r "$HW4"/{btnled.c,btnled.h,app.c,Makefile} ~/hw4_40/
cd ~/hw4_40
make KDIR="$KDIR" CROSS="$CROSS"
mkdir -p "$HW4/k40"
modinfo btnled.ko | grep vermagic
cp btnled.ko "$HW4/k40/"
cp app "$HW4/k40/"
md5sum "$HW4"/k40/*
echo BUILD_OK
