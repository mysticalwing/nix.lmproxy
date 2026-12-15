#!/usr/bin/env bash
# Release pipeline for the lmproxy nix package: fetch the vendor OpenWrt 25
# x86_64 APK, update vendor/lmproxy-manifest.env, build the Nix package, and
# (with --publish) tag the repository and publish the GitHub release.
#
# Without --publish the script stops after the local build, so it is safe to
# run locally for a dry run. With --publish it pushes a tag to origin and
# creates a GitHub release with the gh CLI (GH_TOKEN or gh auth required).
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
MANIFEST="$REPO_ROOT/vendor/lmproxy-manifest.env"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
info() { printf '==> %s\n' "$*"; }

usage() {
  cat <<'USAGE'
Usage: release.sh [options]

Options:
  --url URL           Download the vendor zip archive from URL
  --zip PATH          Use an already downloaded vendor zip archive
  --apk PATH          Use an already extracted vendor APK
  --no-build          Skip `nix build .#lmproxy`
  --publish           Create/push the version tag and publish the GitHub
                      release with gh (uploads APK, manifest and tarball)
  --repo OWNER/REPO   GitHub repository for gh (default: $GITHUB_REPOSITORY)
  --work-dir DIR      Directory for downloads/artifacts (default: .vendor/)
  -h, --help          Show this help

Without --url/--zip/--apk, the existing vendor/ APK and manifest are verified
and built. With --url/--zip/--apk, the APK is staged and the manifest updated
with scripts/stage-vendor.sh --update before building.

Examples:
  scripts/release.sh --url "$VENDOR_URL"
  scripts/release.sh --zip ~/Downloads/lmapp-openwrt-speed.zip
  scripts/release.sh --apk vendor/lmygfbapp-openwrt-speed-25.12-*.apk --publish
  scripts/release.sh --no-build
USAGE
}

VENDOR_URL=""
ZIP_PATH=""
APK_PATH=""
BUILD=1
PUBLISH=0
REPO="${GITHUB_REPOSITORY:-}"
WORK_DIR="$REPO_ROOT/.vendor"

while [ $# -gt 0 ]; do
  case "$1" in
    --url)
      [ $# -ge 2 ] || die "--url requires a value"
      VENDOR_URL="$2"
      shift 2
      ;;
    --zip)
      [ $# -ge 2 ] || die "--zip requires a path"
      ZIP_PATH="$2"
      shift 2
      ;;
    --apk)
      [ $# -ge 2 ] || die "--apk requires a path"
      APK_PATH="$2"
      shift 2
      ;;
    --no-build) BUILD=0; shift ;;
    --publish) PUBLISH=1; shift ;;
    --repo)
      [ $# -ge 2 ] || die "--repo requires a value"
      REPO="$2"
      shift 2
      ;;
    --work-dir)
      [ $# -ge 2 ] || die "--work-dir requires a path"
      WORK_DIR="$2"
      shift 2
      ;;
    -h | --help) usage; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

input_count=0
[ -n "$VENDOR_URL" ] && input_count=$((input_count + 1))
[ -n "$ZIP_PATH" ] && input_count=$((input_count + 1))
[ -n "$APK_PATH" ] && input_count=$((input_count + 1))
[ "$input_count" -le 1 ] || die "--url, --zip and --apk are mutually exclusive"

mkdir -p "$WORK_DIR"
WORK_DIR=$(cd "$WORK_DIR" && pwd)

if [ -n "$ZIP_PATH" ]; then
  [ -f "$ZIP_PATH" ] || die "vendor zip not found: $ZIP_PATH"
  ZIP_PATH=$(readlink -f "$ZIP_PATH")
fi
if [ -n "$APK_PATH" ]; then
  [ -f "$APK_PATH" ] || die "vendor apk not found: $APK_PATH"
  APK_PATH=$(readlink -f "$APK_PATH")
fi

