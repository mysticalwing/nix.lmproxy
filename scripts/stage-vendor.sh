#!/usr/bin/env bash
# Verify and place the raw vendor OpenWrt 25.12 APK where the flake expects it.
# The archive is never executed or unpacked by this script.
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
MANIFEST="$REPO_ROOT/vendor/lmproxy-manifest.env"
APK=""

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
info() { printf '==> %s\n' "$*"; }

usage() {
  cat <<'USAGE'
Usage: stage-vendor.sh [--apk PATH]

Verifies the SHA-256 recorded in vendor/lmproxy-manifest.env and copies the
vendor APK to vendor/<VENDOR_APK_NAME>. With no --apk, uses the copy already
in vendor/.
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    --apk) APK="${2:-}"; shift 2 ;;
    -h | --help) usage; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

[ -f "$MANIFEST" ] || die "missing manifest: $MANIFEST"
# shellcheck disable=SC1090
. "$MANIFEST"
[ -n "${VENDOR_APK_NAME:-}" ] || die "VENDOR_APK_NAME is empty"

target="$REPO_ROOT/vendor/$VENDOR_APK_NAME"
[ -n "$APK" ] || APK="$target"
[ -f "$APK" ] || die "vendor apk not found: $APK"
command -v sha256sum >/dev/null 2>&1 || die "sha256sum not found in PATH"

actual=$(sha256sum "$APK" | awk '{print $1}')
if [ -n "${VENDOR_APK_SHA256:-}" ] && [ "$actual" != "$VENDOR_APK_SHA256" ]; then
  die "apk sha256 mismatch: expected $VENDOR_APK_SHA256, got $actual"
fi
if [ "$(readlink -f "$APK")" != "$(readlink -f "$target")" ]; then
  install -m 0644 "$APK" "$target"
fi
info "apk: $target"
info "sha256: $actual"
info "next: nix build .#lmproxy"
