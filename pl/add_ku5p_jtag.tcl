# add_ku5p_jtag.tcl
#
# Adds the KU5P JTAG master to an existing ZU7EV block design:
#   - Debug Bridge in "From AXI to JTAG" mode        (cell debug_bridge_0)
#   - 1-bit AXI GPIO used as the JTAG output enable  (cell axi_gpio_ku5p_oe)
#   - jtag_tristate.v as an RTL module reference     (cell jtag_tristate_0)
#   - four external ports: ku5p_jtag_tck, ku5p_jtag_tms, ku5p_jtag_tdi, ku5p_jtag_tdo
#
# Usage, with the project and the block design open in Vivado:
#   set ku5p_axi_master /zynq_ultra_ps_e_0/M_AXI_HPM0_FPD   ;# optional override
#   source add_ku5p_jtag.tcl
#
# Before sourcing: add pl/jtag_tristate.v and pl/ku5p_jtag.xdc to the project.
#
# The cell names matter: PetaLinux derives the device tree labels
# (&debug_bridge_0, &axi_gpio_ku5p_oe) from them, and sw/system-user.dtsi
# refers to those labels.
#
# Status: NOT run in Vivado. Checked only for Tcl syntax and command order, by
# running it in tclsh against stand-in versions of the Vivado commands.
# The Debug Bridge settings and pin names (C_DEBUG_MODE 3, C_DESIGN_TYPE 0,
# tap_tck/tap_tms/tap_tdi/tap_tdo, S_AXI) are copied from a block design
# exported by Vivado 2021.1 that uses debug_bridge:3.0 in this mode. The other
# Vivado commands and their options are written from memory. Expect to fix
# small things on the first run.

if {![info exists ku5p_axi_master]} {
    set ku5p_axi_master /zynq_ultra_ps_e_0/M_AXI_HPM0_FPD
}

if {[llength [get_bd_intf_pins -quiet $ku5p_axi_master]] == 0} {
    error "AXI master '$ku5p_axi_master' not found. Set ku5p_axi_master to the PS master port that should reach the Debug Bridge."
}

# Picks the newest version of an IP in the catalog of the running Vivado.
proc ku5p_latest_ip {name} {
    set defs [lsort -dictionary [get_ipdefs -all -filter "VLNV =~ xilinx.com:ip:${name}:*"]]
    if {[llength $defs] == 0} {
        error "IP '$name' not found in the IP catalog."
    }
    return [lindex $defs end]
}

# --- Debug Bridge, From AXI to JTAG ------------------------------------------
set db [create_bd_cell -type ip -vlnv [ku5p_latest_ip debug_bridge] debug_bridge_0]
set_property -dict [list \
    CONFIG.C_DEBUG_MODE {3} \
    CONFIG.C_DESIGN_TYPE {0} \
] $db

foreach pin {tap_tck tap_tms tap_tdi tap_tdo} {
    if {[llength [get_bd_pins -quiet debug_bridge_0/$pin]] == 0} {
        error "debug_bridge_0 has no pin '$pin'. The IP is not in From AXI to JTAG mode; check C_DEBUG_MODE in the IP GUI."
    }
}

# --- JTAG output enable --------------------------------------------------------
set oe [create_bd_cell -type ip -vlnv [ku5p_latest_ip axi_gpio] axi_gpio_ku5p_oe]
set_property -dict [list \
    CONFIG.C_GPIO_WIDTH {1} \
    CONFIG.C_ALL_OUTPUTS {1} \
    CONFIG.C_DOUT_DEFAULT {0x00000000} \
] $oe

# --- Tri-state output stage ------------------------------------------------------
if {[llength [get_files -quiet jtag_tristate.v]] == 0} {
    error "jtag_tristate.v is not in the project. Add it, then source this script again."
}
update_compile_order -fileset sources_1
create_bd_cell -type module -reference jtag_tristate jtag_tristate_0

connect_bd_net [get_bd_pins debug_bridge_0/tap_tck] [get_bd_pins jtag_tristate_0/tck_i]
connect_bd_net [get_bd_pins debug_bridge_0/tap_tms] [get_bd_pins jtag_tristate_0/tms_i]
connect_bd_net [get_bd_pins debug_bridge_0/tap_tdi] [get_bd_pins jtag_tristate_0/tdi_i]
connect_bd_net [get_bd_pins jtag_tristate_0/tdo_o]  [get_bd_pins debug_bridge_0/tap_tdo]
connect_bd_net [get_bd_pins axi_gpio_ku5p_oe/gpio_io_o] [get_bd_pins jtag_tristate_0/oe]

# --- External ports (names match ku5p_jtag.xdc) --------------------------------
create_bd_port -dir O ku5p_jtag_tck
create_bd_port -dir O ku5p_jtag_tms
create_bd_port -dir O ku5p_jtag_tdi
create_bd_port -dir I ku5p_jtag_tdo
connect_bd_net [get_bd_pins jtag_tristate_0/ku5p_jtag_tck] [get_bd_ports ku5p_jtag_tck]
connect_bd_net [get_bd_pins jtag_tristate_0/ku5p_jtag_tms] [get_bd_ports ku5p_jtag_tms]
connect_bd_net [get_bd_pins jtag_tristate_0/ku5p_jtag_tdi] [get_bd_ports ku5p_jtag_tdi]
connect_bd_net [get_bd_ports ku5p_jtag_tdo] [get_bd_pins jtag_tristate_0/ku5p_jtag_tdo]

# --- AXI-Lite hookup --------------------------------------------------------------
# Same automation that "Run Connection Automation" applies in the GUI. It adds
# or extends the interconnect and connects clock and reset.
foreach slave {debug_bridge_0/S_AXI axi_gpio_ku5p_oe/S_AXI} {
    apply_bd_automation -rule xilinx.com:bd_rule:axi4 -config [list \
        Clk_master {Auto} Clk_slave {Auto} Clk_xbar {Auto} \
        Master $ku5p_axi_master Slave "/$slave" \
        ddr_seg {Auto} intc_ip {Auto} master_apm {0} \
    ] [get_bd_intf_pins $slave]
}

assign_bd_address
validate_bd_design
save_bd_design

puts "KU5P JTAG master added."
puts "Open the Address Editor and note the base address of debug_bridge_0 and axi_gpio_ku5p_oe."
puts "The Debug Bridge range must be 64K (0x10000): xvcServer maps exactly that much."

# Convenience only: print the two segments if this Vivado version lets us find them.
catch {
    foreach seg [get_bd_addr_segs -quiet -hierarchical] {
        if {[string match "*SEG_debug_bridge_0*" $seg] || [string match "*SEG_axi_gpio_ku5p_oe*" $seg]} {
            puts [format "  %-60s offset %s  range %s" $seg [get_property OFFSET $seg] [get_property RANGE $seg]]
        }
    }
}
