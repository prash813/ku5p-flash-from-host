#!/bin/sh
# ku5p-flash.sh: program the iULTRA-IP board's KU5P boot flash from the ZU7EV host.
#
# Path: openFPGALoader -> xvcServer -> Debug Bridge in the host PL -> KU5P JTAG.
# Power, PROGRAM_B and the level shifter enable go through the TCA9555 GPIO
# expander; the JTAG output enable is a 1-bit AXI GPIO. All GPIO access uses
# the sysfs interface (/sys/class/gpio).
#
# Settings: /etc/ku5p-flash.conf (see ku5p-flash.conf in this folder).
#
# Status: tested only on a PC against stand-in sysfs files, a stand-in
# xvcServer and a simulated JTAG device. Not run on the real hardware.

set -eu

PROG=${0##*/}
CONF=${KU5P_FLASH_CONF:-/etc/ku5p-flash.conf}
RUN_DIR=${KU5P_RUN_DIR:-/run/ku5p-flash}
# Test hook: a directory that holds a stand-in "sys" tree. Empty on the target.
TEST_ROOT=${KU5P_TEST_ROOT:-}
GPIO_DIR=$TEST_ROOT/sys/class/gpio
UIO_DIR=$TEST_ROOT/sys/class/uio

XVC_PID=
JTAG_ON=0
LOCKED=0

usage() {
    cat <<EOF
Usage: $PROG [-c CONFIG] COMMAND

Commands:
  flash IMAGE [--no-cold-boot]
                  Write IMAGE (.bit, .bin or .mcs) to the KU5P boot flash and
                  verify it. Then check that the KU5P boots from the flash:
                  once after the reset that ends the write, and once after a
                  power cycle (skipped with --no-cold-boot).
  load BITFILE    Load BITFILE straight into the KU5P (lost at power-off).
  detect          Check that the KU5P answers on JTAG.
  flash-id        Identify the boot flash through the KU5P. This loads the
                  helper design, so it stops the running KU5P design.
  status [--jtag] Show the GPIO lines. With --jtag also read the KU5P status
                  register (do not use while the KU5P is booting from flash).
  power-on        Switch the module on and release PROGRAM_B.
  power-off       Float the JTAG pins and switch the module off.
  power-cycle     power-off, wait, power-on.
  reset           Pulse PROGRAM_B and wait for the KU5P to boot from flash.
  help            Show this text.

CONFIG defaults to /etc/ku5p-flash.conf.
EOF
}

info() { printf '%s\n' "$*"; }
warn() { printf '%s: warning: %s\n' "$PROG" "$*" >&2; }
die()  { printf '%s: error: %s\n' "$PROG" "$*" >&2; exit 1; }

is_uint() {
    case $1 in
        '' | *[!0-9]*) return 1 ;;
    esac
    return 0
}

# --- Configuration ------------------------------------------------------------

