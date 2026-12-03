# HW4：產生含 rtl/btn_led_axi（HW2 RTL 版的 IP）的 bitstream，給 Linux 下用 /dev/xdevcfg 載入 PL
#   vivado -mode batch -source build_bit.tcl -tclargs <輸出資料夾（純英文短路徑）>
# 板子上 PS（時脈、DDR）已經由 SD 卡的 FSBL 設好，這裡只有 PL 會被用到；
# 位址 0x43C0_0000、IRQ_F2P[0] = GIC 61 要跟 btnled.c 一致。
set here [file dirname [file normalize [info script]]]
set rtl  [file normalize $here/../rtl]
set out  [lindex $argv 0]
file delete -force $out

create_project -force hw4 $out/hw4 -part xc7z020clg484-1
add_files -norecurse $rtl/btn_led_axi.v
add_files -fileset constrs_1 -norecurse $rtl/pins.xdc
create_bd_design system

create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7 ps7
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR" apply_board_preset "0" Master "Disable" Slave "Disable"} [get_bd_cells ps7]
set_property -dict [list CONFIG.PCW_USE_FABRIC_INTERRUPT {1} CONFIG.PCW_IRQ_F2P_INTR {1}] [get_bd_cells ps7]

create_bd_cell -type module -reference btn_led_axi btn_led_axi_0
apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
    -config {Master "/ps7/M_AXI_GP0" Clk "Auto"} [get_bd_intf_pins btn_led_axi_0/s_axi]
connect_bd_net [get_bd_pins btn_led_axi_0/irq] [get_bd_pins ps7/IRQ_F2P]
create_bd_port -dir O -from 7 -to 0 led
create_bd_port -dir I btn
connect_bd_net [get_bd_pins btn_led_axi_0/led] [get_bd_ports led]
connect_bd_net [get_bd_pins btn_led_axi_0/btn] [get_bd_ports btn]

assign_bd_address
set_property offset 0x43C00000 [get_bd_addr_segs ps7/Data/SEG_btn_led_axi_0_reg0]
validate_bd_design
save_bd_design

make_wrapper -files [get_files system.bd] -top
add_files -norecurse $out/hw4/hw4.srcs/sources_1/bd/system/hdl/system_wrapper.v
set_property top system_wrapper [current_fileset]

launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} { error "impl_1 failed" }
file copy -force $out/hw4/hw4.runs/impl_1/system_wrapper.bit $out/system_wrapper.bit
foreach s [get_bd_addr_segs -of_objects [get_bd_addr_spaces ps7/Data]] {
    puts "ADDR [get_property OFFSET $s] [get_property RANGE $s] $s"
}
puts "HW4 bit done: $out/system_wrapper.bit"
