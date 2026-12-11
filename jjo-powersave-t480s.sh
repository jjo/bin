#!/bin/bash
# ThinkPad T480s (Intel): let power-profiles-daemon own CPU policy.
# Usage: sudo jjo-powersave-t480s.local on|off
#   on  -> power-saver profile, Wi-Fi power saving enabled
#   off -> balanced profile, Wi-Fi power saving disabled (not a state restore)
#
# Deliberately leaves Bluetooth, PCI/USB runtime PM, audio, VM settings,
# turbo, and battery charge thresholds untouched. It does not undo settings
# left behind by jjo-powersave-t14s.sh; reboot to clear its volatile tweaks.
# NetworkManager may reapply Wi-Fi policy when reconnecting.
set -euo pipefail

usage() {
  printf 'usage: %s on|off\n' "$0"
}

if [[ $# -ne 1 ]]; then
  usage >&2
  exit 2
fi

case "$1" in
on)
  profile=power-saver
  wifi_ps=on
  ;;
off)
  profile=balanced
  wifi_ps=off
  ;;
-h | --help)
  usage
  exit 0
  ;;
*)
  usage >&2
  exit 2
  ;;
esac

if ((EUID != 0)); then
  printf 'needs root: run with sudo\n' >&2
  exit 1
fi

if ! command -v powerprofilesctl >/dev/null 2>&1; then
  printf 'error: powerprofilesctl is required (power-profiles-daemon)\n' >&2
  exit 1
fi

# Do not silently fall back to direct CPU writes if the daemon is unavailable.
if ! powerprofilesctl set "$profile"; then
  printf 'error: could not select %s; check power-profiles-daemon\n' "$profile" >&2
  exit 1
fi
printf 'power profile: %s\n' "$profile"

if ! command -v iw >/dev/null 2>&1; then
  printf 'warn: iw unavailable; Wi-Fi power saving unchanged\n' >&2
elif ! wifi_devices="$(iw dev)"; then
  printf 'warn: could not enumerate Wi-Fi interfaces\n' >&2
else
  # Only station interfaces, not APs, monitors, or P2P devices.
  interfaces="$(awk '
    $1 == "Interface" { iface = $2 }
    $1 == "type" && $2 == "managed" && iface != "" { print iface; iface = "" }
  ' <<<"$wifi_devices")"
  if [[ -z "$interfaces" ]]; then
    printf 'warn: no managed Wi-Fi interfaces found\n' >&2
  else
    while IFS= read -r interface; do
      if iw dev "$interface" set power_save "$wifi_ps"; then
        printf 'Wi-Fi: %s power_save %s\n' "$interface" "$wifi_ps"
      else
        printf 'warn: could not set Wi-Fi power saving on %s\n' "$interface" >&2
      fi
    done <<<"$interfaces"
  fi
fi
