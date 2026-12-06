#!/bin/bash
# jjo-powersave-mpro16.sh  —  MacBookPro16,1 (T2, Intel Core i9-9880H / UHD 630 + AMD Navi14)
# Usage: $0 on|off
#   on  -> max battery (powersave governor, EPP=power, wlan psm on, hda power_save, stop bt)
#   off -> max performance / revert everything to defaults
#
# Differences vs the T14s script (jjo-powersave-t14s.sh):
#   * CPU is intel_pstate (active): only `performance` and `powersave` governors
#     exist, so battery mode leans on EPP (energy_performance_preference=power).
#   * GPU/power split: iGPU is i915 (/dev/dri/card2). The AMD Navi14 dGPU
#     (0000:03:00.0) is NOT managed here — its suspend behaviour lives in
#     /usr/lib/systemd/system-sleep/dgpu-sleep and the `dgpu on|off|status`
#     helper. Leaving it bound to amdgpu already idles it low (~22W vs ~40W).
#   * Audio: snd_hda_intel only drives the HDMI/DP codecs; the built-in speakers
#     run through t2bce_audio, which has no userspace power_save knob, so the
#     snd_hda_intel knob below is effectively HDMI-only here (harmless).
#   * WiFi is brcmfmac (wlan0); `iw dev set power_save` still applies.
#   * Bluetooth toggled via systemctl service, never modprobe -r.
#
#   !! TLP is enabled AND active on this machine. This script is a MANUAL
#      OVERRIDE: TLP may revert these knobs on the next AC plug/unplug or udev
#      event. For a persistent change, edit /etc/tlp.d/ instead. A warning is
#      printed at runtime when tlp is active.
set -euo pipefail

[ "$#" -ne 1 ] && { echo "usage: $0 on|off" >&2; exit 2; }
[ "$(id -u)" -ne 0 ] && { echo "needs root" >&2; exit 1; }

MODE="$1"
case "$MODE" in
  on|off) ;;
  *) echo "usage: $0 on|off (got '$MODE')" >&2; exit 2 ;;
esac

# ---- helpers: write only if the knob exists; never let a missing path abort ----
w() { # w <value> <path...>   (only if path exists)
  local v="$1"; shift
  local p
  for p in "$@"; do
    [ -w "$p" ] && { echo "$v" > "$p" 2>/dev/null || true; } \
      || echo "warn: $p not writable, skipped" >&2
  done
}

gov_apply() { # governor + EPP for every online CPU
  local val="$1" ep="$2"
  local c
  for c in /sys/devices/system/cpu/cpu*/cpufreq; do
    [ -w "$c/scaling_governor" ] && w "$val" "$c/scaling_governor"
    [ -w "$c/energy_performance_preference" ] && w "$ep" "$c/energy_performance_preference"
  done
}

wlan_dev() { # find the first wifi interface, robust to wlan0/wlan1/wlan2 churn
  iw dev 2>/dev/null | awk '/^[[:space:]]+Interface/{print $2; exit}'
}

# ---- mode-specific parameters ----
if [ "$MODE" = on ]; then
  GOV=powersave;   EPP=power
  LAPTOP=5;         WRITEBACK=1500;  NMI=0
  HDA_SAVE=1;       HDA_CTRL=Y
  PWR=auto          # pci/usb auto-suspend
  WLAN_PSM=on
  BT_ACT=stop
else
  GOV=performance;  EPP=performance
  LAPTOP=0;         WRITEBACK=500;   NMI=1
  HDA_SAVE=0;       HDA_CTRL=N
  PWR=on            # full performance (disable autosuspend)
  WLAN_PSM=off
  BT_ACT=start
fi

echo "== [$MODE] jjo-powersave-mpro16 =="
echo "  cpu governor=$GOV epp=$EPP  laptop_mode=$LAPTOP  writeback=$WRITEBACK"

# --- TLP coexistence warning ---
if systemctl is-active --quiet tlp 2>/dev/null; then
  echo "warn: tlp is active; it may revert these knobs on AC/udev events." >&2
  echo "      for a persistent change, edit /etc/tlp.d/ instead." >&2
fi

# --- vm / kernel ---
sysctl -q -w vm.laptop_mode="$LAPTOP"
sysctl -q -w vm.dirty_writeback_centisecs="$WRITEBACK"
w "$NMI" /proc/sys/kernel/nmi_watchdog

# --- cpu governor + EPP ---
gov_apply "$GOV" "$EPP"

# --- audio: snd_hda_intel power save (HDMI/DP codecs; speakers are t2bce_audio) ---
w "$HDA_SAVE" /sys/module/snd_hda_intel/parameters/power_save
w "$HDA_CTRL" /sys/module/snd_hda_intel/parameters/power_save_controller

# --- wifi: explicit power save /\ off ---
WL="$(wlan_dev)"
if [ -n "$WL" ] && [ -d "/sys/class/net/$WL" ]; then
  iw dev "$WL" set power_save "$WLAN_PSM" 2>/dev/null \
    && echo "  wlan: $WL power_save $WLAN_PSM" \
    || echo "warn: could not set wlan power_save on $WL" >&2
else
  echo "warn: no wifi interface found" >&2
fi

# --- pci + usb runtime power control ---
# NB: this touches every device incl. the T2 USB bus (keyboard/trackpad on
# t2bce_vhci). 'auto' matches TLP's USB_AUTOSUSPEND=1 default here and has been
# stable; the `w` helper silently skips knobs that are not writable.
for p in /sys/bus/{pci,usb}/devices/*/power/control; do
  w "$PWR" "$p"
done

# --- bluetooth service ---
systemctl "$BT_ACT" bluetooth 2>/dev/null && echo "  bluetooth: $BT_ACT" \
  || echo "warn: bluetooth not $BT_ACT (may be unmasked/uninstalled)" >&2

echo "== done ($MODE) =="
