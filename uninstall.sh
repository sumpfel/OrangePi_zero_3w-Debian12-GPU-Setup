#!/bin/bash
# Undo everything install.sh did. Takes full effect after a reboot.
# (The GPU driver is never unloaded on a running system - that hangs the board.)
set -uo pipefail

STATE=/var/lib/opi-hw
MAN=$STATE/gpu-files.manifest

[ "$(id -u)" = 0 ] || { echo "run this with sudo:  sudo bash $0"; exit 1; }
echo "=== opi-hw-setup uninstall $(date '+%F %T')" | tee -a "$STATE/install.log" 2>/dev/null

echo "==> fan control"
systemctl disable --now opi-fan.service 2>/dev/null   # restores the kernel's fan trips
rm -f /etc/systemd/system/opi-fan.service /usr/local/sbin/opi-fan /etc/default/opi-fan

echo "==> GPU boot service"
systemctl disable opi-gpu.service opi-gpu-healthy.timer opi-gpu-xcheck.service 2>/dev/null
rm -f /etc/systemd/system/opi-gpu.service /etc/systemd/system/opi-gpu-healthy.service \
      /etc/systemd/system/opi-gpu-healthy.timer /etc/systemd/system/opi-gpu-xcheck.service
systemctl daemon-reload

echo "==> Xorg back to the stock configuration"
rm -f /etc/X11/xorg.conf.d/20-opi-gpu.conf
rm -rf /usr/local/share/opi-hw

echo "==> GPU userspace"
rm -f /etc/ld.so.conf.d/00-pvr-priority.conf
if [ -f "$MAN" ]; then
    while IFS= read -r f; do
        [ -n "$f" ] && rm -f -- "$f"
        if [ -e "$STATE/backup$f" ] || [ -L "$STATE/backup$f" ]; then
            cp -a "$STATE/backup$f" "$f" && echo "  restored $f"
        fi
    done < "$MAN"
    rm -f "$MAN"
fi
rmdir /usr/local/lib/xorg/modules-pvr/drivers /usr/local/lib/xorg/modules-pvr /usr/local/lib/xorg /usr/local/lib/dri 2>/dev/null
rmdir /usr/local/lib/pvr 2>/dev/null
rm -f /etc/vulkan/icd.d/img_icd.json /etc/OpenCL/vendors/pvr.icd /etc/chromium.d/90-opi-gpu
rm -f /usr/local/bin/gpu-gl /usr/local/bin/opi-gpu /usr/local/sbin/opi-gpu
grep -qs 'opi-hw-setup' /usr/local/bin/0ad && rm -f /usr/local/bin/0ad
sed -i '/^# added by opi-hw-setup$/d; /^GSK_RENDERER=cairo$/d' /etc/environment
ldconfig

echo "==> GPU kernel driver (removed from disk; stays loaded until reboot)"
rm -f /etc/modprobe.d/opi-gpu-guard.conf
for ko in /lib/modules/*/extra/pvrsrvkm.ko; do   # every kernel it was installed for
    [ -e "$ko" ] || continue
    rm -f "$ko"
    depmod -a "$(basename "$(dirname "$(dirname "$ko")")")"
done

echo "==> video decoder"
dpkg -P gst-omx-listcomponents gstreamer1.0-omx-allwinner-config gstreamer1.0-omx-allwinner libcedarc-dev-2.0.0-arm64 2>/dev/null
rm -f /etc/udev/rules.d/99-opi-media.rules
udevadm control --reload-rules 2>/dev/null

echo "==> CPU governor"
if [ -f "$STATE/cpufrequtils.orig" ]; then
    cp -a "$STATE/cpufrequtils.orig" /etc/default/cpufrequtils
    gov=$(sed -n 's/^GOVERNOR=//p' /etc/default/cpufrequtils)
    for p in /sys/devices/system/cpu/cpufreq/policy*; do [ -n "$gov" ] && echo "$gov" > "$p/scaling_governor"; done
    rm -f "$STATE/cpufrequtils.orig"
fi

rm -f "$STATE/gpu-boot-pending" "$STATE/gpu-disabled"
echo
echo "=== Removed. Reboot to finish:  sudo reboot"
