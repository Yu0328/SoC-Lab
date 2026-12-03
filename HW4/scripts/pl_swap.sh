#!/bin/sh
# 板子上執行（課堂 Debian SD 卡）：把 PL 從 HDMI 設計換成 btn_led_axi
#   sh pl_swap.sh /root/btnled_pl.bin.gz
# 重開機就會恢復成 SD 卡上原本的 HDMI 設計，這個腳本不會改到 SD 卡
set -e
BIN_GZ=${1:-/root/btnled_pl.bin.gz}
FPGA=/sys/devices/soc0/fpga-axi@0

# 0. 先自己拿住 FCLK0（btn_led_axi 的時脈）：原本只有 HDMI 設計的 driver 在用，
#    它們卸掉後 enable count 歸零，kernel 會把 FCLK0 關掉，IP 沒時脈 → AXI 不回應 → 整台卡死
D=/sys/devices/soc0/amba/f8007000.devcfg
[ -d $D/fclk/fclk0 ] || echo fclk0 > $D/fclk_export
echo 1 > $D/fclk/fclk0/enable
echo "fclk0 enable=$(cat $D/fclk/fclk0/enable) rate=$(cat $D/fclk/fclk0/set_rate)"

# 1. 卸掉用不到的 PL driver。xilinx-vdma 佔著 GIC 61（IRQ_F2P[0]），卸掉才能給 btnled 用
#    不卸 axi_hdmi：ADI 4.0 的 axi_hdmi 卸載有 bug（axi_hdmi_encoder_destroy NULL pointer → Oops）
for dev in fpga-axi@0:zed_sound fpga-axi@0:adv7511_hdmi_snd 75c00000.axi-spdif-tx 77600000.axi-i2s \
           43000000.axivdma; do
    if [ -e "$FPGA/$dev/driver" ]; then
        echo "$dev" > "$FPGA/$dev/driver/unbind"
        echo "unbind $dev"
    fi
done
# axi_hdmi 只在螢幕開關（DPMS）時才會再去動 VDMA；關掉 console 螢幕保護，讓它不會被叫起來
printf '\033[9;0]\033[14;0]' > /dev/tty1
grep -E "GIC +61 " /proc/interrupts && { echo "GIC 61 still in use"; exit 1; } || echo "GIC 61 free"

# 2. 載入新的 PL：xdevcfg 會自動關 PS-PL level shifter、拉 PL reset，寫完再打開
gunzip -c "$BIN_GZ" > /tmp/btnled_pl.bin
cat /tmp/btnled_pl.bin > /dev/xdevcfg
echo "prog_done=$(cat /sys/devices/soc0/amba/f8007000.devcfg/prog_done)"
