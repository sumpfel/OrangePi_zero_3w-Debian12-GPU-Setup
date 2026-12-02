#!/bin/bash
# Quick report on whether the Orange Pi Zero 3W hardware is being used.
# Run as your normal user from the desktop (or with DISPLAY=:0 over SSH):
#   bash check.sh            report
#   bash check.sh --bench    report + short glmark2 GPU benchmark
export DISPLAY=${DISPLAY:-:0}

hdr() { echo; echo "== $*"; }

hdr "GPU driver / desktop"
if command -v opi-gpu >/dev/null; then opi-gpu status
elif [ -x /usr/local/sbin/opi-gpu ]; then /usr/local/sbin/opi-gpu status
else echo "opi-gpu not installed"; fi
ls /dev/dri 2>/dev/null | tr '\n' ' '; echo

hdr "OpenGL ES (EGL) - apps using GLES/EGL"
es2_info 2>/dev/null | grep -E 'GL_RENDERER|GL_VERSION' || echo "es2_info failed"

hdr "Desktop OpenGL (GLX)"
echo "default (CPU, OpenGL 4.5):"
glxinfo -B 2>/dev/null | grep -E 'OpenGL renderer' || echo "  glxinfo failed"
echo "with gpu-gl (GPU via zink, OpenGL 2.1):"
gpu-gl glxinfo -B 2>/dev/null | grep -E 'OpenGL renderer' || echo "  gpu-gl glxinfo failed"

hdr "Vulkan"
vulkaninfo --summary 2>/dev/null | grep -E 'apiVersion|deviceName|driverName' || echo "no Vulkan device (vulkan-tools missing?)"

hdr "OpenCL"
clinfo -l 2>/dev/null || echo "no OpenCL platform (clinfo missing?)"

hdr "Hardware video decode (GStreamer OMX)"
gst-inspect-1.0 2>/dev/null | grep -iE 'omx' || echo "no OMX decoders registered"

hdr "CPU"
for p in /sys/devices/system/cpu/cpufreq/policy*; do
    echo "$(basename "$p"): cpus $(cat "$p/related_cpus")  governor $(cat "$p/scaling_governor")  now $(( $(cat "$p/scaling_cur_freq") / 1000 )) MHz  max $(( $(cat "$p/scaling_max_freq") / 1000 )) MHz"
done

hdr "Temperatures / fan"
for z in /sys/class/thermal/thermal_zone*; do printf '%-18s %3d C\n' "$(cat "$z/type")" $(( $(cat "$z/temp") / 1000 )); done
for h in /sys/class/hwmon/hwmon*; do [ "$(cat "$h/name" 2>/dev/null)" = pwmfan ] && echo "fan pwm: $(cat "$h/pwm1")/255  (service: $(systemctl is-active opi-fan 2>/dev/null))"; done

hdr "NPU"
[ -e /dev/vipcore ] && echo "vipcore NPU device present; $(cat /sys/class/devfreq/3600000.npu/cur_freq 2>/dev/null | awk '{print $1/1000000 " MHz"}')" || echo "no NPU device"

if [ "${1:-}" = "--bench" ]; then
    hdr "glmark2-es2 (off-screen, 1280x720, short)"
    glmark2-es2 --off-screen -s 1280x720 -b build:use-vbo=true -b texture:texture-filter=linear \
        -b shading:shading=phong -b refract -b jellyfish 2>&1 | grep -E 'GL_RENDERER|FPS|Score'
fi