load_config() {
    EXP_CHIP_LABEL='*-0027'
    EXP_LINE_PWR_EN=TODO
    EXP_LINE_PROGB=TODO
    EXP_LINE_FPGASEL=TODO
    EXP_LINE_DONE=none
    EXP_LINE_INITB=none
    PROGB_RELEASE=high
    OE_CHIP_LABEL=TODO
    OE_LINE=0
    STATUS_VIA=jtag
    XVC_UIO_NAME=debug_bridge
    XVC_UIO_DEV=
    XVCSERVER=xvcServer_mmap
    XVC_PORT=2542
    OPENFPGALOADER=openFPGALoader
    FPGA_PART=xcku5p-ffvb676
    EXPECT_MODEL=xcku5p
    OFL_FLASH_EXTRA_ARGS=
    POWER_ON_DELAY=2
    POWER_OFF_DELAY=3
    BOOT_WAIT=30

    [ -r "$CONF" ] || die "cannot read configuration file $CONF"
    # The "." command searches PATH for a name without a slash.
    case $CONF in
        */*) ;;
        *) CONF=./$CONF ;;
    esac
    # shellcheck disable=SC1090
    . "$CONF"

    lc_todo=
    lc_value=
    for lc_name in EXP_LINE_PWR_EN EXP_LINE_PROGB EXP_LINE_FPGASEL EXP_LINE_DONE \
        EXP_LINE_INITB OE_CHIP_LABEL OE_LINE; do
        eval "lc_value=\$$lc_name"
        [ "$lc_value" != TODO ] || lc_todo="$lc_todo $lc_name"
    done
    [ -z "$lc_todo" ] || die "$CONF still has TODO values:$lc_todo"

    for lc_name in EXP_LINE_PWR_EN EXP_LINE_PROGB EXP_LINE_FPGASEL EXP_LINE_DONE \
        EXP_LINE_INITB OE_LINE; do
        eval "lc_value=\$$lc_name"
        [ "$lc_value" = none ] || is_uint "$lc_value" ||
            die "$lc_name must be a line number or none, not '$lc_value'"
    done
    for lc_name in XVC_PORT POWER_ON_DELAY POWER_OFF_DELAY BOOT_WAIT; do
        eval "lc_value=\$$lc_name"
        is_uint "$lc_value" || die "$lc_name must be a whole number, not '$lc_value'"
    done
    case $PROGB_RELEASE in
        high | input) ;;
        *) die "PROGB_RELEASE must be high or input, not '$PROGB_RELEASE'" ;;
    esac
    case $STATUS_VIA in
        jtag) ;;
        gpio)
            [ "$EXP_LINE_DONE" != none ] || die "STATUS_VIA=gpio needs EXP_LINE_DONE"
            [ "$EXP_LINE_FPGASEL" != none ] || die "STATUS_VIA=gpio needs EXP_LINE_FPGASEL"
            ;;
        *) die "STATUS_VIA must be jtag or gpio, not '$STATUS_VIA'" ;;
    esac
}

# --- GPIO through sysfs ---------------------------------------------------------

# chip_dir PATTERN: print the gpiochip directory whose label matches PATTERN.
chip_dir() {
    cd_found=
    cd_count=0
    for cd_dir in "$GPIO_DIR"/gpiochip*; do
        [ -r "$cd_dir/label" ] || continue
        cd_label=$(cat "$cd_dir/label")
        # The pattern is meant to be matched as a pattern.
        # shellcheck disable=SC2254
        case $cd_label in
            $1)
                cd_found=$cd_dir
                cd_count=$((cd_count + 1))
                ;;
        esac
    done
    [ "$cd_count" -ne 0 ] ||
        die "no GPIO chip with label '$1' in $GPIO_DIR (is the driver loaded, is CONFIG_GPIO_SYSFS on?)"
    [ "$cd_count" -eq 1 ] ||
        die "$cd_count GPIO chips match label '$1'; write the full label in $CONF"
    printf '%s\n' "$cd_found"
}

# line_gpio PATTERN LINE: export the line and print its global GPIO number.
# Prints nothing when LINE is none.
line_gpio() {
    [ "$2" != none ] || return 0
    lg_dir=$(chip_dir "$1")
    lg_base=$(cat "$lg_dir/base")
    lg_ngpio=$(cat "$lg_dir/ngpio")
    [ "$2" -lt "$lg_ngpio" ] ||
        die "line $2 does not exist on GPIO chip '$(cat "$lg_dir/label")' ($lg_ngpio lines)"
    lg_num=$((lg_base + $2))
    if [ ! -d "$GPIO_DIR/gpio$lg_num" ]; then
        echo "$lg_num" >"$GPIO_DIR/export" || die "cannot export GPIO $lg_num"
    fi
    [ -d "$GPIO_DIR/gpio$lg_num" ] || die "GPIO $lg_num did not appear after export"
    printf '%s\n' "$lg_num"
}

resolve_lines() {
    GPIO_JTAG_OE=$(line_gpio "$OE_CHIP_LABEL" "$OE_LINE")
    GPIO_PWR_EN=$(line_gpio "$EXP_CHIP_LABEL" "$EXP_LINE_PWR_EN")
    GPIO_PROGB=$(line_gpio "$EXP_CHIP_LABEL" "$EXP_LINE_PROGB")
    GPIO_FPGASEL=$(line_gpio "$EXP_CHIP_LABEL" "$EXP_LINE_FPGASEL")
    GPIO_DONE=$(line_gpio "$EXP_CHIP_LABEL" "$EXP_LINE_DONE")
    GPIO_INITB=$(line_gpio "$EXP_CHIP_LABEL" "$EXP_LINE_INITB")
    [ -n "$GPIO_JTAG_OE" ] || die "OE_LINE must not be none: the JTAG pins need an output enable"
}

# drive GPIO 0|1: make the line an output at that level. Writing "high" or
# "low" to the direction file sets direction and level in one step.
# Does nothing for a line that is set to none.
drive() {
    [ -n "$1" ] || return 0
    if [ "$2" = 1 ]; then
        echo high >"$GPIO_DIR/gpio$1/direction"
    else
        echo low >"$GPIO_DIR/gpio$1/direction"
    fi
}

# release GPIO: stop driving the line.
release() {
    [ -n "$1" ] || return 0
    echo in >"$GPIO_DIR/gpio$1/direction"
}

# show_line TEXT GPIO
show_line() {
    if [ -z "$2" ]; then
        info "  $1: not connected (none)"
    else
        info "  $1: gpio$2 $(cat "$GPIO_DIR/gpio$2/direction") $(cat "$GPIO_DIR/gpio$2/value")"
    fi
}

# --- Module power and reset -----------------------------------------------------

progb_assert() { drive "$GPIO_PROGB" 0; }

progb_release() {
    if [ "$PROGB_RELEASE" = high ]; then
        drive "$GPIO_PROGB" 1
    else
        release "$GPIO_PROGB"
    fi
}

# True when this script (or a previous run) is driving the power enable high.
is_powered() {
    [ -n "$GPIO_PWR_EN" ] || return 0
    [ "$(cat "$GPIO_DIR/gpio$GPIO_PWR_EN/direction")" = out ] || return 1
    [ "$(cat "$GPIO_DIR/gpio$GPIO_PWR_EN/value")" = 1 ]
}

power_on() {
    info "Switching the module on"
    jtag_end
    drive "$GPIO_JTAG_OE" 0
    drive "$GPIO_FPGASEL" 0
    progb_assert
    drive "$GPIO_PWR_EN" 1
    sleep "$POWER_ON_DELAY"
    progb_release
}

power_off() {
    info "Switching the module off"
    jtag_end
    drive "$GPIO_JTAG_OE" 0
    drive "$GPIO_FPGASEL" 0
    progb_assert
    drive "$GPIO_PWR_EN" 0
}

# --- JTAG path: output enable, xvcServer, openFPGALoader -------------------------

find_uio() {
    if [ -n "$XVC_UIO_DEV" ]; then
        printf '%s\n' "$XVC_UIO_DEV"
        return 0
    fi
    for fu_dir in "$UIO_DIR"/uio*; do
        [ -r "$fu_dir/name" ] || continue
        [ "$(cat "$fu_dir/name")" = "$XVC_UIO_NAME" ] || continue
        if [ -r "$fu_dir/maps/map0/size" ]; then
            fu_size=$(cat "$fu_dir/maps/map0/size")
            [ $((fu_size)) -ge 65536 ] ||
                die "${fu_dir##*/} maps only $fu_size bytes; xvcServer needs 0x10000 (set the Debug Bridge address range to 64K)"
        fi
        printf '/dev/%s\n' "${fu_dir##*/}"
        return 0
    done
    die "no UIO device named '$XVC_UIO_NAME' (is the host PL loaded, is the device tree entry in place?)"
}

