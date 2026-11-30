# ku5p_jtag.xdc
#
# Host (ZU7EV) pin constraints for the four JTAG lines that go to the
# iULTRA-IP board's KU5P through connector J9.
#
# All four pins are in ZU7EV bank 68, VCCO 1.8 V.
#
#   Port            Direction   Package pin   Bank   J9 pin   iULTRA-IP net
#   ku5p_jtag_tck   output      B10           68     61       1V_MOD_IO4 (TCK)
#   ku5p_jtag_tms   output      A10           68     60       1V_MOD_IO3 (TMS)
#   ku5p_jtag_tdi   output      B11           68     58       1V_MOD_IO1 (TDI)
#   ku5p_jtag_tdo   input       A7            68     59       1V_MOD_IO2 (TDO)
#
# Status: pins taken from the host schematic. Not run through Vivado.

set_property PACKAGE_PIN B10 [get_ports ku5p_jtag_tck]
set_property PACKAGE_PIN A10 [get_ports ku5p_jtag_tms]
set_property PACKAGE_PIN B11 [get_ports ku5p_jtag_tdi]
set_property PACKAGE_PIN A7  [get_ports ku5p_jtag_tdo]

# The KU5P JTAG pins are 1.8 V, with pull-ups to 1.8 V on the iULTRA-IP board.
# Bank 68 VCCO is 1.8 V.
set_property IOSTANDARD LVCMOS18 [get_ports {ku5p_jtag_tck ku5p_jtag_tms ku5p_jtag_tdi ku5p_jtag_tdo}]

# Slow edges and moderate drive: the lines cross a board-to-board connector and
# the only series resistors (20 ohm) sit at the far end.
set_property SLEW SLOW [get_ports {ku5p_jtag_tck ku5p_jtag_tms ku5p_jtag_tdi}]
set_property DRIVE 8   [get_ports {ku5p_jtag_tck ku5p_jtag_tms ku5p_jtag_tdi}]

# Keeps the TDO input at a defined level while the module is unpowered. A
# pull-down, not a pull-up, so the host never feeds current into an unpowered
# module. The KU5P drives TDO actively whenever data is shifted out.
set_property PULLTYPE PULLDOWN [get_ports ku5p_jtag_tdo]

# Timing: no input or output delay constraints are given here. The Debug Bridge
# derives TCK from the AXI clock through its clock ratio (default 8), so one TCK
# period is far longer than any pin-to-pin skew inside the host FPGA. Vivado
# will list these four ports as unconstrained I/O in its timing report.