if [ -n "$VENDOR_URL" ] || [ -n "$ZIP_PATH" ]; then
  command -v python3 >/dev/null 2>&1 || die "python3 not found in PATH"
  fetch_output="$WORK_DIR/fetch-output.txt"
  : > "$fetch_output"
  fetch_args=()
  if [ -n "$VENDOR_URL" ]; then
    fetch_args=(--url "$VENDOR_URL")
  else
    fetch_args=(--zip "$ZIP_PATH")
  fi
  python3 "$SCRIPT_DIR/fetch-vendor-apk.py" \
    "${fetch_args[@]}" \
    --out-dir "$WORK_DIR" \
    --github-output "$fetch_output"
  APK_PATH=$(sed -n 's/^path=//p' "$fetch_output")
  rm -f "$fetch_output"
  [ -n "$APK_PATH" ] || die "failed to extract vendor APK from archive"
fi

stage_vendor() {
  if [ -n "${APK_TOOL:-}" ]; then
    command -v "$APK_TOOL" >/dev/null 2>&1 \
      || die "APK_TOOL not found: $APK_TOOL"
    "$SCRIPT_DIR/stage-vendor.sh" "$@"
  elif command -v apk >/dev/null 2>&1; then
    "$SCRIPT_DIR/stage-vendor.sh" "$@"
  elif command -v nix >/dev/null 2>&1; then
    nix shell github:NixOS/nixpkgs/nixos-unstable#apk-tools \
      -c "$SCRIPT_DIR/stage-vendor.sh" "$@"
  else
    die "apk-tools not found (install apk-tools or nix)"
  fi
}

if [ -n "$APK_PATH" ]; then
  stage_vendor --apk "$APK_PATH" --update
else
  stage_vendor
fi

[ -f "$MANIFEST" ] || die "missing manifest: $MANIFEST"
set -a
# shellcheck disable=SC1090
. "$MANIFEST"
set +a
VERSION="${VENDOR_VERSION:?VENDOR_VERSION is empty in $MANIFEST}"
APK_NAME="${VENDOR_APK_NAME:?VENDOR_APK_NAME is empty in $MANIFEST}"
TAG="v$VERSION"
STAGED_APK="$REPO_ROOT/vendor/$APK_NAME"
[ -f "$STAGED_APK" ] || die "vendor apk not found: $STAGED_APK"

if [ "$BUILD" -eq 1 ]; then
  command -v nix >/dev/null 2>&1 || die "nix not found in PATH"
  # vendor/ is gitignored. Flake evaluation only sees staged/tracked files,
  # so force-stage it for the build without committing it.
  info "staging vendor/ for flake evaluation"
  (cd "$REPO_ROOT" && git add -f -A vendor)
  info "building lmproxy $VERSION"
  (cd "$REPO_ROOT" && nix build .#lmproxy --print-build-logs)
fi

info "version: $VERSION"
info "tag: $TAG"
info "apk: $STAGED_APK"

if [ "$PUBLISH" -eq 1 ]; then
  command -v git >/dev/null 2>&1 || die "git not found in PATH"
  command -v gh >/dev/null 2>&1 || die "gh CLI not found in PATH"
  cd "$REPO_ROOT"

  if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    existing=$(git rev-parse "refs/tags/$TAG^{commit}")
    current=$(git rev-parse HEAD)
    if [ "$existing" != "$current" ]; then
      die "tag $TAG already exists on a different commit"
    fi
  else
    git tag -a "$TAG" -m "lmproxy $VERSION"
  fi
  info "pushing tag $TAG"
  git push origin "refs/tags/$TAG"

  archive="$WORK_DIR/nix-lmproxy-$VERSION.tar.gz"
  git archive --format=tar.gz --prefix="nix-lmproxy-$VERSION/" -o "$archive" HEAD
  manifest_asset="$WORK_DIR/lmproxy-manifest.env"
  cp "$MANIFEST" "$manifest_asset"

  repo_args=()
  if [ -n "$REPO" ]; then
    repo_args=(--repo "$REPO")
  fi
  if gh release view "$TAG" "${repo_args[@]}" >/dev/null 2>&1; then
    info "release $TAG already exists, skipping publication"
  else
    info "publishing release $TAG"
    gh release create "$TAG" "${repo_args[@]}" \
      --title "lmproxy $VERSION" \
      --generate-notes \
      "$STAGED_APK" "$manifest_asset" "$archive"
  fi
else
  info "local run complete; rerun with --publish to tag and publish the release"
fi
