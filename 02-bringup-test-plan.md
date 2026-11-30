# Bring-up and test plan

Goal: prove, one layer at a time, that the ZU7EV host can write the KU5P boot flash
and that the KU5P then boots from it. Each stage depends on the ones before it, so
stop at the first failure.

Nothing in this plan has been executed. Expected values come from the schematic,
vendor documents and tool source code.

## Before you start

| Need | Detail |
|---|---|
| Host | ZU7EV board with the new PL design (`pl/`), PetaLinux image built per `sw/README.md` |
| Module | iULTRA-IP Rev A, straps as built (Master SPI) |
| KU5P image | A known-good `.bit` for this board, built with the settings in `01-architecture.md` |
| Instruments | Multimeter, oscilloscope with at least 100 MHz bandwidth |
| Open item closed | `OE_CHIP_LABEL` in `/etc/ku5p-flash.conf`, taken from the built host PL. The JTAG pins and expander lines are already filled in |

Test points on the iULTRA-IP board (sheet 22): TP27 power enable, TP28 `PROGRAM_B`,
TP29 TDI, TP32 TDO, TP31 TMS, TP34 TCK. LED DL1 lights when DONE is high.

## Stage 1: host alone, module not fitted

| # | Action | Pass |
|---|---|---|
| 1.1 | Boot the host. `ls /sys/class/uio/*/name` and `cat` them | One entry reads `debug_bridge` |
| 1.2 | `cat /sys/class/uio/uioN/maps/map0/size` for that entry | `0x...10000` |
| 1.3 | `grep . /sys/class/gpio/gpiochip*/label` | One label ends in `-0027`, one is the AXI GPIO (`<address>.gpio`) |
| 1.4 | `ku5p-flash.sh status` | Lists all lines and the UIO device, exit code 0 |
| 1.5 | Scope on the host side of J9 pins 58, 60, 61 | No activity; the pins float |
| 1.6 | `ku5p-flash.sh detect` (it will fail; watch the pins while it runs) | Pins are driven during the command and float again after it; the command reports a JTAG detection failure |
| 1.7 | During 1.6, measure the TCK frequency | Record it. I expect the AXI clock divided by 8 |
| 1.8 | Measure the high level of TCK, TMS, TDI while driven | 1.8 V |

Stage 1.6 turns module power enable on with no module fitted. That is intended here.

## Stage 2: control lines, module fitted, one line at a time

Start from a host that has just been powered up, before any script command.

| # | Action | Pass |
|---|---|---|
| 2.1 | Measure TP27 and the module's 5 V rail | Module is off. If it is on, the expander's power-up state switches the module on; stop and review |
| 2.2 | `ku5p-flash.sh power-on`, measure TP27 | High; module rails come up |
| 2.3 | Measure the time from TP27 rising to the last rail being stable | Shorter than `POWER_ON_DELAY` (2 s). Otherwise raise the setting |
| 2.4 | Measure TP28 (`PROGRAM_B`) with the module on | Not above 1.8 V plus tolerance. This checks the translator against the 3.3 V pull-up R212 |
| 2.5 | `ku5p-flash.sh power-off`, measure TP27, TP28 and the rails | All low |
| 2.6 | With the module off, measure J9 pins 58 to 61 | No voltage driven from the host |

## Stage 3: JTAG link

| # | Action | Pass |
|---|---|---|
| 3.1 | `ku5p-flash.sh power-on`. With no command running, measure TP29, TP31, TP32, TP34 | All near 1.8 V (pull-ups on the module) |
| 3.2 | `ku5p-flash.sh detect` | `JTAG: found xcku5p`, with an idcode that ends in `4a62093` (a digit in front of it is the silicon revision) |
| 3.3 | Scope TP34 (TCK) and TP32 (TDO) during 3.2 | Clean edges, no double clocking, levels within 0 to 1.8 V |
| 3.4 | Run `ku5p-flash.sh detect` 100 times in a loop | 100 passes |
| 3.5 | `ku5p-flash.sh status --jtag` | `MODE 0x1` (Master SPI straps), `ID Error No ID error` |

If 3.2 fails:

| Message | Likely cause |
|---|---|
| `TDO is stuck at 0` | Module off, TDO pin wrong, or output enable not reaching the buffers |
| `found 0 device(s)` | TDO reads high all the time: TCK or TMS not reaching the KU5P, or TDO pin wrong |
| Passes sometimes | Signal quality or TCK too fast. Raise the Debug Bridge clock ratio and rebuild the host PL |

