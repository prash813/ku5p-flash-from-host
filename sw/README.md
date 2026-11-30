# Host software: building, installing, using

Everything here runs on the ZU7EV under PetaLinux. Nothing has been run on the real
hardware; "What was tested" at the end says what was checked on a PC.

## Files

| File | What it is | Goes to |
|---|---|---|
| `system-user.dtsi` | Device tree fragment | PetaLinux project, merged into its `system-user.dtsi` |
| `ku5p-flash.conf` | Settings: GPIO lines, device names, delays | `/etc/ku5p-flash.conf` on the host |
| `ku5p-flash.sh` | Programming script | `/usr/bin/ku5p-flash.sh` on the host |

## What must be on the host

| Piece | Purpose | How to get it |
|---|---|---|
| Kernel: `CONFIG_UIO`, `CONFIG_UIO_PDRV_GENIRQ` | Debug Bridge registers as `/dev/uioN` | `petalinux-config -c kernel` |
| Kernel: `CONFIG_GPIO_SYSFS` | `/sys/class/gpio` | same |
| Kernel: `CONFIG_GPIO_PCA953X` | TCA9555 expander | same |
| Kernel: `CONFIG_GPIO_XILINX` | AXI GPIO for the JTAG output enable | same |
| Boot argument `uio_pdrv_genirq.of_id=generic-uio` | Lets the UIO driver bind to the Debug Bridge | See `system-user.dtsi` |
| `xvcServer_mmap` | Bridges openFPGALoader to the Debug Bridge | Build, below |
| `openFPGALoader` and one helper file | Writes the flash | Build, below |
| `ku5p-flash.sh`, `ku5p-flash.conf` | Sequence the job | This folder |

I expect the four kernel options to be on already in the stock PetaLinux kernel
configuration, but I have not checked your project. The GPIO sysfs interface is
deprecated upstream; it still exists, and it is what you asked to use.

## Build `xvcServer_mmap`

Source: AMD's XilinxVirtualCable repository (CC0 licence per the file header).

```sh
git clone https://github.com/Xilinx/XilinxVirtualCable.git
cd XilinxVirtualCable/jtag/zynqMP/src/user
sed -i '/^#define USE_IOCTL$/d' xvcServer.c
$CC -Wall -O2 -o xvcServer_mmap xvcServer.c
```

- `$CC` is the cross compiler from the PetaLinux SDK environment (`source environment-setup-...`).
- The `sed` line is required. The source has `#define USE_IOCTL` hard-coded, which selects AMD's out-of-tree kernel driver instead of UIO. Without the edit the build fails on a missing header.
- Install the result as `/usr/bin/xvcServer_mmap`.

## Build `openFPGALoader`

Source: https://github.com/trabucayre/openFPGALoader (Apache 2.0). It needs CMake, a
C++17 compiler and zlib. The options below leave out every USB cable, so no libusb or
libftdi is needed.

```sh
git clone https://github.com/trabucayre/openFPGALoader.git
cd openFPGALoader && mkdir build && cd build
cmake .. -DCMAKE_INSTALL_PREFIX=/usr \
    -DENABLE_CABLE_ALL=OFF -DENABLE_XILINX_VIRTUAL_CABLE_CLIENT=ON \
    -DENABLE_VENDORS_ALL=OFF -DENABLE_XILINX_SUPPORT=ON \
    -DENABLE_USB_SCAN=OFF -DENABLE_UDEV=OFF
make -j"$(nproc)"
make install DESTDIR=/path/to/staging
```

Only two files from the install are needed on the host:

| File | Install path |
|---|---|
| `openFPGALoader` | `/usr/bin/openFPGALoader` |
| `spiOverJtag_xcku5p-ffvb676.bit.gz` | `/usr/share/openFPGALoader/` |

The second file is the helper design that openFPGALoader loads into the KU5P to reach
the flash. If it has to live elsewhere, set the environment variable
`OPENFPGALOADER_SOJ_DIR` to its directory.

## Install and configure the script

1. Copy `ku5p-flash.sh` to `/usr/bin/` (mode 755) and `ku5p-flash.conf` to `/etc/`.
2. Boot the host with the new PL design and device tree, then look up the two GPIO chips:

   ```sh
   grep . /sys/class/gpio/gpiochip*/label
   ```

   Expect one label ending in `-0027` (the expander) and one ending in `.gpio` whose
   address is the base address of `axi_gpio_ku5p_oe`.
