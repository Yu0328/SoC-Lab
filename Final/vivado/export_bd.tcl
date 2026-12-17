# 匯出 block design 圖：vivado -mode batch -source export_bd.tcl -tclargs <build 資料夾> <輸出 pdf>
# 再用 docs/bd_png.py 轉成 docs/bd.png
set out [lindex $argv 0]
open_project $out/axicrypt/axicrypt.xpr
open_bd_design [get_files system.bd]
foreach c [get_bd_cells] { puts "CELL $c [get_property VLNV $c]" }
regenerate_bd_layout
write_bd_layout -force -format pdf -orientation landscape [lindex $argv 1]
puts BD_OK
exit
