# Architecture: host-driven programming of the KU5P boot flash

## What the system does

The ZU7EV host writes the XCKU5P configuration image into flash U2 on the iULTRA-IP
board, through the KU5P's JTAG port. After that the KU5P loads itself from U2 at every
power-on. JTAG is used only to provision or update the flash, not at every boot.

## Block diagram

```mermaid
flowchart LR
  subgraph HOST["Host unit: ZU7EV, PetaLinux"]
    subgraph US["Linux userspace"]
      IMG["KU5P image file"]
      SCR["ku5p-flash.sh"]
      OFL["openFPGALoader"]
      XVC["xvcServer"]
      GPD["GPIO sysfs files"]
    end
    subgraph KRN["Linux kernel"]
      UIO["generic UIO driver"]
      GEXP["I2C GPIO expander driver"]
      GAXI["AXI GPIO driver"]
    end
    subgraph PL["Host PL"]
      DB["Debug Bridge, AXI to JTAG"]
      OE["AXI GPIO, 1 bit"]
      TRI["Tri-state buffers"]
    end
    EXP["I2C GPIO expander chip"]
    IMG --> OFL
    SCR --> OFL
    SCR --> XVC
    SCR --> GPD
    OFL -- "XVC protocol, TCP localhost" --> XVC
    XVC --> UIO
    UIO -- "AXI-Lite registers" --> DB
    GPD --> GEXP
    GPD --> GAXI
    GEXP -- "I2C" --> EXP
    GAXI --> OE
    DB --> TRI
    OE -- "output enable" --> TRI
  end
  subgraph MOD["iULTRA-IP board"]
    TAP["XCKU5P JTAG port"]
    FAB["XCKU5P fabric"]
    U2["QSPI flash U2"]
    PWR["Power, PROGRAM_B, DONE, INIT_B"]
    TAP --> FAB
    FAB -- "SPI pins" --> U2
  end
  TRI -- "TCK, TMS, TDI, TDO on J9 pins 58 to 61" --> TAP
  EXP -- "J9 pins 29, 55, 56, 66, 68" --> PWR
```

## How a flash write travels

1. openFPGALoader reads the image file and turns it into JTAG operations.
2. It sends them as XVC (Xilinx Virtual Cable) messages over a local TCP socket to `xvcServer`.
3. `xvcServer` writes each chunk of up to 32 bits into the Debug Bridge registers, which it has mapped through the UIO device.
4. The Debug Bridge shifts the bits out on TCK, TMS and TDI and captures TDO.
5. The first thing sent is a small helper bitstream, loaded into the KU5P fabric. It connects the KU5P's JTAG port to the SPI pins of U2.
6. Through that helper, openFPGALoader erases, writes and reads back U2.
7. openFPGALoader then resets the KU5P, which reloads itself from U2.

The helper bitstream ships with openFPGALoader as `spiOverJtag_xcku5p-ffvb676.bit.gz`.
Loading it replaces whatever design the KU5P was running.

## Component list

### Host PL (built once in Vivado)

| Component | Purpose | Source |
|---|---|---|
| Debug Bridge IP, "From AXI to JTAG" mode | JTAG master on an AXI-Lite port | Vivado IP catalog |
| AXI GPIO, 1 output bit | Output enable for the JTAG pins | Vivado IP catalog |
| `jtag_tristate.v` | Floats TCK, TMS, TDI when the enable bit is 0 | `pl/` in this folder |
| Pin constraints | Four 1.8 V pins to J9 pins 58 to 61 | `pl/ku5p_jtag.xdc` |

### Host boot and kernel

| Component | Purpose | Source |
|---|---|---|
| Host bitstream containing the above | Must be loaded before programming starts | Your Vivado build |
| Device tree entries | Debug Bridge as a UIO device; expander and AXI GPIO as GPIO chips | `sw/system-user.dtsi` |
| Generic UIO platform driver | Exposes the Debug Bridge registers as `/dev/uioN` | In-tree kernel driver |
| GPIO expander driver | Power enable, `PROGRAM_B`, level shifter enable, and optionally DONE and `INIT_B` | In-tree `pca953x` driver; the part is a TCA9555 at I2C address 0x27 |
| AXI GPIO driver | JTAG output enable bit | In-tree kernel driver |

### Host userspace

| Component | Purpose | Source |
|---|---|---|
| `xvcServer` (memory-mapped build) | Bridges XVC messages to the Debug Bridge registers | AMD XilinxVirtualCable repository |
| openFPGALoader with XVC client | JTAG sequences, helper bitstream, flash erase, write, verify | openFPGALoader project |
| `spiOverJtag_xcku5p-ffvb676.bit.gz` | Helper bitstream for this exact part and package | Installed with openFPGALoader |
| GPIO sysfs interface (`/sys/class/gpio`) | Set and read the GPIO lines | Kernel option `CONFIG_GPIO_SYSFS` |
| `ku5p-flash.sh` and `ku5p-flash.conf` | Sequence the whole operation | `sw/` in this folder |
| KU5P image file | The payload | KU5P Vivado build |

## Programming sequence

This is what `sw/ku5p-flash.sh flash <image>` does:

