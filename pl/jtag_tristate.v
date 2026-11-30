// jtag_tristate.v
//
// This module goes into the ZU7EV (host FPGA) on the main board. It is not part
// of the KU5P design.
//
// Output stage between the Debug Bridge (From AXI to JTAG mode) and the host
// pins that go to the iULTRA-IP board's KU5P JTAG port through connector J9.
//
// Why it exists: the Debug Bridge always drives TCK, TMS and TDI. The host can
// switch the iULTRA-IP board off, and driving the pins of an unpowered KU5P
// must be avoided. With oe = 0 the three outputs are high-impedance.
//
// oe comes from a 1-bit AXI GPIO whose reset value is 0, so the pins float from
// the moment the host PL is configured until software enables them.
//
// Status: lint-checked only (slang, with stand-in models for OBUFT and IBUF).
// Not synthesised and not run on hardware.

`timescale 1ns / 1ps
`default_nettype none

module jtag_tristate (
    // From the Debug Bridge
    input  wire tck_i,
    input  wire tms_i,
    input  wire tdi_i,
    output wire tdo_o,

    // 1 = drive the pins, 0 = float them
    input  wire oe,

    // Host package pins (constrain these in ku5p_jtag.xdc)
    output wire ku5p_jtag_tck,
    output wire ku5p_jtag_tms,
    output wire ku5p_jtag_tdi,
    input  wire ku5p_jtag_tdo
);

    // OBUFT: T = 1 puts the output in high-impedance.
    wire t = ~oe;

    OBUFT u_obuft_tck (.I(tck_i), .T(t), .O(ku5p_jtag_tck));
    OBUFT u_obuft_tms (.I(tms_i), .T(t), .O(ku5p_jtag_tms));
    OBUFT u_obuft_tdi (.I(tdi_i), .T(t), .O(ku5p_jtag_tdi));

    // TDO goes straight to the Debug Bridge, which samples it itself.
    IBUF u_ibuf_tdo (.I(ku5p_jtag_tdo), .O(tdo_o));

endmodule

`default_nettype wire