jtag_begin() {
    [ "$JTAG_ON" = 0 ] || return 0
    command -v "$XVCSERVER" >/dev/null 2>&1 || die "$XVCSERVER not found"
    command -v "$OPENFPGALOADER" >/dev/null 2>&1 || die "$OPENFPGALOADER not found"
    jb_uio=$(find_uio)
    drive "$GPIO_JTAG_OE" 1
    JTAG_ON=1
    "$XVCSERVER" -d "$jb_uio" -p "$XVC_PORT" >"$RUN_DIR/xvcServer.log" 2>&1 &
    XVC_PID=$!
    sleep 1
    if ! kill -0 "$XVC_PID" 2>/dev/null; then
        XVC_PID=
        cat "$RUN_DIR/xvcServer.log" >&2
        die "$XVCSERVER stopped right after start (device $jb_uio, port $XVC_PORT)"
    fi
}

# Stop xvcServer and float the JTAG pins. Safe to call at any time.
jtag_end() {
    if [ -n "$XVC_PID" ]; then
        kill "$XVC_PID" 2>/dev/null || true
        wait "$XVC_PID" 2>/dev/null || true
        XVC_PID=
    fi
    if [ "$JTAG_ON" = 1 ]; then
        drive "$GPIO_JTAG_OE" 0
        JTAG_ON=0
    fi
}

ofl() {
    "$OPENFPGALOADER" -c xvc-client --ip 127.0.0.1 --port "$XVC_PORT" "$@"
}

