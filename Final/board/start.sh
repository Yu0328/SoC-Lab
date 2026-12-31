#!/bin/sh
# 板子上（課堂 Debian 卡，u-boot 已停用 fpga-axi@0，見 README 第 4 節「上板」）：
#   cd /root/axicrypt && sh start.sh
# 其他板子／kernel：用該系統的方式載入 PL 之後，只要做最後的 insmod
#   insmod axicrypt_drv.ko base=<IP 位址> gic_irq=<中斷號>
set -e
cd "$(dirname "$0")"
sh ./pl_swap.sh ./axicrypt_pl.bin.gz
insmod ./axicrypt_drv.ko
lsmod | grep axicrypt
ls -l /dev/axicrypt
dmesg | tail -n 2
