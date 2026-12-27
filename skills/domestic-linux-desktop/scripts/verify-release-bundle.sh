#!/usr/bin/env bash
# Pre-release bundle verification script for Linux desktop packages (run inside Linux / Docker / WSL2).
# Checks CRLF line endings, broken symlinks, .desktop sanity, hicolor 22x22 icon, Electron chrome-sandbox,
# and recursively audits all ELF files via sibling check-glibc-deps.sh.
# Usage: bash verify-release-bundle.sh <bundle_dir> [max_glibc=2.28] [max_glibcxx=3.4.25] [expected_loong_interp]

set -euo pipefail

if [ $# -lt 1 ]; then
  echo "Usage: $0 <bundle_dir> [max_glibc=2.28] [max_glibcxx=3.4.25] [expected_loong_interp]" >&2
  exit 2
fi

BUNDLE_DIR="$1"
MAX_GLIBC="${2:-2.28}"
MAX_GLIBCXX="${3:-3.4.25}"
EXPECTED_LOONG_INTERP="${4:-}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GLIBC_SCRIPT="$SCRIPT_DIR/check-glibc-deps.sh"

if [ ! -d "$BUNDLE_DIR" ]; then
  echo "ERROR: directory not found: $BUNDLE_DIR" >&2
  exit 2
fi

if [ ! -f "$GLIBC_SCRIPT" ]; then
  echo "ERROR: sibling script not found: $GLIBC_SCRIPT" >&2
  exit 2
fi

FAILED=0
WARNINGS=0

echo "=== 1. CRLF Check (*.sh, *.desktop, *.policy, *.service, DEBIAN/*) ==="
CRLF_HITS=0
while IFS= read -r -d '' f; do
  if LC_ALL=C grep -q $'\r' "$f"; then
    echo "FAIL [CRLF]: $f contains \\r (CR) line endings" >&2
    CRLF_HITS=$((CRLF_HITS + 1))
    FAILED=1
  fi
done < <(find "$BUNDLE_DIR" -type f \( -name '*.sh' -o -name '*.desktop' -o -name '*.policy' -o -name '*.service' -o -path '*/DEBIAN/*' \) -print0)
[ "$CRLF_HITS" -eq 0 ] && echo "OK: no CRLF line endings found"

echo ""
echo "=== 2. Broken Symlinks Check ==="
BROKEN_LINKS="$(find "$BUNDLE_DIR" -type l ! -exec test -e {} \; -print || true)"
if [ -n "$BROKEN_LINKS" ]; then
  echo "FAIL [SYMLINK]: broken symlink(s) detected:" >&2
  printf '%s\n' "$BROKEN_LINKS" | sed 's/^/  - /' >&2
  FAILED=1
else
  echo "OK: no broken symlinks"
fi

echo ""
echo "=== 3. Desktop Entry Sanity Check (*.desktop) ==="
DESKTOP_COUNT=0
while IFS= read -r -d '' df; do
  DESKTOP_COUNT=$((DESKTOP_COUNT + 1))
  echo "Checking: $df"
  if command -v desktop-file-validate >/dev/null 2>&1; then
    if ! desktop-file-validate "$df"; then
      echo "FAIL [DESKTOP]: desktop-file-validate failed for $df" >&2
      FAILED=1
    fi
  else
    echo "WARN: desktop-file-validate not installed; running basic field checks only"
    WARNINGS=$((WARNINGS + 1))
  fi

  if ! grep -q '^StartupWMClass=' "$df"; then
    echo "WARN [DESKTOP]: missing StartupWMClass= in $df (may hurt UKUI/DDE icon matching)"
    WARNINGS=$((WARNINGS + 1))
  fi

  ICON_LINE="$(grep -m1 '^Icon=' "$df" || true)"
  if [ -z "$ICON_LINE" ]; then
    echo "WARN [DESKTOP]: missing Icon= in $df"
    WARNINGS=$((WARNINGS + 1))
  else
    ICON_VAL="${ICON_LINE#Icon=}"
    if [[ "$ICON_VAL" == ./* ]]; then
      echo "WARN [DESKTOP]: relative Icon=$ICON_VAL in $df (use theme icon name or fixed absolute path)"
      WARNINGS=$((WARNINGS + 1))
    fi
  fi
done < <(find "$BUNDLE_DIR" -type f -name '*.desktop' -print0)
[ "$DESKTOP_COUNT" -eq 0 ] && echo "INFO: no *.desktop files found in bundle"

echo ""
echo "=== 4. Hicolor 22x22 Icon Check ==="
HICOLOR_DIRS="$(find "$BUNDLE_DIR" -type d -name 'hicolor' || true)"
if [ -n "$HICOLOR_DIRS" ]; then
  while IFS= read -r hdir; do
    if ! find "$hdir" -path '*/22x22/*' -type f | grep -q .; then
      echo "WARN [ICON]: $hdir has no 22x22 icon (UKUI 4.x queries 22x22 explicitly)"
      WARNINGS=$((WARNINGS + 1))
    else
      echo "OK: 22x22 icon present under $hdir"
    fi
  done <<< "$HICOLOR_DIRS"
else
  echo "INFO: no hicolor icon directory found in bundle"
fi

echo ""
echo "=== 5. Electron chrome-sandbox Check ==="
SANDBOX_FILES="$(find "$BUNDLE_DIR" -type f -name 'chrome-sandbox' || true)"
if [ -n "$SANDBOX_FILES" ]; then
  echo "WARN [ELECTRON]: chrome-sandbox detected — ensure .deb postinst runs:"
  echo "  chown root:root <path>/chrome-sandbox && chmod 4755 <path>/chrome-sandbox"
  printf '%s\n' "$SANDBOX_FILES" | sed 's/^/  - /'
  WARNINGS=$((WARNINGS + 1))
else
  echo "OK: no chrome-sandbox found"
fi

echo ""
echo "=== 6. Recursive ELF ABI & NEEDED Audit ==="
if ! command -v readelf >/dev/null 2>&1; then
  echo "ERROR: readelf not found (install binutils)" >&2
  exit 2
fi

is_elf() {
  local f="$1"
  if command -v file >/dev/null 2>&1; then
    file -b "$f" | grep -q '^ELF '
  else
    [ "$(od -An -tx1 -N4 "$f" 2>/dev/null | tr -d ' \n')" = "7f454c46" ]
  fi
}

ELF_COUNT=0
while IFS= read -r -d '' bin; do
  if ! is_elf "$bin"; then
    continue
  fi
  ELF_COUNT=$((ELF_COUNT + 1))
  echo ""
  echo ">>> ELF #$ELF_COUNT: $bin"
  if ! bash "$GLIBC_SCRIPT" "$bin" "$MAX_GLIBC" "$MAX_GLIBCXX"; then
    FAILED=1
  fi

  if [ -n "$EXPECTED_LOONG_INTERP" ] && readelf -h "$bin" 2>/dev/null | grep -qi 'LoongArch'; then
    ACTUAL_INTERP="$(readelf -l "$bin" 2>/dev/null | sed -n 's/.*\[Requesting program interpreter: \(.*\)\].*/\1/p' | head -n 1 || true)"
    if [ -n "$ACTUAL_INTERP" ] && [ "$ACTUAL_INTERP" != "$EXPECTED_LOONG_INTERP" ]; then
      echo "FAIL [LOONGARCH ABI]: $bin interpreter is '$ACTUAL_INTERP', expected '$EXPECTED_LOONG_INTERP'" >&2
      FAILED=1
    fi
  fi
done < <(find "$BUNDLE_DIR" -type f \( -perm -u+x -o -name '*.so*' -o -name '*.node' \) -print0)

echo ""
echo "=== Summary ==="
echo "ELF files scanned: $ELF_COUNT | Warnings: $WARNINGS"
if [ "$ELF_COUNT" -eq 0 ]; then
  echo "FAIL: no ELF binaries found in $BUNDLE_DIR" >&2
  exit 1
fi
if [ "$FAILED" -ne 0 ]; then
  echo "BUNDLE VERIFICATION: FAILED" >&2
  exit 1
fi
echo "BUNDLE VERIFICATION: PASSED"
