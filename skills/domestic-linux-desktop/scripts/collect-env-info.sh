#!/usr/bin/env bash
# Read-only environment forensics script for Chinese domestic Linux desktops (Kylin / UOS / openKylin).
# Usage: bash collect-env-info.sh [app_name]

set -u

APP_NAME="${1:-}"

section() {
  printf '\n=== %s ===\n' "$1"
}

section "OS & Kernel & Architecture"
if [ -r /etc/os-release ]; then
  head -n 10 /etc/os-release
else
  echo "/etc/os-release not readable"
fi
uname -a
ARCH="$(uname -m)"
echo "ARCH=$ARCH"
if command -v ldd >/dev/null 2>&1; then
  ldd --version 2>&1 | head -n 1
fi

if [ "$ARCH" = "loongarch64" ]; then
  section "LoongArch64 ABI Probe"
  ls -la /lib64/ld-linux-loongarch-lp64d.so.1 /lib64/ld.so.1 2>&1
  if command -v dpkg >/dev/null 2>&1; then
    echo "dpkg arch: $(dpkg --print-architecture 2>/dev/null || echo unknown)"
  fi
  echo "Hint: ld-linux-loongarch-lp64d.so.1 => New World (ABI 2.0); /lib64/ld.so.1 => often Old World (ABI 1.0)."
fi

section "Session & Display Environment"
printf 'USER=%s UID=%s EUID=%s\n' "${USER:-}" "$(id -u)" "${EUID:-}"
printf 'XDG_SESSION_TYPE=%s\n' "${XDG_SESSION_TYPE:-<unset>}"
printf 'XDG_CURRENT_DESKTOP=%s\n' "${XDG_CURRENT_DESKTOP:-<unset>}"
printf 'XDG_SESSION_DESKTOP=%s\n' "${XDG_SESSION_DESKTOP:-<unset>}"
printf 'DESKTOP_SESSION=%s\n' "${DESKTOP_SESSION:-<unset>}"
printf 'DISPLAY=%s\n' "${DISPLAY:-<unset>}"
printf 'WAYLAND_DISPLAY=%s\n' "${WAYLAND_DISPLAY:-<unset>}"
printf 'XDG_RUNTIME_DIR=%s\n' "${XDG_RUNTIME_DIR:-<unset>}"
printf 'DBUS_SESSION_BUS_ADDRESS=%s\n' "${DBUS_SESSION_BUS_ADDRESS:-<unset>}"
printf 'LANG=%s LC_ALL=%s\n' "${LANG:-<unset>}" "${LC_ALL:-<unset>}"

section "Desktop, Dialog & Polkit Packages"
if command -v dpkg >/dev/null 2>&1; then
  dpkg -l 2>/dev/null | grep -E '^ii[[:space:]]+(ukui-panel|ukui-sni|ukui-kwin|kylin-wlcom|dde-dock|deepin-kwin|libdbusmenu|zenity|kdialog|qarma|yad|xdg-desktop-portal|polkit|policykit)' || echo "(no matching packages)"
else
  echo "dpkg not available"
fi

section "CLI Dialog Tools"
for tool in kdialog zenity qarma yad dbus-send gsettings xdg-open peony dde-file-manager pkexec; do
  if command -v "$tool" >/dev/null 2>&1; then
    printf '  %-18s -> %s\n' "$tool" "$(command -v "$tool")"
  else
    printf '  %-18s -> MISSING\n' "$tool"
  fi
done

section "Session D-Bus Service Presence"
if command -v dbus-send >/dev/null 2>&1; then
  for svc in org.freedesktop.portal.Desktop org.kde.StatusNotifierWatcher com.deepin.daemon.Appearance; do
    if dbus-send --session --dest=org.freedesktop.DBus --type=method_call --print-reply \
      /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner "string:${svc}" >/tmp/.dbus_check.$$ 2>/dev/null; then
      RESULT="$(grep -oE 'boolean (true|false)' /tmp/.dbus_check.$$ | head -n 1 || echo unknown)"
      printf '  %-38s -> %s\n' "$svc" "$RESULT"
    else
      printf '  %-38s -> (query failed)\n' "$svc"
    fi
  done
  rm -f /tmp/.dbus_check.$$
else
  echo "dbus-send not available; skipping D-Bus probe"
fi

if [ -n "$APP_NAME" ]; then
  section "App Forensics: $APP_NAME"
  echo "-- Processes --"
  ps -ef | grep -F "$APP_NAME" | grep -v grep | grep -v collect-env-info || echo "(no matching running process)"

  echo "-- Single-Instance Socket --"
  RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
  ls -la "$RUNTIME_DIR/${APP_NAME}.sock" 2>&1 || true

  echo "-- Desktop Entries & Icons --"
  ls -la \
    "/usr/share/applications/${APP_NAME}.desktop" \
    "$HOME/.local/share/applications/${APP_NAME}.desktop" \
    "/usr/share/icons/hicolor/128x128/apps/${APP_NAME}.png" \
    "$HOME/.local/share/icons/hicolor/128x128/apps/${APP_NAME}.png" \
    2>&1 || true

  echo "-- Logs (Portable / XDG State) --"
  STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/${APP_NAME}"
  for logf in "./${APP_NAME}-last-error.log" "./${APP_NAME}.log" "$STATE_DIR/${APP_NAME}-last-error.log" "$STATE_DIR/${APP_NAME}.log"; do
    if [ -e "$logf" ]; then
      ls -la "$logf"
      if [[ "$logf" == *-last-error.log ]]; then
        echo "  --- tail $logf ---"
        tail -n 20 "$logf"
      fi
    fi
  done
fi

section "Next Step"
echo "To capture full stderr and exit code, run the target binary directly in foreground:"
echo "  RUST_BACKTRACE=1 ./<app>   (or set framework debug env); echo EXIT_CODE=\$?"
