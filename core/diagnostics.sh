#!/bin/sh
# A read-only report of what this reader offers for charge control, for
# support requests. Never writes to the chip.

DIR=$(cd "$(dirname "$0")" && pwd)
. "$DIR/platform.sh"

section() {
	echo
	echo "== $1 =="
}

echo "Charge Limit diagnostics"
echo "version: $(cat "$DIR/VERSION" 2>/dev/null)"
echo "date: $(date '+%F %T %Z')"

section "verdict"
if "$DIR/chargectl" status 2>&1; then
	echo "supported: yes"
else
	echo "supported: no"
fi

# The chip is the I2C device's name; the battery's driver can carry another
# chip's name (the BD71828's is bd71827-power).
section "power chip"
chip=
for d in /sys/bus/i2c/devices/*; do
	name=$(cat "$d/name" 2>/dev/null)
	case $name in
	bd71815 | bd71827 | bd71828 | ricoh619 | rc5t619 | max77696) ;;
	*) continue ;;
	esac
	drv=$(readlink -f "$d/driver")
	drv=${drv##*/}
	echo "Power chip: $name (I2C ${d##*/}, driver ${drv:-none})"
	chip=1
done
[ -n "$chip" ] || echo "Power chip: none known (see i2c devices)"
for s in /sys/class/power_supply/*; do
	[ "$(cat "$s/type" 2>/dev/null)" = Battery ] || continue
	drv=$(readlink -f "$s/device/driver")
	drv=${drv##*/}
	if [ -e "$s/charging" ]; then sw=yes; else sw=no; fi
	echo "Battery: ${s##*/} (driver ${drv:-none}, charging switch: $sw)"
done
# The MAX77696's switch is in Lab126's sysdev, not on the battery.
w=/sys/devices/system/wario_charger/wario_charger0
[ -e "$w/mode" ] &&
	echo "Charger: wario_charger0 (mode $(cat "$w/mode" 2>/dev/null), connected $(cat "$w/connected" 2>/dev/null))"
# The MC13892's charger driver (Kindle Paperwhite 1st gen), on SPI, with
# the battery in Lab126's yoshi_battery sysdev; "connected" only while
# plugged in.
a=/sys/devices/platform/aplite_charger.0
if [ -e "$a/charging" ]; then
	echo "Charger: aplite_charger.0 (charging $(cat "$a/charging" 2>/dev/null), connected $(cat "$a/connected" 2>/dev/null || echo 0))"
	[ -d /sys/devices/system/yoshi_battery/yoshi_battery0 ] && echo "Battery: yoshi_battery0"
fi
bq=/sys/class/power_supply/bq256xx-charger
if [ -e "$bq/charge_enabled" ]; then
	model=$(cat "$bq/model_name" 2>/dev/null)
	echo "Charger: ${model:-bq256xx-charger} (driver bq256xx-charger, charge enabled: $(cat "$bq/charge_enabled" 2>/dev/null))"
fi

# Alive, and not stuck: a daemon with SIGCHLD blocked never wakes from its
# nap (wchan sys_rt_sigsuspend, a zombie sleep).
section "daemon"
pid=$(cat /tmp/chargelimitd.lock/pid 2>/dev/null)
if [ -n "$pid" ] && grep -q chargelimitd "/proc/$pid/cmdline" 2>/dev/null; then
	echo "running: pid $pid, version $(cat /tmp/chargelimitd.lock/version 2>/dev/null)"
	grep -e '^State:' -e '^SigBlk:' -e '^SigIgn:' "/proc/$pid/status"
	echo "waiting in: $(cat "/proc/$pid/wchan" 2>/dev/null)"
else
	echo "not running"
fi

section "device"
device_info
echo "kernel: $(uname -a)"
grep -e '^Hardware' -e '^Revision' /proc/cpuinfo

section "i2c devices"
for d in /sys/bus/i2c/devices/*; do
	[ -e "$d" ] || continue
	echo "${d##*/}: $(cat "$d/name" 2>/dev/null)"
done
# Direct register access needs these.
echo "dev nodes: $(ls /dev/i2c-* 2>&1 | tr '\n' ' ')"

# A directory's attributes, [w] if writable (from the mode: root passes
# test -w). 4 KiB fits the BD7182x driver's register dump. dd, not head -c,
# and grep -e, not -E, throughout: the PW1's BusyBox 1.17 has neither.
attrs() {
	for f in "$1"/*; do
		[ -f "$f" ] || continue
		case $(ls -l "$f") in
		??w*) w=" [w]" ;;
		*) w= ;;
		esac
		echo "  ${f##*/}$w: $(dd if="$f" bs=4096 count=1 2>/dev/null | tr '\n' ' ')"
	done
}

section "power supplies"
for s in /sys/class/power_supply/*; do
	[ -e "$s" ] || continue
	echo "[${s##*/}] -> $(readlink -f "$s/device")"
	attrs "$s"
done

# Some drivers put their controls on the device; list each one once.
section "power supply devices"
seen=
for s in /sys/class/power_supply/*; do
	[ -e "$s" ] || continue
	d=$(readlink -f "$s/device") && [ -d "$d" ] || continue
	case "$seen " in
	*" $d "*) continue ;;
	esac
	seen="$seen $d"
	echo "[$d]"
	attrs "$d"
done

# Vendor drivers can put their controls here instead (Lab126's
# wario_charger, wario_battery on a Kindle Paperwhite 7th gen).
section "system devices"
ls /sys/devices/system 2>&1 | tr '\n' ' '
echo
for d in /sys/devices/system/*charg* /sys/devices/system/*batt*; do
	for dev in "$d"/*; do
		[ -d "$dev" ] || continue
		echo "[$dev]"
		attrs "$dev"
	done
done

section "drivers"
echo "modules: $(cut -d' ' -f1 /proc/modules 2>/dev/null | tr '\n' ' ')"
if [ -r /proc/config.gz ]; then
	zcat /proc/config.gz | grep -e '=y$' -e '=m$' |
		grep -i -e charg -e batt -e pmic -e power -e mfd_ -e regulator_ -e rtc_drv
else
	echo "(no /proc/config.gz)"
fi

section "rtc"
for r in /sys/class/rtc/*; do
	[ -e "$r" ] || continue
	echo "${r##*/}: name=$(cat "$r/name" 2>/dev/null) wakealarm=$(cat "$r/wakealarm" 2>/dev/null)" \
		"wakeup=$(cat "$r/device/power/wakeup" 2>/dev/null) count=$(cat "$r/device/power/wakeup_count" 2>/dev/null)"
done

section "settings"
cat "$USER_DIR/config" 2>/dev/null || echo "(no config file, defaults)"

section "log"
tail -n 50 /tmp/chargelimit.log 2>/dev/null

section "kernel log (power related)"
dmesg | grep -i -e bd7 -e ricoh -e pmic -e charg -e batt -e power_supply | tail -n 40
