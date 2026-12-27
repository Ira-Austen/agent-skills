#!/usr/bin/env bash
# CI gatekeeper: audit ELF arch, LoongArch loader, NEEDED libs, and max GLIBC/GLIBCXX versions.
# Usage: bash check-glibc-deps.sh <binary_path> [max_glibc=2.28] [max_glibcxx=3.4.25]

set -euo pipefail

if [ $# -lt 1 ]; then
  echo "Usage: $0 <binary_path> [max_glibc=2.28] [max_glibcxx=3.4.25]" >&2
  exit 2
fi

BIN="$1"
MAX_GLIBC="${2:-2.28}"
MAX_GLIBCXX="${3:-3.4.25}"

if [ ! -f "$BIN" ]; then
  echo "ERROR: file not found: $BIN" >&2
  exit 2
fi

if ! command -v readelf >/dev/null 2>&1; then
  echo "ERROR: readelf not found (install binutils)" >&2
  exit 2
fi

version_gt() {
  # Returns 0 (true) if $1 > $2 using sort -V
  [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$1" ]
}

FAILED=0

echo "=== ELF Header: $BIN ==="
HEADER="$(readelf -h "$BIN")"
MACHINE="$(printf '%s\n' "$HEADER" | awk -F: '/Machine:/{sub(/^[[:space:]]+/,"",$2); print $2; exit}')"
FLAGS="$(printf '%s\n' "$HEADER" | awk -F: '/Flags:/{sub(/^[[:space:]]+/,"",$2); print $2; exit}')"
echo "Machine: $MACHINE"
[ -n "$FLAGS" ] && echo "Flags:   $FLAGS"

INTERP="$(readelf -l "$BIN" 2>/dev/null | sed -n 's/.*\[Requesting program interpreter: \(.*\)\].*/\1/p' | head -n 1 || true)"
if [ -n "$INTERP" ]; then
  echo "Interp:  $INTERP"
fi

if printf '%s' "$MACHINE" | grep -qi 'LoongArch'; then
  echo "NOTE: Verify LoongArch ABI compatibility against target OS:"
  echo "  New World (ABI 2.0) typically uses /lib64/ld-linux-loongarch-lp64d.so.1"
  echo "  Old World (ABI 1.0) typically uses /lib64/ld.so.1"
fi

echo ""
echo "=== Dynamic Dependencies (NEEDED) ==="
NEEDED="$(readelf -d "$BIN" 2>/dev/null | sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\].*/\1/p' || true)"
if [ -z "$NEEDED" ]; then
  echo "(static binary or no NEEDED entries)"
else
  printf '%s\n' "$NEEDED"
  RISKY="$(printf '%s\n' "$NEEDED" | grep -E '^(libgtk|libQt|libudev|libssl|libcrypto|libwebkit|libGL|libEGL|libvulkan|libxcb-glx)' || true)"
  if [ -n "$RISKY" ]; then
    echo ""
    echo "WARN: Detected non-baseline / driver-sensitive shared libraries:"
    printf '%s\n' "$RISKY" | sed 's/^/  - /'
  fi
fi

echo ""
echo "=== Symbol Version Audit (GLIBC / GLIBCXX) ==="
VERSIONS_RAW="$({ readelf --dyn-syms -W "$BIN" 2>/dev/null; readelf -V "$BIN" 2>/dev/null; } || true)"

HIGHEST_GLIBC="$(printf '%s\n' "$VERSIONS_RAW" | grep -oE 'GLIBC_[0-9]+(\.[0-9]+)+' | sed 's/^GLIBC_//' | sort -uV | tail -n 1 || true)"
HIGHEST_GLIBCXX="$(printf '%s\n' "$VERSIONS_RAW" | grep -oE 'GLIBCXX_[0-9]+(\.[0-9]+)+' | sed 's/^GLIBCXX_//' | sort -uV | tail -n 1 || true)"

if [ -z "$HIGHEST_GLIBC" ]; then
  echo "GLIBC:   none (static or non-glibc binary)"
else
  echo "GLIBC:   max=$HIGHEST_GLIBC (limit=$MAX_GLIBC)"
  if version_gt "$HIGHEST_GLIBC" "$MAX_GLIBC"; then
    echo "FAIL: GLIBC $HIGHEST_GLIBC exceeds limit $MAX_GLIBC" >&2
    FAILED=1
  fi
fi

if [ -z "$HIGHEST_GLIBCXX" ]; then
  echo "GLIBCXX: none"
else
  echo "GLIBCXX: max=$HIGHEST_GLIBCXX (limit=$MAX_GLIBCXX)"
  if version_gt "$HIGHEST_GLIBCXX" "$MAX_GLIBCXX"; then
    echo "FAIL: GLIBCXX $HIGHEST_GLIBCXX exceeds limit $MAX_GLIBCXX" >&2
    FAILED=1
  fi
fi

if [ "$FAILED" -ne 0 ]; then
  echo ""
  echo "RESULT: FAILED" >&2
  exit 1
fi

echo ""
echo "RESULT: PASSED"
