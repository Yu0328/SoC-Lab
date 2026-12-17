#!/bin/sh
# 產生測試資料 → 編譯 → 模擬（Icarus Verilog），波形在 sim/tb.vcd
set -e
cd "$(dirname "$0")"
python model.py .
iverilog -Wall -o tb.out tb.v ../rtl/crypt_ip.v ../rtl/crypt_dma.v ../rtl/xtea_ks.v ../rtl/disp.v
vvp -n tb.out
