#!/bin/sh
# Git Bash：Vivado batch → bootgen 轉成 Linux /dev/xdevcfg 吃的 .bin → gzip，報告複製回 final/build/
#   sh vivado/build_pl.sh [輸出資料夾] [part] [xdc]
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-C:/Users/Kmeie/axicrypt_build}"
XIL="${XILINX:-D:/Xilinx}"
"$XIL/Vivado/2018.2/bin/vivado.bat" -mode batch -nojournal -log "$OUT.vivado.log" \
    -source "$HERE/build_bit.tcl" -tclargs "$OUT" ${2:+"$2"} ${3:+"$3"}
[ -f "$OUT/system_wrapper.bit" ] || { echo "Vivado 失敗，看 $OUT.vivado.log"; exit 1; }
cd "$OUT"
echo 'all: { system_wrapper.bit }' > bit.bif
"$XIL/SDK/2018.2/bin/bootgen.bat" -image bit.bif -arch zynq -process_bitstream bin -w
mkdir -p "$HERE/../build"
gzip -c system_wrapper.bit.bin > "$HERE/../build/axicrypt_pl.bin.gz"
cp utilization.rpt utilization_hier.rpt power.rpt timing.rpt "$HERE/../build/"
ls -l "$HERE/../build"
echo PL_OK