3. Edit `/etc/ku5p-flash.conf` and set `OE_CHIP_LABEL` to the `.gpio` label from step 2. The expander lines are already set: P00 power enable, P01 `PROGRAM_B`, P02 level shifter enable.
4. Check: `ku5p-flash.sh status` lists the lines and the UIO device without touching anything.

## Using the script

| Command | What it does |
|---|---|
| `ku5p-flash.sh status` | Shows the GPIO lines and the UIO device. Changes nothing |
| `ku5p-flash.sh power-on` | Module on, `PROGRAM_B` released |
| `ku5p-flash.sh detect` | Checks that exactly one XCKU5P answers on JTAG |
| `ku5p-flash.sh status --jtag` | Also prints the KU5P status register |
| `ku5p-flash.sh load design.bit` | Loads a design straight into the KU5P (not kept at power-off) |
| `ku5p-flash.sh flash-id` | Identifies the flash through the KU5P |
| `ku5p-flash.sh flash design.bit` | Writes and verifies the flash, then checks that the KU5P boots from it, also after a power cycle |
| `ku5p-flash.sh reset` | Pulses `PROGRAM_B`, then checks that the KU5P boots from flash |
| `ku5p-flash.sh power-off` | JTAG pins floated, module off |

The script must run as root. It exits with 0 on success, 1 on an error and 2 on a
wrong command line. Logs of the last run are in `/run/ku5p-flash/`.

## Behaviour to know about

- **JTAG pins are driven only while needed.** The script turns the output enable on before it starts `xvcServer` and off when it ends, also after an error, Ctrl-C or a closed terminal.
- **`xvcServer` runs only during a command.** It listens on all network interfaces without authentication, so it is not left running.
- **Power stays as it is after a failure.** The module is left powered so that the fault can be examined.
- **DONE is read over JTAG by default, once, after a fixed wait** (`BOOT_WAIT`, 30 s). It is not polled during the boot. Reading the status register sends commands into the KU5P's configuration logic, and I believe that can disturb a boot from flash that is still running. I have not confirmed this for the KU5P, so the script avoids it. Shorten `BOOT_WAIT` once the real boot time is measured.
- **Reading DONE through the expander is optional** (`STATUS_VIA=gpio`). It raises the level shifter enable, which lets buffer U3 drive the `MOD_RDYn` net. If the running KU5P design also drives that net from its pin W14, the two fight. Use it only if the KU5P design keeps W14 as an input.
- **A killed script can leave `PROGRAM_B` low.** `kill -9` during a reset pulse skips the cleanup. `ku5p-flash.sh power-on` puts it right.
- **A signal sent only to the script waits for the current step.** `kill <pid>` takes effect when the step in progress (a wait, or an openFPGALoader run) ends. Ctrl-C and a closed terminal reach the running step too, so they act at once.
- **One run at a time.** A second run stops with a message while the first holds the lock in `/run/ku5p-flash/lock`.

## What was tested

All on an x86-64 PC. "Simulated device" is a small XVC server I wrote that behaves like
a JTAG chain with one XCKU5P (IDCODE and instruction register only, no flash behind it).

| Item | Check | Result |
|---|---|---|
| `xvcServer_mmap` build steps | Compiled with `gcc -Wall` after the `sed` edit; unedited source also tried | Edited source builds without warnings; unedited fails as described |
| openFPGALoader build steps | Built with the options above from commit `ea44bb1` (reports v1.2.0) | Builds; XVC client and the KU5P helper file present |
| openFPGALoader over XVC | `--detect` against the simulated device | Reports `xcku5p`, IR length 6 |
| openFPGALoader flash write | Run against the simulated device | Loads the helper design, then stops at the flash ID, as expected with no flash |
| `ku5p-flash.sh` | shellcheck | No findings |
| `ku5p-flash.sh` | Every command under `dash` and busybox `sh`, with stand-in sysfs files, the simulated device, and a stand-in openFPGALoader for the write and status steps | Order of GPIO actions as designed; pass and fail paths give the right exit code |
| `ku5p-flash.sh` error handling | Missing tools, missing UIO device, wrong settings, no device, wrong device, write failure, DONE low, busy port, second run, Ctrl-C, SIGTERM, SIGHUP, closed output pipe | Clear message; JTAG pins floated, `xvcServer` stopped, lock removed |
| `system-user.dtsi` | Compiled with `dtc` against stand-in nodes, with and without the expander node | Compiles |

Not tested: anything on the ZU7EV, the real `xvcServer` talking to a Debug Bridge, a
real flash write, the GPIO `export` step (the stand-in files cannot create new entries),
and all timing.