## Stage 4: load the KU5P directly (no flash involved)

| # | Action | Pass |
|---|---|---|
| 4.1 | `ku5p-flash.sh load design.bit` | `PASS: KU5P is configured`; LED DL1 on |
| 4.2 | Note the time the load takes | Record it |
| 4.3 | Check that the KU5P design works (heartbeat on `MOD_HEARTBEAT`, or whatever the design offers) | Design runs |
| 4.4 | With the design running, run `ku5p-flash.sh detect` 10 times | 10 passes and the design keeps running. This checks that enabling and disabling the JTAG pins does not upset the KU5P |

## Stage 5: reach the flash

| # | Action | Pass |
|---|---|---|
| 5.1 | `ku5p-flash.sh flash-id` | `Jedec ID : 20`, `memory type : bb`, `memory capacity : 21`, which is the Micron MT25QU01G |
| 5.2 | Check the block protection lines in the same output | No protection set. If set, add `--unprotect-flash` to `OFL_FLASH_EXTRA_ARGS` after deciding that is wanted |

## Stage 6: write the flash

| # | Action | Pass |
|---|---|---|
| 6.1 | `time ku5p-flash.sh flash design.bit --no-cold-boot` | Erase, write and verify complete; `KU5P booted from flash after the reset`; DL1 on |
| 6.2 | Record the total time | Record it. I expect minutes |
| 6.3 | `ku5p-flash.sh flash design.bit` (with the power-cycle check) | `PASS: flash written, verified, and the KU5P boots from it after a power cycle` |
| 6.4 | Check that the KU5P design works | Design runs |

## Stage 7: self-boot, the actual goal

| # | Action | Pass |
|---|---|---|
| 7.1 | Power the whole system off and on. Run only `ku5p-flash.sh power-on` | DL1 comes on by itself; no JTAG activity on TP34 |
| 7.2 | Scope TP28 (`PROGRAM_B`) and the DONE LED (or watch DL1 by eye): time from `PROGRAM_B` going high to DONE | Record it. Set `BOOT_WAIT` to about twice this |
| 7.3 | `ku5p-flash.sh power-cycle` 20 times, checking DL1 each time | 20 boots |
| 7.4 | `ku5p-flash.sh reset` | `PASS: KU5P booted from flash` |

## Stage 8: failure handling

| # | Action | Pass |
|---|---|---|
| 8.1 | Start a flash write and press Ctrl-C during the write | Script exits; JTAG pins float (scope); `xvcServer` gone (`ps`) |
| 8.2 | `ku5p-flash.sh power-cycle` after 8.1 | DL1 stays off: the flash content is incomplete. This is the expected state without a fallback image |
| 8.3 | `ku5p-flash.sh flash design.bit` | Full PASS: recovery works |
| 8.4 | Unplug the module, run `ku5p-flash.sh flash design.bit` | Clear error, exit code 1, JTAG pins float |
| 8.5 | Run two `ku5p-flash.sh flash` at the same time | The second stops with "another ku5p-flash.sh is running" |
| 8.6 | Flash a file that is not a KU5P image (for example a text file renamed to `.bin`) | Write completes but the boot check fails with a clear error; then repeat 8.3 |

## Values to record

| Value | Where it comes from | Used for |
|---|---|---|
| TCK frequency | 1.7 | Deciding the Debug Bridge clock ratio |
| Rail settle time | 2.3 | `POWER_ON_DELAY` |
| `PROGRAM_B` high level | 2.4 | Feedback to the main-board designer |
| Direct load time | 4.2 | Planning |
| Flash write time | 6.2 | Production time per unit |
| Boot time from flash | 7.2 | `BOOT_WAIT`; choice of configuration rate in the KU5P image |

## Later, for field updates

These are not part of the first bring-up, but the same setup can answer them:

- **Update while the KU5P design runs:** repeat stage 6 with the design active and confirm the system tolerates the KU5P going away for the duration of the write.
- **Power loss during a write:** cut module power mid-write, then confirm stage 8.3 recovers.
- **Access to the port:** decide whether `xvcServer`'s open TCP port during a write is acceptable on the product network, or add a firewall rule.