# The exit status of "openFPGALoader --detect" is 0 even when TDO is stuck
# high and no device is found, so the output is checked instead.
detect() {
    if ! ofl --detect >"$RUN_DIR/detect.log" 2>&1; then
        cat "$RUN_DIR/detect.log" >&2
        die "JTAG detection failed (is the module powered, are the JTAG pins correct?)"
    fi
    de_count=$(grep -c '^index ' "$RUN_DIR/detect.log" || true)
    if [ "$de_count" != 1 ] ||
        ! grep -q "model[[:space:]]*${EXPECT_MODEL}[[:space:]]*\$" "$RUN_DIR/detect.log"; then
        cat "$RUN_DIR/detect.log" >&2
        die "expected exactly one $EXPECT_MODEL on the JTAG chain, found $de_count device(s)"
    fi
    info "JTAG: found $EXPECT_MODEL,$(grep 'idcode' "$RUN_DIR/detect.log" | tr '\t' ' ')"
}

# read_status: set ST_DONE and ST_INITB (0, 1 or empty when unknown).
read_status() {
    ST_DONE=
    ST_INITB=
    if [ "$STATUS_VIA" = gpio ]; then
        release "$GPIO_DONE"
        release "$GPIO_INITB"
        drive "$GPIO_FPGASEL" 1
        ST_DONE=$(cat "$GPIO_DIR/gpio$GPIO_DONE/value")
        [ -z "$GPIO_INITB" ] || ST_INITB=$(cat "$GPIO_DIR/gpio$GPIO_INITB/value")
        drive "$GPIO_FPGASEL" 0
        return 0
    fi
    jtag_begin
    ofl --read-register STAT >"$RUN_DIR/stat.log" 2>&1 || return 1
    ST_DONE=$(awk '$1 == "Done" { sub(/^0x/, "", $2); print $2 }' "$RUN_DIR/stat.log")
    ST_INITB=$(awk '$1 == "INIT" && $2 == "B" { sub(/^0x/, "", $3); print $3 }' "$RUN_DIR/stat.log")
    [ -n "$ST_DONE" ]
}

# wait_done: give the KU5P BOOT_WAIT seconds to boot from flash, then check DONE.
#
# With STATUS_VIA=jtag the status register is read once, after the wait. It is
# not polled: reading it sends commands into the KU5P's configuration logic,
# which may disturb a boot from flash that is still in progress.
# With STATUS_VIA=gpio the DONE line is polled once a second.
wait_done() {
    info "Giving the KU5P up to $BOOT_WAIT s to boot from flash"
    if [ "$STATUS_VIA" = jtag ]; then
        sleep "$BOOT_WAIT"
        if read_status && [ "$ST_DONE" = 1 ]; then
            return 0
        fi
        return 1
    fi
    wd_left=$BOOT_WAIT
    while :; do
        read_status
        [ "$ST_DONE" != 1 ] || return 0
        [ "$wd_left" -gt 0 ] || return 1
        sleep 1
        wd_left=$((wd_left - 1))
    done
}

boot_failed() {
    [ ! -r "$RUN_DIR/stat.log" ] || [ "$STATUS_VIA" != jtag ] || cat "$RUN_DIR/stat.log" >&2
    die "$1: DONE is not high after $BOOT_WAIT s (DONE=${ST_DONE:-?} INIT_B=${ST_INITB:-?})"
}

# --- Commands ---------------------------------------------------------------------

cmd_status() {
    info "GPIO lines (direction, level):"
    show_line "JTAG output enable       " "$GPIO_JTAG_OE"
    show_line "module power enable      " "$GPIO_PWR_EN"
    show_line "PROGRAM_B                " "$GPIO_PROGB"
    show_line "level shifter enable     " "$GPIO_FPGASEL"
    show_line "DONE (valid if shifter on)" "$GPIO_DONE"
    show_line "INIT_B (valid if shifter on)" "$GPIO_INITB"
    info "Debug Bridge UIO device: $(find_uio)"
    [ "${1:-}" = --jtag ] || return 0
    is_powered || die "the module power enable is not driven high; run '$PROG power-on' first"
    jtag_begin
    detect
    ofl --read-register STAT || die "cannot read the KU5P status register"
}

cmd_detect() {
    is_powered || power_on
    jtag_begin
    detect
}

cmd_flash_id() {
    is_powered || power_on
    jtag_begin
    detect
    ofl --fpga-part "$FPGA_PART" --detect -f || die "cannot identify the boot flash"
}

cmd_load() {
    [ -r "$1" ] || die "cannot read $1"
    is_powered || power_on
    jtag_begin
    detect
    info "Loading $1 into the KU5P"
    ofl -m "$1" || die "loading the KU5P failed"
    read_status || true
    [ "$ST_DONE" = 1 ] || boot_failed "after load"
    info "PASS: KU5P is configured (DONE high). This design is lost at power-off."
}

