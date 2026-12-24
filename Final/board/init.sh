#!/bin/sh
# 給 zynq> 精簡 Linux 的 SD 卡（kernel 自稱 4.19.0-xilinx-dirty，原始碼其實是 xilinx-v2017.4 的 4.9）
# 放在 SD 卡第一個分割區的根目錄，檔案放 axicrypt/；開機時 rcS 會執行 /mnt/init.sh
# 要和 uEnv.txt 一起放：原本的 rcS 先 mount 才建裝置檔，SD 卡掛不上；uEnv.txt 讓 init 之前先 mknod
#   BTND 結束後重新開始：sh /mnt/init.sh
#   不要自動執行：把 init.sh 改名
(
cd /mnt/axicrypt || exit 1
if [ ! -d /sys/module/axicrypt_drv ]; then
    # 這張卡的 FSBL 把 FCLK0 設成 50 MHz，IP 要 100 MHz：IO PLL 1000 MHz / 5 / 2
    devmem 0xF8000008 32 0xDF0D
    devmem 0xF8000170 32 0x00200500
    mkdir -p /lib/firmware
    gunzip -c axicrypt_pl.bin.gz > /tmp/axicrypt_pl.bin
    ln -sf /tmp/axicrypt_pl.bin /lib/firmware/axicrypt_pl.bin
    echo 0 > /sys/class/fpga_manager/fpga0/flags
    # PL 沒載入成功就停：對不存在的 IP 讀寫會讓整台卡死
    echo axicrypt_pl.bin > /sys/class/fpga_manager/fpga0/firmware || exit 1
    [ "$(cat /sys/class/fpga_manager/fpga0/state)" = operating ] || exit 1
    insmod ./axicrypt_drv.ko || exit 1
    mdev -s                     # 這個系統不會自動建立 /dev/axicrypt
fi
mount -o remount,ro /mnt           # 之後直接斷電也不會弄壞 FAT
./axicrypt demo demo.ppm --video video.mjpg > /tmp/demo.log 2>&1
) &
