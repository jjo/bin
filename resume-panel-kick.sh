#!/bin/sh
# MacBookPro16,1 (T2, i915 + gmux): after S3 resume the eDP panel stays dark even
# though the compositor/i915 report it on. A DPMS off/on cycle brings it back.
# This waits for logind's PrepareForSleep(false), meaning resume, and does that cycle.
#   GNOME : mutter DisplayConfig PowerSaveMode (D-Bus)
#   COSMIC: wlr-output-power-management via `wlopm` (cosmic-comp supports it)
# Started by resume-panel-kick.service (GNOME) and ~/.config/autostart (COSMIC);
# a lock keeps one monitor per session. `resume-panel-kick.sh now` = kick once.
set -u

# Only on Linux running on a MacBook Pro: these dotfiles are shared with other
# machines (and macOS), where this workaround must stay inert.
[ "$(uname -s)" = Linux ] || exit 0
case "$(cat /sys/class/dmi/id/product_name 2>/dev/null)" in
  MacBookPro*) ;;
  *) exit 0 ;;
esac

have_mutter() {
  gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
    --method org.freedesktop.DBus.NameHasOwner org.gnome.Mutter.DisplayConfig 2>/dev/null |
    grep -q true
}
mutter_psm() {
  gdbus call --session --dest org.gnome.Mutter.DisplayConfig \
    --object-path /org/gnome/Mutter/DisplayConfig \
    --method org.freedesktop.DBus.Properties.Set \
    org.gnome.Mutter.DisplayConfig PowerSaveMode "<$1>" >/dev/null
}
kick() {
  sleep "${RESUME_KICK_DELAY:-2}"
  if have_mutter; then
    mutter_psm 3 && sleep 1 && mutter_psm 0 && echo "panel kicked after resume (mutter)"
  elif command -v wlopm >/dev/null && [ -n "${WAYLAND_DISPLAY:-}" ]; then
    wlopm --off '*' && sleep 1 && wlopm --on '*' && echo "panel kicked after resume (wlopm)"
  else
    echo "no backend: neither mutter nor wlopm+WAYLAND_DISPLAY available" >&2
  fi
  colortemp
}

# Re-apply drm-colortemp after resume: the DPMS cycle (and resume itself) can
# reset the gamma LUT. The helper does a quick VT round-trip so the daemon can
# set gamma while the compositor drops DRM master; sudoers allows it NOPASSWD.
colortemp() {
  for h in /usr/local/bin/drm-colortemp-apply /usr/bin/drm-colortemp-apply; do
    [ -x "$h" ] || continue
    sleep 1
    sudo -n "$h" auto && echo "drm-colortemp re-applied (auto)"
    return
  done
}

[ "${1:-}" = now ] && { RESUME_KICK_DELAY=0 kick; exit; }

exec 9>"${XDG_RUNTIME_DIR:-/tmp}/resume-panel-kick.lock"
flock -n 9 || { echo "already running"; exit 0; }

# Audible feedback that suspend is really starting (and that we're back).
# A logind delay inhibitor makes logind wait (max InhibitDelayMaxSec, 5s) until
# the chime has played; it is released right after, then re-armed on resume.
SND=/usr/share/sounds/freedesktop/stereo
chime() { [ -r "$SND/$1.oga" ] && timeout 3 pw-play "$SND/$1.oga" 2>/dev/null; }
arm() {
  systemd-inhibit --what=sleep --mode=delay --who=resume-panel-kick \
    --why="suspend chime" sleep infinity &
  INHIBIT_PID=$!
}
release() { [ -n "${INHIBIT_PID:-}" ] && kill "$INHIBIT_PID" 2>/dev/null; INHIBIT_PID=; }
trap release EXIT

gdbus monitor --system --dest org.freedesktop.login1 --object-path /org/freedesktop/login1 | {
  arm
  while read -r line; do
    case "$line" in
      *PrepareForSleep*true*)  chime device-removed; release; echo "suspending (chime played)" ;;
      *PrepareForSleep*false*) arm; chime device-added & kick & ;;
    esac
  done
}
