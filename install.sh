#!/bin/bash
# Orange Pi Zero 3W (Allwinner A733) hardware enablement for the Orange Pi
# Debian 12 "bookworm" image (kernel 6.6.98-sun60iw2). See README.md.
#
#   sudo bash install.sh        then reboot
#   sudo bash uninstall.sh      undo, then reboot
#
# Safe to run again (e.g. after editing files/opi-fan.default).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
F="$HERE/files"
KVER=$(uname -r)
STATE=/var/lib/opi-hw
SHARE=/usr/local/share/opi-hw
MAN=$STATE/gpu-files.manifest
LOG=$STATE/install.log
PVRLIB=/usr/local/lib/pvr          # private dir for the vendor libglapi
GPU_GL_APPS="0ad"                  # desktop-OpenGL apps to launch on the GPU (zink)

die() { echo "ERROR: $*" >&2; exit 1; }
step() { echo; echo "==> $*"; }
apt_install() {
    apt-get install -y --no-install-recommends "$@" || { apt-get update && apt-get install -y --no-install-recommends "$@"; }
}

[ "$(id -u)" = 0 ] || die "run this with sudo:  sudo bash $0"
grep -q '^BOARD=orangepizero3w' /etc/orangepi-release 2>/dev/null || die "this is not an Orange Pi Zero 3W image"
grep -q '^VERSION_CODENAME=bookworm' /etc/os-release || die "this kit is for Debian 12 bookworm"
case "$KVER" in *sun60iw2*) ;; *) die "kernel $KVER is not an Orange Pi sun60iw2 kernel" ;; esac

mkdir -p "$STATE" "$SHARE"
exec > >(tee -a "$LOG") 2>&1
echo "=== opi-hw-setup install started $(date '+%F %T')"

# ------------------------------------------------- packages and sources ---
step "Installing helper packages (patchelf, vulkan-tools, clinfo)"
apt_install patchelf vulkan-tools clinfo

step "Getting the vendor packages"
BUILD_USER=${SUDO_USER:-root}
sudo -u "$BUILD_USER" bash "$HERE/fetch.sh"

if [ ! -f "$F/pvrsrvkm.ko" ] || [ "$(/sbin/modinfo -F vermagic "$F/pvrsrvkm.ko" 2>/dev/null | awk '{print $1}')" != "$KVER" ]; then
    step "Building the GPU kernel driver for $KVER (about 2 minutes)"
    apt_install git build-essential bison flex bc libssl-dev curl python3
    sudo -u "$BUILD_USER" bash "$HERE/build-pvrsrvkm.sh"
fi
[ "$(/sbin/modinfo -F vermagic "$F/pvrsrvkm.ko" | awk '{print $1}')" = "$KVER" ] || die "files/pvrsrvkm.ko does not match kernel $KVER"

# ------------------------------------------------------------ GPU driver ---
step "Installing the PowerVR GPU kernel driver (pvrsrvkm) for $KVER"
install -D -m 644 "$F/pvrsrvkm.ko" "/lib/modules/$KVER/extra/pvrsrvkm.ko"
depmod -a "$KVER"
# Only the crash-guarded opi-gpu service may load it (no automatic udev load).
cat > /etc/modprobe.d/opi-gpu-guard.conf <<'EOF'
# Added by opi-hw-setup: pvrsrvkm is loaded by opi-gpu.service (crash guard),
# not automatically by udev. Never unload it on a running system (it hangs).
blacklist pvrsrvkm
EOF

# --------------------------------------------------------- GPU userspace ---
step "Installing the PowerVR userspace (EGL / GLES / Vulkan / OpenCL / Xorg glamor)"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
dpkg-deb -x "$F/xserver-xorg-img-bxm_1.21.1-2_arm64.deb" "$STAGE"

