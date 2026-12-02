#!/bin/bash
# Build the PowerVR BXM-4-64 GPU kernel module (pvrsrvkm.ko) for the running
# Orange Pi sun60iw2 (Allwinner A733) kernel, from Orange Pi's own kernel
# source. Run as a normal user on the board (takes about 2 minutes):
#
#   bash build-pvrsrvkm.sh                 -> files/pvrsrvkm.ko
#
# Optional environment:
#   KERNEL_COMMIT=<sha>  linux-orangepi commit to take the driver from.
#                        Default: the branch head at the time the running
#                        kernel was built (read from /proc/version).
#   HEADERS_DEB=<path>   kernel headers .deb. Default: /usr/src/linux-headers-$KVER
#                        if installed, else /opt/linux-headers-*.deb (shipped
#                        with Orange Pi images).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KVER=$(uname -r)
WORK="$HERE/build"
REPO=https://github.com/orangepi-xunlong/linux-orangepi.git
API=https://api.github.com/repos/orangepi-xunlong/linux-orangepi
BRANCH="orange-pi-$(echo "$KVER" | cut -d. -f1-2)-sun60iw2"
DDK_EXPECTED=6603887          # must match the userspace in xserver-xorg-img-bxm

die() { echo "ERROR: $*" >&2; exit 1; }
step() { echo; echo "==> $*"; }
trap 'echo "ERROR: build-pvrsrvkm.sh failed at line $LINENO" >&2' ERR

[ "$(id -u)" = 0 ] && echo "note: building as root is fine, but a normal user is preferred"
case "$KVER" in *sun60iw2*) ;; *) die "running kernel $KVER is not an Orange Pi sun60iw2 kernel" ;; esac
for t in git make gcc bison flex bc python3 curl dpkg-deb strip; do
    command -v "$t" >/dev/null || die "missing tool '$t' (sudo apt install git build-essential bison flex bc libssl-dev curl python3)"
done
mkdir -p "$WORK" "$HERE/files"

# ------------------------------------------------------------- headers ----
step "Preparing kernel headers for $KVER"
HDR="$WORK/headers/usr/src/linux-headers-$KVER"
rm -rf "$WORK/headers"
mkdir -p "$WORK/headers/usr/src"
if [ -z "${HEADERS_DEB:-}" ] && [ -f "/usr/src/linux-headers-$KVER/Module.symvers" ]; then
    echo "using installed /usr/src/linux-headers-$KVER"
    cp -a "/usr/src/linux-headers-$KVER" "$HDR"
else
    if [ -z "${HEADERS_DEB:-}" ]; then
        for d in /opt/linux-headers-*.deb; do
            [ -f "$d" ] || continue
            src=$(dpkg-deb -f "$d" Source 2>/dev/null || true)
            [ "$src" = "linux-$KVER" ] && HEADERS_DEB=$d && break
        done
    fi
    [ -n "${HEADERS_DEB:-}" ] || die "no kernel headers for $KVER found (install linux-headers or set HEADERS_DEB=)"
    echo "using $HEADERS_DEB"
    dpkg-deb -x "$HEADERS_DEB" "$WORK/headers"
fi
[ -f "$HDR/.config" ] && [ -f "$HDR/Module.symvers" ] || die "headers in $HDR are incomplete"
(
    cd "$HDR"
    # same steps as the Orange Pi headers package postinst: rebuild host tools natively
    rm -rf scripts/kconfig/conf scripts/basic/fixdep scripts/mod/mk_elfconfig
    find . -name '*.o' -delete
    make olddefconfig >/dev/null
    make -j"$(nproc)" -s scripts >/dev/null
    make -j"$(nproc)" -s M=scripts/mod/ >/dev/null
)

# ---------------------------------------------------------- driver source ---
if [ -z "${KERNEL_COMMIT:-}" ]; then
    BUILD_DATE=$(sed -E 's/.* ((Mon|Tue|Wed|Thu|Fri|Sat|Sun) .*)$/\1/' /proc/version)
    UNTIL=$(date -u -d "$BUILD_DATE" +%Y-%m-%dT%H:%M:%SZ) || die "cannot parse kernel build date '$BUILD_DATE'; set KERNEL_COMMIT="
    step "Finding the $BRANCH commit the running kernel was built from (before $UNTIL)"
    KERNEL_COMMIT=$(curl -fsSL "$API/commits?sha=$BRANCH&until=$UNTIL&per_page=1" \
        | python3 -I -c 'import json,sys; print(json.load(sys.stdin)[0]["sha"])') \
        || die "GitHub API lookup failed; set KERNEL_COMMIT= by hand"
fi
echo "kernel source: $REPO @ $KERNEL_COMMIT"

step "Fetching bsp/modules/gpu and bsp/include (sparse, ~30 MB)"
SRC="$WORK/linux-orangepi"
rm -rf "$SRC"
git init -q "$SRC"
git -C "$SRC" remote add origin "$REPO"
git -C "$SRC" config core.sparseCheckout true
git -C "$SRC" sparse-checkout set --no-cone /bsp/modules/gpu/Makefile /bsp/modules/gpu/Kconfig /bsp/modules/gpu/img-bxm/ /bsp/include/
git -C "$SRC" fetch -q --depth 1 --filter=blob:none origin "$KERNEL_COMMIT"
git -C "$SRC" checkout -q FETCH_HEAD

G="$SRC/bsp/modules/gpu"
RK="$G/img-bxm/linux/rogue_km"
DDK=$(sed -nE 's/^#define PVRVERSION_BUILD +([0-9]+).*/\1/p' "$RK/include/pvrversion.h")
echo "driver DDK build: $DDK"
[ "$DDK" = "$DDK_EXPECTED" ] || echo "WARNING: DDK $DDK does not match the userspace ($DDK_EXPECTED); the GPU may not work"

# The headers package lacks Allwinner's private headers (sunxi-sid.h etc.)
cp -a "$SRC/bsp/include" "$HDR/bsp/"

# ------------------------------------------------------------------ build ---
step "Building pvrsrvkm"
rm -rf "$RK/binary_sunxi_linux_nulldrmws_release"      # stale vendor build output
make -C "$G" -j"$(nproc)" \
    LICHEE_TOOLCHAIN_PATH=/usr/bin LICHEE_CROSS_COMPILER= LICHEE_PLATFORM=linux \
    LICHEE_KERN_DIR="$HDR" ARCH=arm64 CROSS_COMPILE= > "$WORK/build.log" 2>&1 \
    || { tail -30 "$WORK/build.log"; die "build failed, full log: $WORK/build.log"; }
KO="$RK/binary_sunxi_linux_nulldrmws_release/target_aarch64/kbuild/pvrsrvkm.ko"
[ -f "$KO" ] || die "build finished but $KO is missing"
grep -q '^#define SUPPORT_LINUX_DVFS' "$RK/binary_sunxi_linux_nulldrmws_release/config_kernel.h" \
    || echo "WARNING: built without DVFS - the GPU will be stuck at 600 MHz"
strip --strip-debug -o "$HERE/files/pvrsrvkm.ko" "$KO"

VM=$(/sbin/modinfo -F vermagic "$HERE/files/pvrsrvkm.ko" | awk '{print $1}')
[ "$VM" = "$KVER" ] || die "vermagic $VM does not match running kernel $KVER"
echo "$KERNEL_COMMIT" > "$HERE/files/pvrsrvkm.source"
echo
echo "OK: files/pvrsrvkm.ko built for $KVER (DDK $DDK, linux-orangepi $KERNEL_COMMIT)"
