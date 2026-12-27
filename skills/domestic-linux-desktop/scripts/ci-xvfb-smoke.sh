#!/usr/bin/env bash
# Headless Xvfb + D-Bus smoke test for Linux desktop apps in GitHub Actions / Docker containers.
# Runs the app, verifies liveness, captures X11 window properties + screenshot, kills with SIGKILL (-9),
# and relaunches to catch zombie single-instance socket / lockfile regressions.
# Usage: bash ci-xvfb-smoke.sh <app_bin> <artifact_out_dir> [app_args...]

set -euo pipefail

if [ $# -lt 2 ]; then
  echo "Usage: $0 <app_bin> <artifact_out_dir> [app_args...]" >&2
  exit 2
fi

APP_BIN="$1"
OUT_DIR="$2"
shift 2
APP_ARGS=("$@")

if [ ! -x "$APP_BIN" ]; then
  echo "ERROR: executable not found or not executable: $APP_BIN" >&2
  exit 2
fi

if ! command -v xvfb-run >/dev/null 2>&1; then
  echo "ERROR: xvfb-run not found. Install: apt-get install -y xvfb" >&2
  exit 2
fi

mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"

WRAP_SESSION=()
if command -v dbus-run-session >/dev/null 2>&1; then
  WRAP_SESSION=(dbus-run-session --)
else
  echo "WARN: dbus-run-session not installed; D-Bus tray/portal probes may be skipped"
fi

echo "=== Running headless Xvfb smoke test: $APP_BIN ==="
echo "Artifacts dir: $OUT_DIR"

export APP_BIN OUT_DIR
export HAS_ARGS="${#APP_ARGS[@]}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/smoke-runtime-$$}"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"

set +e
xvfb-run -a -s "-screen 0 1280x720x24" "${WRAP_SESSION[@]}" bash -c '
  set -euo pipefail
  WM_PID=""
  APP_PID=""
  cleanup() {
    [ -n "$APP_PID" ] && kill -9 "$APP_PID" 2>/dev/null || true
    [ -n "$WM_PID" ] && kill "$WM_PID" 2>/dev/null || true
    wait 2>/dev/null || true
  }
  trap cleanup EXIT

  if command -v openbox >/dev/null 2>&1; then
    openbox > "$OUT_DIR/openbox.log" 2>&1 &
    WM_PID=$!
    sleep 1
  else
    echo "WARN: openbox not installed; running without WM" > "$OUT_DIR/openbox.log"
  fi

  echo "--- Run 1: Launch ---"
  "$APP_BIN" "$@" > "$OUT_DIR/smoke-run1.log" 2>&1 &
  APP_PID=$!
  sleep 5

  if ! kill -0 "$APP_PID" 2>/dev/null; then
    echo "FAIL: app exited prematurely during Run 1 (PID=$APP_PID)" >&2
    tail -n 60 "$OUT_DIR/smoke-run1.log" >&2 || true
    exit 1
  fi
  echo "OK: Run 1 stayed alive for 5s (PID=$APP_PID)"

  # Capture X11 window tree and properties
  {
    echo "=== DISPLAY=$DISPLAY ==="
    if command -v xwininfo >/dev/null 2>&1; then
      echo "--- xwininfo -root -tree ---"
      xwininfo -root -tree || true
      TOP_XID="$(xwininfo -root -tree | awk '\''/^     0x[0-9a-f]+ /{print $1; exit}'\'' || true)"
      if [ -n "$TOP_XID" ]; then
        echo "--- xwininfo -id $TOP_XID ---"
        xwininfo -id "$TOP_XID" || true
        if command -v xprop >/dev/null 2>&1; then
          echo "--- xprop -id $TOP_XID ---"
          xprop -id "$TOP_XID" WM_CLASS WM_HINTS WM_CLIENT_LEADER _NET_WM_WINDOW_TYPE _NET_WM_STATE _GTK_APPLICATION_ID _KDE_NET_WM_DESKTOP_FILE || true
          echo "--- _NET_WM_ICON presence ---"
          xprop -id "$TOP_XID" _NET_WM_ICON 2>&1 | head -n 3 || true
        fi
      fi
    else
      echo "WARN: xwininfo not installed (install x11-utils for window assertions)"
    fi
  } > "$OUT_DIR/x11-window-inspect.txt" 2>&1

  # Capture screenshot for visual review in GitHub Actions artifacts
  if command -v import >/dev/null 2>&1; then
    import -window root "$OUT_DIR/smoke.png" 2>> "$OUT_DIR/screenshot.log" || echo "WARN: import screenshot failed" >> "$OUT_DIR/screenshot.log"
  else
    echo "WARN: ImageMagick import not installed; skipping smoke.png" > "$OUT_DIR/screenshot.log"
  fi

  # Check kill -9 recovery (zombie single-instance socket / lockfile regression)
  echo "--- Run 2: SIGKILL (-9) and relaunch ---"
  kill -9 "$APP_PID" 2>/dev/null || true
  wait "$APP_PID" 2>/dev/null || true
  APP_PID=""
  sleep 1

  "$APP_BIN" "$@" > "$OUT_DIR/smoke-run2-relaunch.log" 2>&1 &
  APP_PID=$!
  sleep 3

  if ! kill -0 "$APP_PID" 2>/dev/null; then
    echo "FAIL: app failed to relaunch after kill -9 (check zombie socket / lockfile)" >&2
    tail -n 60 "$OUT_DIR/smoke-run2-relaunch.log" >&2 || true
    exit 1
  fi
  echo "OK: Run 2 relaunched cleanly after kill -9 (PID=$APP_PID)"
' _ "${APP_ARGS[@]}"
RC=$?
set -e

rm -rf "$XDG_RUNTIME_DIR" || true

echo ""
echo "=== Smoke Artifacts in $OUT_DIR ==="
ls -la "$OUT_DIR" || true

if [ "$RC" -ne 0 ]; then
  echo "SMOKE TEST: FAILED (exit=$RC)" >&2
  exit "$RC"
fi
echo "SMOKE TEST: PASSED"
