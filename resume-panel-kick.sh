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

# Keyboard backlight: the T2 re-enumerates the keyboard on resume and the LED
# comes back at 0. Save the level when suspend starts; restore it afterwards via
# logind (no root), retrying while the LED device reappears.
KBD=:white:kbd_backlight
KBD_SAVE="${XDG_RUNTIME_DIR:-/tmp}/kbd-backlight.level"
kbd_save() { cat "/sys/class/leds/$KBD/brightness" > "$KBD_SAVE" 2>/dev/null || true; }
kbd_restore() {
  [ -r "$KBD_SAVE" ] || return 0
  lvl=$(cat "$KBD_SAVE"); [ "${lvl:-0}" -gt 0 ] 2>/dev/null || return 0
  # The user service isn't inside a login session, so resolve the graphical one.
  sid=$(loginctl show-user "$(id -un)" -p Display --value 2>/dev/null)
  spath=$(busctl call org.freedesktop.login1 /org/freedesktop/login1 \
    org.freedesktop.login1.Manager GetSession s "$sid" 2>/dev/null | awk '{print $2}' | tr -d '"')
  [ -n "$spath" ] || { echo "keyboard backlight: no graphical session" >&2; return 0; }
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    if [ -e "/sys/class/leds/$KBD/brightness" ] &&
       busctl call org.freedesktop.login1 "$spath" \
         org.freedesktop.login1.Session SetBrightness ssu leds "$KBD" "$lvl" 2>/dev/null &&
       [ "$(cat "/sys/class/leds/$KBD/brightness")" = "$lvl" ]; then
      echo "keyboard backlight restored ($lvl)"; return 0
    fi
    sleep 1
  done
  echo "keyboard backlight restore failed (wanted $lvl)" >&2
}

# Audible feedback that suspend is really starting (and that we're back).
# A logind delay inhibitor makes logind wait (max InhibitDelayMaxSec, 5s) until
# the chime has played; it is released right after, then re-armed on resume.
SND=/usr/share/sounds/freedesktop/stereo
chime() { [ -r "$SND/$1.oga" ] && timeout 3 pw-play "$SND/$1.oga" 2>&1; }
# pw-play returns once the samples are queued; the DSP filter-chain and the
# hardware still hold ~0.5-1s of audio. Wait for it to drain before letting
# logind proceed, or the chime gets cut off by the suspend itself.
CHIME_DRAIN=${CHIME_DRAIN:-1.2}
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
      *PrepareForSleep*true*)
        kbd_save
        if chime service-logout; then sleep "$CHIME_DRAIN"; echo "suspending (chime played)"
        else echo "suspending (chime FAILED rc=$?)" >&2; fi
        release ;;
      # Resume chime is delayed: right at resume t2bce_audio is still finishing
      # its deferred resume and wireplumber is re-scanning, so an immediate
      # chime plays into nothing (after the kick, ~6s, was reliable).
      *PrepareForSleep*false*) arm
        { sleep "${RESUME_CHIME_DELAY:-2}"; chime service-login && echo "resumed (chime played)"; } &
        kick & kbd_restore & ;;
    esac
  done
}
