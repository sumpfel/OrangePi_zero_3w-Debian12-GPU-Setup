# opi-hw-setup: GPU acceleration for the Orange Pi Zero 3W on Debian 12

The official Orange Pi **Debian 12 (bookworm)** image for the **Orange Pi Zero 3W**
(Allwinner A733) does not use the GPU. Everything on screen is drawn by the CPU
(`llvmpipe`). This kit installs the missing PowerVR GPU driver and the other
hardware support with one command, and it can be fully removed again.

| | Before | After |
|---|---|---|
| Desktop (Xorg) | CPU (llvmpipe) | **GPU** (glamor on PowerVR BXM-4-64) |
| OpenGL ES (EGL) apps | CPU, glmark2-es2 score **125** | **GPU**, OpenGL ES 3.2, score **347** |
| Desktop OpenGL (GLX) apps | CPU, glmark2 score 117 | CPU by default. With `gpu-gl`: **GPU** via zink (OpenGL 2.1), score **234** |
| Vulkan | none | **Vulkan 1.3**, PowerVR B-Series BXM-4-64 MC1 |
| OpenCL | none | **OpenCL 3.0** |
| Chromium | CPU | GPU (ANGLE on Vulkan) |
| Hardware video decode | none | H.264, H.265, VP8, VP9, MPEG-1/2/4, MJPEG, AVS (GStreamer `omx*`) |
| CPU governor | `ondemand` | `schedutil` (the kernel default, better for big.LITTLE) |
| Fan header | not controllable (device tree bug, pin held by Orange Pi's boot script) | works (always on by default, adjustable) |

glmark2 figures: off-screen, 1280×720, benchmarks `build`, `texture`,
`shading:phong`, `refract` and `jellyfish`. Run `bash check.sh --bench` to measure
your own board.

## Tested on

- Orange Pi Zero 3W, 12 GB RAM
- Orange Pi image `Orange Pi 1.0.0 Bookworm` (XFCE desktop), kernel
  `6.6.98-sun60iw2 #1.0.0 SMP PREEMPT Tue Apr 7 04:26:52 UTC 2026`

Other sun60iw2 kernels should work: `install.sh` builds the GPU driver for the
running kernel, and rebuilds it when the kernel changes. Other A733 boards (Orange Pi 4 Pro,
Radxa Cubie A7A/A7Z) use the same SoC, but `install.sh` refuses to run on
anything other than an Orange Pi Zero 3W bookworm image, because nothing else
has been tested.

## Install

```sh
git clone https://github.com/sumpfel/OrangePi_zero_3w-Debian12-GPU-Setup.git opi-hw-setup
cd opi-hw-setup
sudo bash install.sh
sudo reboot
```

Update later with `git pull && sudo bash install.sh`, then reboot.

`install.sh` downloads the vendor packages from Orange Pi's repository and
builds the GPU driver (about 2 minutes, skipped if already built). It loads the driver
straight away and tests Vulkan and OpenCL. It is safe to run again.

After the reboot:

```sh
opi-gpu status          # GPU driver, desktop acceleration, clock, temperature
bash check.sh           # report on every part (add --bench for a GPU benchmark)
```

## Why the GPU wasn't used

Orange Pi's image builder ([`sun60iw2.conf`][sun60iw2-conf]) installs the GPU
stack (the `pvrsrvkm` kernel module, PowerVR userspace and patched Xorg) only
when building **bullseye, trixie or resolute** desktops. Bookworm is skipped, so
the bookworm image has no GPU driver at all. Orange Pi's packages also never
built a bookworm version of the userspace. The trixie build happens to be
binary compatible with bookworm (it needs glibc 2.30 at most, and bookworm has
2.36), which is what this kit uses.

## What it changes

| Part | Details | Files |
|---|---|---|
| GPU kernel driver | `pvrsrvkm` (Imagination DDK 24.2.6603887), built from Orange Pi's kernel source for the running kernel. DVFS 400 to 1008 MHz. | `/lib/modules/<kernel>/extra/pvrsrvkm.ko` |
| GPU userspace | Allwinner/Imagination EGL, OpenGL ES 3.2, Vulkan and OpenCL, plus Xorg `modesetting` and `glamor` modules and `rgx` firmware | listed in `/var/lib/opi-hw/gpu-files.manifest` |
| Library priority | `/etc/ld.so.conf.d/00-pvr-priority.conf` makes `/usr/local/lib` (the vendor EGL/GLES/GBM) take precedence. The vendor `libglapi` (Mesa 24.0) is kept private in `/usr/local/lib/pvr`, so Debian's Mesa 22.3 GLX keeps working. | |
| Xorg | `/etc/X11/xorg.conf.d/20-opi-gpu.conf` loads the vendor modules from their own module path. Debian's Xorg files are never overwritten. | |
| Crash guard | `opi-gpu.service` loads the driver before the desktop starts. If a boot with the GPU freezes within its first 3 minutes, or Xorg fails to start, the next boot falls back to software rendering on its own. | `/usr/local/bin/opi-gpu`, `opi-gpu*.service/.timer` |
| GLX apps on the GPU | `gpu-gl <app>` runs any desktop OpenGL app through Mesa zink on the PowerVR Vulkan driver. `0ad` gets a wrapper that does this automatically. | `/usr/local/bin/gpu-gl`, `/usr/local/bin/0ad` |
| Vulkan / OpenCL | ICD files | `/etc/vulkan/icd.d/img_icd.json`, `/etc/OpenCL/vendors/pvr.icd` |
| Chromium | `--use-angle=vulkan` and related flags (Orange Pi's own choice) | `/etc/chromium.d/90-opi-gpu` |
| GTK4 | `GSK_RENDERER=cairo` (Orange Pi's own choice for the vendor EGL) | `/etc/environment` |
| Video decode | `libcedarc` and `gstreamer1.0-omx-allwinner` | dpkg packages, `/etc/udev/rules.d/99-opi-media.rules` |
| CPU | `GOVERNOR=schedutil` | `/etc/default/cpufrequtils` (original kept in `/var/lib/opi-hw/`) |
| Fan | `opi-fan.service` (see below) | `/usr/local/sbin/opi-fan`, `/etc/default/opi-fan` |

## Everyday use

```sh
opi-gpu status              # is the GPU in use?
sudo opi-gpu disable        # software rendering from the next boot
sudo opi-gpu enable         # GPU again from the next boot (also after an automatic fallback)
gpu-gl <program>            # run a desktop-OpenGL (GLX) program on the GPU
```

**Which apps use the GPU?**

- **Automatically:** the desktop itself, OpenGL ES/EGL apps (e.g. `glmark2-es2`),
  Vulkan apps, OpenCL apps, Chromium (WebGL reports `ANGLE (Imagination
  Technologies, Vulkan 1.3.277 (PowerVR B-Series BXM-4-64 MC1))`) and 0 A.D.
- **Only with `gpu-gl`:** desktop OpenGL (GLX) apps. Imagination's Linux driver
  has no desktop OpenGL, so these use Mesa's zink, which gives OpenGL 2.1 only.
  Apps that need OpenGL 3.0 or newer refuse to start under zink. Run those
  without `gpu-gl` and they use the CPU renderer (OpenGL 4.5).

To make another GLX app always start on the GPU, copy `files/0ad-wrapper` to
`/usr/local/bin/<command>` and change the `exec` line.

## Fan

The Zero 3W fan header is a 2-pin header switched by a MOSFET. The stock device
tree ramps it through partial PWM levels (50/102/170 of 255) that such fans
can't start at. On top of that, Orange Pi's boot script
(`orangepi-hardware-optimization`) holds the fan pin PD5 high as a plain GPIO,
which blocks the PWM. `opi-fan.service` releases that pin and switches the fan
fully on or off based on the hottest CPU/GPU/NPU/DDR sensor. The kernel's
governor steps the fan down whenever the chip is below the fan-only 55 °C trip,
so the service moves that trip with the fan: below the temperature while the fan
is on, at 100 °C while it is off. CPU throttling at 90 °C and the 110 °C
shutdown are untouched.

The default keeps the fan on all the time (on at 30 °C, which the chip never
drops below). For on/off cooling, edit `files/opi-fan.default` (e.g.
`FAN_ON_TEMP=60000`, `FAN_OFF_TEMP=50000`) and run `sudo bash install.sh` again.

> Note: the device tree also has a `skin_zone` sensor (board surface, about
> 35 °C at idle) with a 50 °C *critical* trip, so the board powers off if that
> sensor reaches 50 °C. It is a separate sensor from the chip sensors (normally
> 45 to 65 °C) and is left as Orange Pi set it. Keeping the fan on helps keep it
> far from that limit.

## Known limits

- **Never unload the GPU driver** (`rmmod pvrsrvkm`) on a running system: the
  board hangs. Reboot instead.
- Community reports describe hard freezes with the vendor driver when a GPU
  compositor (e.g. KDE/zink) drives the display. The XFCE + glamor setup used
  here is Orange Pi's own configuration, and the crash guard covers the rest. If
  the board freezes, unplug and replug the power.
- No Wayland: the vendor EGL has no Wayland support.
- The GPU is not overclocked. Community overlays raise the GPU to 1104 MHz and
  the L3/DSU bus to 1027 MHz, beyond Orange Pi's settings. They are not included.

## Uninstall

```sh
sudo bash uninstall.sh
sudo reboot
```

This removes every file in the manifest, the services, wrappers, packages and
config changes, and restores the original CPU governor setting.

## Repository layout

```
install.sh            install / update (run with sudo)
uninstall.sh          remove everything (run with sudo)
check.sh              report on GPU, Vulkan, OpenCL, video, CPU, fan (--bench: benchmark)
fetch.sh              download the vendor packages from Orange Pi (pinned commit, sha256-checked)
build-pvrsrvkm.sh     build the GPU kernel driver for the running kernel
sbin/opi-gpu          GPU boot loader + crash guard + status/enable/disable
sbin/opi-fan          fan controller
systemd/              opi-gpu, opi-gpu-healthy (timer), opi-gpu-xcheck, opi-fan units
files/                configs, wrappers, SHA256SUMS of the vendor packages
```

`files/*.deb` (proprietary vendor binaries), `files/pvrsrvkm.ko` and `build/`
are not committed. `fetch.sh` and `build-pvrsrvkm.sh` recreate them.

## Sources

**Code and binaries this kit uses**

- GPU kernel driver source: Orange Pi kernel [`orangepi-xunlong/linux-orangepi`][linux-orangepi],
  branch `orange-pi-6.6-sun60iw2`, directory `bsp/modules/gpu/img-bxm`
  (Imagination `rogue_km`, DDK 24.2.6603887, dual MIT/GPLv2).
  `build-pvrsrvkm.sh` picks the commit the running kernel was built from. For
  the kernel above that is [`8a9be72`][kernel-commit], whose GPU driver is
  identical to [`c2be05d`][gpu-commit].
- Kernel headers: `/opt/linux-headers-current-sun60iw2_1.0.0_arm64.deb`, shipped
  in the Orange Pi image. Allwinner's private `bsp/include` headers, which that
  package lacks, come from the same kernel commit.
- GPU userspace, firmware and Xorg modules: `xserver-xorg-img-bxm_1.21.1-2_arm64.deb`
  (trixie build) from Orange Pi's [`rk-rootfs-build` branch `sun60iw2_packages`][opi-packages],
  pinned to commit [`dbb47d7`][opi-packages-commit].
- Video decode: `libcedarc-dev_2.0.0_arm64.deb` and `gstreamer1.0-omx-allwinner*`
  from the same Orange Pi branch and commit.
- Board-file conventions (`00-pvr-priority.conf`, `img_icd.json`, `pvr.icd`, the
  Chromium flags, `GSK_RENDERER=cairo`, `enable_scaledown_while_4k = 0`):
  Orange Pi's [`orangepi-build`][orangepi-build] (`external/packages/bsp/sun60iw2`,
  [`sun60iw2.conf`][sun60iw2-conf]).
- Desktop OpenGL on the GPU: Mesa zink from Debian 12's `libgl1-mesa-dri`.

**Community work this is based on**

- [Haidegger22/opi-zero3w-gpu-tuning][haidegger]: vendor stack on the Zero 3W,
  the GPU clock and DVFS analysis, Chromium ANGLE/Vulkan, "GPU or CPU" checks
- [davidhfrankelcodes/orangepizero3w-armbian-gpu-bring-up][david]: Radxa
  `img-bxm-dkms` route, Vulkan/OpenCL bring-up, missing runtime library notes
- [ayiejosh/a733-powervr-fex][ayiejosh] ([findings][ayiejosh-findings]): DRM-PRIME
  patch and the compositor-deadlock reports (the reason for the crash guard)
- [wuclark/orangepi-zero3w-setup][wuclark]: card0/card1 selection for Xorg, late
  module loading
- [ijiki16/build PR #1][ijiki16]: Armbian port of the Orange Pi GPU, desktop and
  video-decode stack (vendor Makefile fixes, stale output dir, depmod)
- [CheezeCS/apercel][apercel] and [CheezeCS/armbian-a733-gpu][cheeze]: open-source
  A733 GPU driver work, and the [Zero 3W fan analysis][cheeze-fan] used for `opi-fan`
- [cuihuir/radxa-a7z-debian12][cuihuir]: Debian 12 images for the Radxa A7Z
  (same SoC) with the vendor stack

## Licenses

- `pvrsrvkm.ko` is built from Imagination's dual MIT/GPLv2 source (links above).
- The PowerVR userspace, firmware, `libcedarc` and gst-omx binaries are
  proprietary Allwinner/Imagination files. This repository does not contain or
  redistribute them. `fetch.sh` downloads them from Orange Pi's public
  repository at install time.

[linux-orangepi]: https://github.com/orangepi-xunlong/linux-orangepi/tree/orange-pi-6.6-sun60iw2
[kernel-commit]: https://github.com/orangepi-xunlong/linux-orangepi/commit/8a9be72c9006a87f786736b3aa4e2dfd971c1429
[gpu-commit]: https://github.com/orangepi-xunlong/linux-orangepi/commit/c2be05d73c1d60768b41fe41e8795d08dd706e36
[opi-packages]: https://github.com/orangepi-xunlong/rk-rootfs-build/tree/sun60iw2_packages
[opi-packages-commit]: https://github.com/orangepi-xunlong/rk-rootfs-build/tree/dbb47d7342b5e802bd96108c95dfdcdc4ea249c0
[orangepi-build]: https://github.com/orangepi-xunlong/orangepi-build
[sun60iw2-conf]: https://github.com/orangepi-xunlong/orangepi-build/blob/next/external/config/sources/families/sun60iw2.conf
[haidegger]: https://github.com/Haidegger22/opi-zero3w-gpu-tuning
[david]: https://github.com/davidhfrankelcodes/orangepizero3w-armbian-gpu-bring-up
[ayiejosh]: https://github.com/ayiejosh/a733-powervr-fex
[ayiejosh-findings]: https://github.com/ayiejosh/a733-powervr-fex/blob/trixie/docs/FINDINGS.md
[wuclark]: https://github.com/wuclark/orangepi-zero3w-setup
[ijiki16]: https://github.com/ijiki16/build/pull/1
[apercel]: https://github.com/CheezeCS/apercel
[cheeze]: https://github.com/CheezeCS/armbian-a733-gpu
[cheeze-fan]: https://github.com/CheezeCS/armbian-a733-gpu/blob/main/docs/fan.md
[cuihuir]: https://github.com/cuihuir/radxa-a7z-debian12
