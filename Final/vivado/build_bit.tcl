# 期末專案：產生含 crypt_ip 的 bitstream
#   vivado -mode batch -source build_bit.tcl -tclargs <輸出資料夾（純英文短路徑）> [part] [xdc]
# 換板子：改 part 和 xdc 兩個參數即可。
# 板子上 PS（時脈、DDR、HP port）已由 SD 卡的 FSBL 設好，這裡只有 PL 會被用到（時脈只用 FCLK0 = 100 MHz）；
# 位址 0x43C0_0000、IRQ_F2P[0] = GIC 61 要跟 sw/axicrypt_drv.c 的預設值一致（或 insmod 時用參數改）。
set here [file dirname [file normalize [info script]]]
set rtl  [file normalize $here/../rtl]
set out  [lindex $argv 0]
set part [expr {[llength $argv] > 1 ? [lindex $argv 1] : "xc7z020clg484-1"}]
set xdc  [expr {[llength $argv] > 2 ? [lindex $argv 2] : "$here/pins.xdc"}]
file delete -force $out

create_project -force axicrypt $out/axicrypt -part $part
add_files -norecurse [glob $rtl/*.v]
add_files -fileset constrs_1 -norecurse $xdc
create_bd_design system

create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7 ps7
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR" apply_board_preset "0" Master "Disable" Slave "Disable"} [get_bd_cells ps7]
# HP0：加解密 DMA；HP1：HDMI 顯示。兩個 master 各走一個 HP port，不互相搶。寬度都是 64-bit
set_property -dict [list CONFIG.PCW_USE_FABRIC_INTERRUPT {1} CONFIG.PCW_IRQ_F2P_INTR {1} \
    CONFIG.PCW_USE_S_AXI_HP0 {1} CONFIG.PCW_USE_S_AXI_HP1 {1} \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100}] [get_bd_cells ps7]

create_bd_cell -type module -reference crypt_ip crypt
apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
    -config {Master "/ps7/M_AXI_GP0" Clk "Auto"} [get_bd_intf_pins crypt/s_axi]
apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
    -config {Master "/crypt/m_axi" Clk "Auto"} [get_bd_intf_pins ps7/S_AXI_HP0]
apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
    -config {Master "/crypt/v_axi" Clk "Auto"} [get_bd_intf_pins ps7/S_AXI_HP1]
connect_bd_net [get_bd_pins crypt/irq] [get_bd_pins ps7/IRQ_F2P]
foreach {name dir w} {led O 8 btn I 5 sw I 8 seg O 7 hdmi_d O 24} {
    create_bd_port -dir $dir -from [expr {$w - 1}] -to 0 $name
    connect_bd_net [get_bd_pins crypt/$name] [get_bd_ports $name]
}
create_bd_intf_port -mode Master -vlnv xilinx.com:interface:iic_rtl:1.0 hdmi_iic   ;# wrapper 會產生 IOBUF：hdmi_iic_scl_io、hdmi_iic_sda_io
connect_bd_intf_net [get_bd_intf_pins crypt/iic] [get_bd_intf_ports hdmi_iic]
foreach {name dir} {hdmi_hs O hdmi_vs O hdmi_ck O} {
    create_bd_port -dir $dir $name
    connect_bd_net [get_bd_pins crypt/$name] [get_bd_ports $name]
}

assign_bd_address
set_property offset 0x43C00000 [get_bd_addr_segs ps7/Data/SEG_crypt_reg0]
validate_bd_design
save_bd_design

make_wrapper -files [get_files system.bd] -top
add_files -norecurse $out/axicrypt/axicrypt.srcs/sources_1/bd/system/hdl/system_wrapper.v
set_property top system_wrapper [current_fileset]

launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} { error "impl_1 failed" }
open_run impl_1
report_utilization    -file $out/utilization.rpt
report_utilization    -hierarchical -hierarchical_depth 4 -file $out/utilization_hier.rpt
report_power          -file $out/power.rpt
report_timing_summary -file $out/timing.rpt
set wns [get_property SLACK [get_timing_paths -setup -max_paths 1]]
puts "WNS $wns ns"
if {$wns < 0} { error "timing 沒過（WNS = $wns ns），看 $out/timing.rpt" }
# I2C 腳一定要是雙向的 IOBUF（曾經被接成只能輸出的 OBUF，上板才發現）
foreach p {hdmi_iic_scl_io hdmi_iic_sda_io} {
    set ref [get_property REF_NAME [get_cells -of [get_nets -of [get_ports $p]]]]
    puts "IOBUF $p = $ref"
    if {[lsearch $ref IOBUF] < 0} { error "$p 不是 IOBUF（$ref）" }
}
file copy -force $out/axicrypt/axicrypt.runs/impl_1/system_wrapper.bit $out/system_wrapper.bit
foreach s [get_bd_addr_segs] { puts "ADDR [get_property OFFSET $s] [get_property RANGE $s] $s" }
puts "BIT_DONE $out/system_wrapper.bit"