1. Check the settings, the GPIO chips and the UIO device of the Debug Bridge.
2. If the module is off: hold `PROGRAM_B` low, turn module power on (`MOD_PDN2` high), wait for the rails, release `PROGRAM_B`.
3. Enable the JTAG pins (output enable bit high) and start `xvcServer`.
4. Detect the device and confirm it is exactly one XCKU5P.
5. Write the image to U2 and verify it. openFPGALoader then resets the KU5P.
6. Wait for the boot, then read DONE over JTAG.
7. Stop `xvcServer`, float the JTAG pins, and power-cycle the module.
8. Wait for the boot, read DONE over JTAG again, stop `xvcServer` and float the JTAG pins.

DONE is read from the KU5P status register over JTAG, not from the expander. The
expander route needs the level shifter enable (`MOD_FPGASEL`) high, which lets buffer U3
drive a net that the running KU5P design may also drive from pin W14. The script keeps
that route as an option.

## Nothing is added to the KU5P

This design adds no RTL, no IP, no constraints and no software to the KU5P. The JTAG
port and the SPI pins of U2 are part of the KU5P configuration hardware. During a
write, openFPGALoader loads its own helper into the KU5P over JTAG, uses it to reach
U2, then resets the KU5P so it boots from U2. The helper is
`spiOverJtag_xcku5p-ffvb676.bit.gz`, shipped with openFPGALoader. It replaces the
running design only for the duration of the write.

The file written to U2 is the KU5P boot image you already build. For that image to
boot from U2 on this board, it needs the settings below. They are properties of that
image, not extra work for this design. You already confirmed the four shared pins
stay high-Z.

| Setting | Value | Why |
|---|---|---|
| `CONFIG_MODE` | `SPIx4` | Boot from U2 only |
| `BITSTREAM.CONFIG.SPI_BUSWIDTH` | `4` | Same |
| `CONFIG_VOLTAGE` / `CFGBVS` | `1.8` / `GND` | Bank 0 is 1.8 V |
| `BITSTREAM.CONFIG.SPI_32BIT_ADDR` | Design owner's choice | The schematic note says "Quad SPI (32b)", which I read as 32-bit addressing. Either setting can boot an image stored at address 0 |
| `BITSTREAM.GENERAL.COMPRESS` | `TRUE` recommended | Smaller image, shorter write and boot |
| `BITSTREAM.CONFIG.CONFIGRATE` or the external clock option | Design owner's choice | Sets how fast the KU5P reads the flash at boot. At the default rate (3 MHz as I recall it) I estimate about 11 s for an uncompressed image. The board has a 100 MHz oscillator on the EMCCLK pin for a faster boot |
| Pins AD24, AD26, AC26, AF25 | Left high-Z (you confirmed this) | They share nets with the JTAG lines |

openFPGALoader accepts the image as `.bit`, `.bin` or `.mcs` and writes it at flash
address 0. An uncompressed KU5P image is roughly 16 MB; U2 holds 128 MB.

## Factory programming and field update

The same flow serves both. The differences to plan for when field update is added:

- **Service interruption:** loading the helper bitstream stops the running KU5P design for the whole write.
- **Interrupted write:** with no fallback image, a write cut short leaves the KU5P unable to boot until the host programs it again. JTAG keeps working in that state, so recovery is to run the write again.
- **Access to JTAG:** a running KU5P design that drives the shared bank 64 pins would block the host. Pulsing `PROGRAM_B` clears the design and restores access.

## Risks and open points

| # | Point | Effect |
|---|---|---|
| 1 | Nothing here has run on hardware | Every step needs the bring-up plan |
| 2 | `PROGRAM_B` net has a pull-up to 3.3 V (R212) on the iULTRA-IP board; the pin is 1.8 V | You said a translator on the main board keeps it at 1.8 V. That holds only while the translator actively drives the line high; measure it in bring-up |
| 3 | TCK rate over the J9 connector is unknown | Start slow; raise after the IDCODE reads reliably |
| 4 | Write time is unmeasured | Expect minutes for erase, write and verify; measure during bring-up |
| 5 | `xvcServer` listens on all network interfaces and has no authentication | Run it only during programming, or firewall the port |
| 6 | The TCA9555 powers up with all lines as inputs with weak internal pull-ups | Check that the module stays off, and `PROGRAM_B` is in a safe state, between host power-up and the first script run |
| 7 | Reading the KU5P status register over JTAG during a boot from flash may disturb that boot (my belief, unconfirmed) | The script waits a fixed time and reads once; see `sw/README.md` |

## Alternatives not chosen

- **Linux FPGA manager:** I know of no in-tree FPGA manager driver that works over JTAG. Its serial-configuration drivers need the KU5P's CCLK and data-in pins, and I found no route from those to J9.
- **Loading the KU5P fabric at every boot:** works with the same hardware, but the goal is self-boot from flash.
- **GPIO bit-banged JTAG:** needs no Debug Bridge but is far slower for a 16 MB image.
- **OpenOCD:** can drive the Debug Bridge directly, but openFPGALoader already ships the flash helper for this exact part.

## Sources

- iULTRA-IP Rev A schematic, sheets 3, 4, 7 and 22.
- AMD PG245, Debug Bridge product guide.
- AMD XAPP1251 and the XilinxVirtualCable repository (`xvcServer`).
- openFPGALoader source: cable list, FPGA list, `spiOverJtag` files, flash database (MT25QU01G is listed).
