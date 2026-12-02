#!/bin/bash
# Download the Allwinner/Imagination GPU + video userspace packages from
# Orange Pi's public repository at a pinned commit and verify their checksums.
# These are proprietary vendor binaries, so this repo downloads them instead
# of redistributing them.
#
#   bash fetch.sh            -> files/*.deb
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMMIT=dbb47d7342b5e802bd96108c95dfdcdc4ea249c0   # orangepi-xunlong/rk-rootfs-build, branch sun60iw2_packages
BASE="https://raw.githubusercontent.com/orangepi-xunlong/rk-rootfs-build/$COMMIT"
FILES="
xserver_trixie/xserver-xorg-img-bxm_1.21.1-2_arm64.deb
libcedarc/libcedarc-dev_2.0.0_arm64.deb
gst-omx-generic1.0/gstreamer1.0-omx-allwinner_1.18.3-1.2_arm64.deb
gst-omx-generic1.0/gstreamer1.0-omx-allwinner-config_1.18.3-1.2_arm64.deb
gst-omx-generic1.0/gst-omx-listcomponents_1.18.3-1_arm64.deb
"

mkdir -p "$HERE/files"
cd "$HERE/files"
for f in $FILES; do
    name=$(basename "$f")
    if [ -f "$name" ] && grep " $name\$" SHA256SUMS | sha256sum --quiet -c - 2>/dev/null; then
        echo "ok (cached)  $name"
        continue
    fi
    echo "downloading  $name"
    curl -fL --retry 3 -s -o "$name.part" "$BASE/$f"
    mv "$name.part" "$name"
done
sha256sum -c SHA256SUMS
