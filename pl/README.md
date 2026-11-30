# Host PL: JTAG master for the KU5P

What to add to the ZU7EV design so that Linux on the host can drive the KU5P's JTAG port.

Everything in this folder goes into the ZU7EV on the main board. None of it goes into
the KU5P design.

Status: none of this has been built in Vivado or run on hardware. What was checked is
listed at the end.

## Files

| File | What it is |
|---|---|
| `jtag_tristate.v` | Output stage that floats TCK, TMS and TDI when disabled |
| `ku5p_jtag.xdc` | Bank 68 pins: TCK B10, TMS A10, TDI B11, TDO A7 |
| `add_ku5p_jtag.tcl` | Adds the three blocks below to an existing block design |

## Blocks and connections

```mermaid
flowchart LR
  PS["Zynq UltraScale+ PS, AXI master"]
  IC["AXI interconnect"]
  DB["debug_bridge_0"]
  GP["axi_gpio_ku5p_oe"]
  TR["jtag_tristate_0"]
  PINS["Host pins to J9 58 to 61"]
  PS --> IC
  IC -- "AXI-Lite" --> DB
  IC -- "AXI-Lite" --> GP
  DB -- "tap_tck, tap_tms, tap_tdi" --> TR
  TR -- "tap_tdo" --> DB
  GP -- "gpio_io_o, 1 bit" --> TR
  TR --> PINS
```

| Block | Setting | Value |
|---|---|---|
| Debug Bridge (`debug_bridge_0`) | Bridge Type | From AXI to JTAG (`C_DEBUG_MODE = 3`) |
| | Tck Clock Ratio | Default 8 to start with |
| | Address range | 64K |
| AXI GPIO (`axi_gpio_ku5p_oe`) | Width | 1 |
| | All outputs | Yes |
| | Default output value | 0 |
| `jtag_tristate_0` | None | RTL module reference |

Keep the two IP cell names as shown. PetaLinux turns them into the device tree labels
`debug_bridge_0` and `axi_gpio_ku5p_oe`, which `sw/system-user.dtsi` uses.

## Steps

1. Add `jtag_tristate.v` to the project as a design source.
2. Add `ku5p_jtag.xdc` as a constraints file. The four bank 68 pins are already in it.
3. Open the block design and run `source add_ku5p_jtag.tcl` in the Tcl console. If your PS master port is not `/zynq_ultra_ps_e_0/M_AXI_HPM0_FPD`, set `ku5p_axi_master` first.
4. Note the two base addresses from the Address Editor.
5. Generate the bitstream and export the hardware (XSA) with the bitstream included.
6. Give the XSA to PetaLinux (`petalinux-config --get-hw-description`), then continue with `sw/README.md`.

If the script fails, the same result takes a few minutes by hand: add the two IPs with
the settings above, add `jtag_tristate` with "Add Module", wire them as in the diagram,
make the four pad ports external with the names used in the XDC, and run connection
automation.

## Behaviour to know about

- **Pins float by default.** The output enable resets to 0, so TCK, TMS and TDI are high-impedance from host PL configuration until software sets the bit. The pull-ups on the iULTRA-IP board hold the lines high when that board is powered.
- **Enabling and disabling makes one edge on TCK.** Floating TCK is pulled high; an idle driven TCK is expected to be low. Disabling therefore gives one rising edge with TMS pulled high, which only moves the KU5P's JTAG state machine towards its reset state. This is expected to be harmless, and the bring-up plan checks it.
- **TCK rate.** The Debug Bridge derives TCK from `s_axi_aclk` through the Tck Clock Ratio (default 8). With a 100 MHz AXI clock I expect 12.5 MHz, but the product guide does not spell out the formula or the allowed range, so measure TCK with a scope. To slow it down, raise the ratio or use a slower AXI clock.
- **No interrupt.** `xvcServer` polls the control register.

## Why a tri-state stage and not the bare IP

The Debug Bridge drives its three outputs all the time. The host can switch the
iULTRA-IP board off through `MOD_PDN2`. Driving 1.8 V into the pins of an unpowered
KU5P would feed current through its input protection, so the outputs must be able to
float. The enable bit also lets other equipment use the JTAG lines (for example a cable
on test points TP29 to TP34) without a conflict.

## What was checked

| Item | Check | Result |
|---|---|---|
| `jtag_tristate.v` | Lint with slang 12.2, using simple stand-in models for `OBUFT` and `IBUF` | No errors, no warnings |
| `add_ku5p_jtag.tcl` | Run in `tclsh` against stand-in Vivado commands | Runs to the end; command order as intended |
| Debug Bridge parameters and pin names | Compared with a Vivado 2021.1 block design export that uses this mode, and with PG245 | Match |
| `ku5p_jtag.xdc` | Not checked by any tool | Placeholders must be replaced first |
| Synthesis, implementation, hardware | Not done | |