cmd_reset() {
    [ -n "$GPIO_PROGB" ] || die "PROGRAM_B is not connected (EXP_LINE_PROGB=none)"
    is_powered || die "the module power enable is not driven high; run '$PROG power-on' first"
    info "Pulsing PROGRAM_B"
    progb_assert
    sleep 1
    progb_release
    wait_done || boot_failed "after PROGRAM_B pulse"
    info "PASS: KU5P booted from flash (DONE high)"
}

cmd_flash() {
    cf_image=$1
    cf_cold=$2
    [ -r "$cf_image" ] || die "cannot read $cf_image"
    [ -s "$cf_image" ] || die "$cf_image is empty"
    case $cf_image in
        *.bit | *.bin | *.mcs | *.bit.gz | *.bin.gz) ;;
        *) warn "$cf_image does not end in .bit, .bin or .mcs; openFPGALoader may reject it" ;;
    esac

    is_powered || power_on
    jtag_begin
    detect

    info "Writing $cf_image to the KU5P boot flash. This stops the running KU5P design."
    # OFL_FLASH_EXTRA_ARGS is a list of options and is split on purpose.
    # shellcheck disable=SC2086
    ofl --fpga-part "$FPGA_PART" -f --verify $OFL_FLASH_EXTRA_ARGS "$cf_image" ||
        die "flash write or verify failed; the KU5P may not boot until the write is repeated"

    info "Flash written and verified. Waiting for the KU5P to boot from it."
    wait_done || boot_failed "boot after flash write"
    info "KU5P booted from flash after the reset (DONE high)"

    if [ "$cf_cold" = 0 ]; then
        jtag_end
        info "PASS (power-cycle check skipped)"
        return 0
    fi
    if [ -z "$GPIO_PWR_EN" ]; then
        jtag_end
        warn "no power enable line configured; the power-cycle check was not done"
        info "PASS (without power-cycle check)"
        return 0
    fi
    power_off
    sleep "$POWER_OFF_DELAY"
    power_on
    wait_done || boot_failed "boot after power cycle"
    jtag_end
    info "PASS: flash written, verified, and the KU5P boots from it after a power cycle"
}

# --- Main ----------------------------------------------------------------------------

# Runs on every exit, also after a signal: stop xvcServer, float the JTAG pins,
# drop the lock. Signals are ignored meanwhile so that it always completes.
cleanup() {
    set +e
    trap '' HUP INT PIPE TERM
    jtag_end
    [ "$LOCKED" = 0 ] || rmdir "$RUN_DIR/lock" 2>/dev/null
}

if [ "${1:-}" = -c ]; then
    [ $# -ge 2 ] || { usage >&2; exit 2; }
    CONF=$2
    shift 2
fi

CMD=${1:-help}
[ $# -eq 0 ] || shift

case $CMD in
    help | -h | --help) usage; exit 0 ;;
    flash)
        IMAGE=
        COLD=1
        for arg in "$@"; do
            case $arg in
                --no-cold-boot) COLD=0 ;;
                -*) usage >&2; exit 2 ;;
                *) [ -z "$IMAGE" ] || { usage >&2; exit 2; }; IMAGE=$arg ;;
            esac
        done
        [ -n "$IMAGE" ] || { usage >&2; exit 2; }
        ;;
    load) [ $# -eq 1 ] || { usage >&2; exit 2; } ;;
    status)
        [ $# -eq 0 ] || [ "$*" = --jtag ] || { usage >&2; exit 2; }
        ;;
    detect | flash-id | power-on | power-off | power-cycle | reset)
        [ $# -eq 0 ] || { usage >&2; exit 2; }
        ;;
    *) usage >&2; exit 2 ;;
esac

[ -n "$TEST_ROOT" ] || [ "$(id -u)" -eq 0 ] || die "must run as root"

load_config
mkdir -p "$RUN_DIR"
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 141' PIPE
trap 'exit 143' TERM
mkdir "$RUN_DIR/lock" 2>/dev/null ||
    die "another $PROG is running (if not, remove $RUN_DIR/lock)"
LOCKED=1
resolve_lines

case $CMD in
    flash) cmd_flash "$IMAGE" "$COLD" ;;
    load) cmd_load "$1" ;;
    detect) cmd_detect; jtag_end ;;
    flash-id) cmd_flash_id; jtag_end ;;
    status) cmd_status "${1:-}"; jtag_end ;;
    power-on) power_on ;;
    power-off) power_off ;;
    power-cycle) power_off; sleep "$POWER_OFF_DELAY"; power_on ;;
    reset) cmd_reset; jtag_end ;;
esac