# The vendor EGL/GLES are built on Mesa 24.0 and need their own libglapi.
# Debian's Mesa 22.3 (desktop OpenGL / GLX) crashes with it, so the vendor
# copy goes to a private directory that only the vendor libraries look in.
# libgbm dlopen()s libglapi.so.0 itself; without the rpath it gets Debian's
# copy and Xorg's glamor crashes at startup.
mkdir -p "$STAGE$PVRLIB"
mv "$STAGE"/usr/local/lib/libglapi.so* "$STAGE$PVRLIB/"
for f in "$STAGE"/usr/local/lib/libEGL.so.1.0.0 "$STAGE"/usr/local/lib/libGLESv2.so.2.0.0 \
         "$STAGE"/usr/local/lib/libGLESv1_CM.so.1.1.0 "$STAGE"/usr/local/lib/libgbm.so.1.0.0 \
         "$STAGE"/usr/local/lib/dri/*_dri.so; do
    patchelf --set-rpath "$PVRLIB:/usr/local/lib" "$f"
done

: > "$MAN.new"
inst() {  # inst SRC DEST  - copy (keeping symlinks), back up anything foreign
    local src=$1 dest=$2
    if { [ -e "$dest" ] || [ -L "$dest" ]; } && ! grep -qxF "$dest" "$MAN" 2>/dev/null; then
        mkdir -p "$STATE/backup$(dirname "$dest")"
        cp -a "$dest" "$STATE/backup$dest"
        echo "  backed up existing $dest"
    fi
    mkdir -p "$(dirname "$dest")"
    cp -a --remove-destination "$src" "$dest"
    echo "$dest" >> "$MAN.new"
}
for f in "$STAGE"/lib/firmware/rgx.*; do inst "$f" "/lib/firmware/$(basename "$f")"; done
for f in "$STAGE"/usr/lib/lib*.so*; do
    case "$(basename "$f")" in libxcvt*) continue ;; esac   # Debian's libxcvt0 is used
    inst "$f" "/usr/lib/$(basename "$f")"
done
for f in "$STAGE"/usr/local/lib/lib*.so*; do inst "$f" "/usr/local/lib/$(basename "$f")"; done
for f in "$STAGE$PVRLIB"/*; do inst "$f" "$PVRLIB/$(basename "$f")"; done
for f in "$STAGE"/usr/local/lib/dri/*; do inst "$f" "/usr/local/lib/dri/$(basename "$f")"; done
inst "$STAGE/usr/lib/xorg/modules/drivers/modesetting_drv.so" /usr/local/lib/xorg/modules-pvr/drivers/modesetting_drv.so
inst "$STAGE/usr/lib/xorg/modules/libglamoregl.so"            /usr/local/lib/xorg/modules-pvr/libglamoregl.so
# remove files an earlier version of this kit installed but this one does not
if [ -f "$MAN" ]; then
    for old in $(grep -vxF -f "$MAN.new" "$MAN" || true); do
        rm -f -- "$old"
        echo "  removed obsolete $old"
    done
fi
mv "$MAN.new" "$MAN"
echo "  $(wc -l < "$MAN") files installed (list: $MAN)"

install -D -m 644 "$F/img_icd.json" /etc/vulkan/icd.d/img_icd.json
install -D -m 644 "$F/pvr.icd"      /etc/OpenCL/vendors/pvr.icd
install -m 644 "$F/xorg-gpu.conf" "$F/xorg-safe.conf" "$SHARE/"
mkdir -p /etc/X11/xorg.conf.d
ldconfig

# GTK4's GL renderer misbehaves on the vendor EGL; Orange Pi sets the same.
if ! grep -q '^GSK_RENDERER=' /etc/environment; then
    printf '# added by opi-hw-setup\nGSK_RENDERER=cairo\n' >> /etc/environment
fi
# Chromium: render through the GPU (ANGLE on Vulkan).
if [ -d /etc/chromium.d ]; then
    install -m 644 "$F/chromium-gpu" /etc/chromium.d/90-opi-gpu
fi

# Desktop OpenGL (GLX) apps: gpu-gl launcher, plus wrappers for GPU_GL_APPS.
install -m 755 "$F/gpu-gl" /usr/local/bin/gpu-gl
for app in $GPU_GL_APPS; do
    if [ "$app" = 0ad ] && [ -x /usr/games/0ad ]; then
        install -m 755 "$F/0ad-wrapper" /usr/local/bin/0ad
        echo "  0ad will start on the GPU (zink)"
    fi
done

# ------------------------------------------------------- guard services ---
step "Installing the crash-guarded GPU boot service"
rm -f /usr/local/sbin/opi-gpu                      # location used by older versions
install -m 755 "$HERE/sbin/opi-gpu" /usr/local/bin/opi-gpu
install -m 644 "$HERE"/systemd/opi-gpu.service "$HERE"/systemd/opi-gpu-healthy.service \
               "$HERE"/systemd/opi-gpu-healthy.timer "$HERE"/systemd/opi-gpu-xcheck.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable opi-gpu.service opi-gpu-healthy.timer opi-gpu-xcheck.service

# ---------------------------------------------------------- video decode ---
step "Installing the Allwinner hardware video decoder (libcedarc + gst-omx)"
if dpkg -i "$F/libcedarc-dev_2.0.0_arm64.deb" \
           "$F/gstreamer1.0-omx-allwinner_1.18.3-1.2_arm64.deb" \
           "$F/gstreamer1.0-omx-allwinner-config_1.18.3-1.2_arm64.deb" \
           "$F/gst-omx-listcomponents_1.18.3-1_arm64.deb"; then
    [ -f /etc/cedarc.conf ] && sed -i 's/enable_scaledown_while_4k = 1/enable_scaledown_while_4k = 0/' /etc/cedarc.conf
    install -m 644 "$F/99-opi-media.rules" /etc/udev/rules.d/99-opi-media.rules
    udevadm control --reload-rules || true
    udevadm trigger --name-match=cedar_dev_ve2 2>/dev/null || true
    ldconfig
else
    echo "WARNING: video decoder packages failed to install; continuing with the rest"
fi

# ------------------------------------------------------------------- CPU ---
step "Setting the CPU frequency governor to schedutil"
if [ -f /etc/default/cpufrequtils ]; then
    [ -f "$STATE/cpufrequtils.orig" ] || cp -a /etc/default/cpufrequtils "$STATE/cpufrequtils.orig"
    if grep -q '^GOVERNOR=' /etc/default/cpufrequtils; then
        sed -i 's/^GOVERNOR=.*/GOVERNOR=schedutil/' /etc/default/cpufrequtils
    else
        echo 'GOVERNOR=schedutil' >> /etc/default/cpufrequtils
    fi
