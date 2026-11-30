# Programming the iULTRA-IP KU5P flash from the ZU7EV host

This folder holds the design and the files for one job: the ZU7EV host unit writes the
XCKU5P configuration image into the iULTRA-IP board's own QSPI flash, so that the KU5P
boots by itself at power-on. No Vivado and no PC are involved at runtime.

Nothing here has been run on hardware yet. Every file says what was checked and what
was not.

## Status

All files are written. Nothing has been run on the real hardware, in Vivado or in
PetaLinux. `sw/README.md` and `pl/README.md` list what was checked on a PC.

"Where it goes" says which device or system each file is for. Nothing in this folder
goes into the KU5P, and the KU5P design needs no change for this flow. The host writes
the KU5P boot image you already build.

| Step | File | What it is | Where it goes | Checked on a PC |
|---|---|---|---|---|
| 0 | `README.md` | This index, decisions, open items | | |
| 1 | `01-architecture.md` | Architecture and component list | | |
| 2 | `pl/README.md` | How to add the JTAG master to the host FPGA design | ZU7EV on the main board | |
| 3 | `pl/jtag_tristate.v` | Switchable output buffers between the Debug Bridge and the pins that go to J9 | ZU7EV on the main board | Lint only |
| 4 | `pl/ku5p_jtag.xdc` | Pin constraints: bank 68 pins B11, A7, A10, B10 | ZU7EV on the main board | Not run in Vivado |
| 5 | `pl/add_ku5p_jtag.tcl` | Vivado script that adds the Debug Bridge, the enable bit and step 3 to the block design | ZU7EV on the main board | Tcl syntax and command order only |
| 6 | `sw/system-user.dtsi` | PetaLinux device tree fragment | Host Linux | Compiles with `dtc` |
| 7 | `sw/ku5p-flash.conf`, `sw/ku5p-flash.sh` | Programming script and its settings | Host Linux | All commands, against stand-ins and a simulated JTAG device |
| 8 | `sw/README.md` | Building, installing and using the host tools | Host Linux | Build steps run on x86-64 |
| 9 | `02-bringup-test-plan.md` | Bring-up and test plan | | |

Suggested reading order: `01-architecture.md`, `pl/README.md`, `sw/README.md`,
`02-bringup-test-plan.md`.

## Decisions taken

| Topic | Decision |
|---|---|
| Goal | Write the KU5P boot image to flash from the host; KU5P then self-boots |
| Flash layout | Single flash, SPI x4, boot from U2 only. U5 is not written |
| When | Final goal is factory programming and field update. Start with factory only |
| Fallback image | Not required. If a write fails, the host programs again |
| Host Linux | PetaLinux |
| Host PL | Can be changed. Assume a design whose job is to drive the KU5P JTAG |
| Power, reset, status lines | Driven from the host's I2C GPIO expander, not from host PL |
| JTAG master in host PL | AMD Debug Bridge IP, "From AXI to JTAG" mode |
| Host tools | `xvcServer` (AMD, memory-mapped build) plus openFPGALoader as XVC client |
| GPIO access | GPIO sysfs interface (`/sys/class/gpio`) |
| Systemd service | Not wanted; the script is run by hand or by your own tooling |

## Facts taken from the iULTRA-IP Rev A schematic

| Signal | iULTRA-IP net | J9 pin | Notes |
|---|---|---|---|
| TCK | `1V_MOD_IO4` | 61 | 1.8 V, 20 ohm series, 4.75 k pull-up on the board |
| TMS | `1V_MOD_IO3` | 60 | same |
| TDI (host drives) | `1V_MOD_IO1` | 58 | same |
| TDO (host reads) | `1V_MOD_IO2` | 59 | same |
| Module power enable | `MOD_PDN2` | 56 | high = on, pulled low on the board |
| `PROGRAM_B` | `MOD_PDN1` | 55 | low = reset, pulled up to 3.3 V on the board |
| DONE | `MOD_RDYn` | 29 | only valid while `MOD_FPGASEL` is high |
| `INIT_B` | `MOD_GPIO2` | 68 | only valid while `MOD_FPGASEL` is high |
| Level shifter enable | `MOD_GPIO1` (`MOD_FPGASEL`) | 66 | high = DONE and `INIT_B` visible |

- The KU5P is the only device in the JTAG chain.
- Boot straps select Master SPI, which is what self-boot from flash needs.
- U2 (boot flash) is a Micron MT25QU01G, 1 Gbit, 1.8 V, on the dedicated configuration pins.

## Your answers so far

| # | Item | Answer | Effect |
|---|---|---|---|
| 1 | Host pins for J9 58, 59, 60, 61 | Bank 68: B11 (TDI), A7 (TDO), A10 (TMS), B10 (TCK). Bank is 1.8 V | Written into `pl/ku5p_jtag.xdc` |
| 2 | GPIO expander | TCA9555 at 0x27, described by the host device tree. P00 power enable, P01 `PROGRAM_B`, P02 level shifter enable | Written into `sw/ku5p-flash.conf` |
| 3 | GPIO access method | GPIO sysfs interface (`/sys/class/gpio`) | Script uses sysfs, not `libgpiod` |
| 4 | `PROGRAM_B` level | A voltage translator on the main board keeps the line at 1.8 V | Script drives the line high to release it. See the note below |
| 5 | KU5P pins AD24, AD26, AC26, AF25 | Left high-Z, confirmed | JTAG stays usable while the KU5P design runs |

Note on item 4: the 3.3 V pull-up (R212) is on the iULTRA-IP board, on the module side of
J9. The net stays at 1.8 V only while the translator actively drives it high. A
translator with open-drain or auto-direction outputs would let R212 pull the line
towards 3.3 V. Worth passing to the main-board designer.

## Still open

| # | Item | Needed by |
|---|---|---|
| 1 | Base address of `axi_gpio_ku5p_oe`, once the host PL is built. It becomes `OE_CHIP_LABEL` (for example `a0010000.gpio`) | `sw/ku5p-flash.conf`. The script refuses to run until this `TODO` is replaced |