fi
for p in /sys/devices/system/cpu/cpufreq/policy*; do
    if grep -qw schedutil "$p/scaling_available_governors"; then echo schedutil > "$p/scaling_governor"; fi
done
grep -H . /sys/devices/system/cpu/cpufreq/policy*/scaling_governor

# ------------------------------------------------------------------- fan ---
step "Installing fan control (settings: files/opi-fan.default -> /etc/default/opi-fan)"
install -m 755 "$HERE/sbin/opi-fan" /usr/local/sbin/opi-fan
install -m 644 "$F/opi-fan.default" /etc/default/opi-fan
install -m 644 "$HERE/systemd/opi-fan.service" /etc/systemd/system/opi-fan.service
systemctl daemon-reload
systemctl enable opi-fan.service
systemctl restart opi-fan.service

# --------------------------------------------------------- live GPU test ---
step "Loading the GPU driver now (crash guard armed) and testing it"
rm -f "$STATE/gpu-disabled"
/usr/local/bin/opi-gpu boot
sleep 3
echo "-- kernel log:"
dmesg | grep -iE 'pvr|rgx|bvnc|sunxi_parse_dts|clk_rate|opp' | tail -15 || true
echo "-- /dev/dri:"; ls -l /dev/dri
GPU_OK=1
[ -d /sys/module/pvrsrvkm ] && [ -e /dev/dri/renderD128 ] || GPU_OK=0
echo "-- Vulkan:"; timeout 60 vulkaninfo --summary 2>/dev/null | grep -E 'apiVersion|deviceName|driverName' || echo "vulkaninfo found no device"
echo "-- OpenCL:"; timeout 60 clinfo -l 2>/dev/null || echo "clinfo found no platform"
# It loaded without freezing the board: disarm the guard for this boot.
/usr/local/bin/opi-gpu healthy

echo
if [ "$GPU_OK" = 1 ]; then
    echo "=== DONE. The GPU driver is working. REBOOT NOW so the desktop starts on the GPU:"
    echo "        sudo reboot"
else
    echo "=== Installed, but the GPU driver did not come up - see the kernel log above."
    echo "    The desktop will stay on software rendering. Log: $LOG"
fi
echo
echo "If the board ever freezes after a reboot, just unplug and replug the power:"
echo "the next boot automatically falls back to software rendering."
echo "Check status any time with:  opi-gpu status"
echo "=== opi-hw-setup install finished $(date '+%F %T')"
