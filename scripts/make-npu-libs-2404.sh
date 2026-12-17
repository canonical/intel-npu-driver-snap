#!/bin/bash
# Create npu-libs-2404.tar.gz (+ .sha256) in the project root from the core24
# library build in core24-libs/. The core26 snap (snap/snapcraft.yaml) stages
# this tarball under $SNAP/usr/lib for the npu-libs slot.
#
# Usage:
#   scripts/make-npu-libs-2404.sh               # build core24-libs/ with snapcraft, then pack
#   scripts/make-npu-libs-2404.sh <core24.snap> # pack from an already-built snap (used by CI)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

snap_file="${1:-}"
if [ -z "$snap_file" ]; then
  (cd core24-libs && snapcraft pack)
  snap_file="$(ls -t core24-libs/*.snap | head -n1)"
fi
[ -f "$snap_file" ] || { echo "No such snap: $snap_file" >&2; exit 1; }

want="$(sed -n 's/^ *source-tag: v//p' snap/snapcraft.yaml | head -n1)"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
unsquashfs -q -d "$work/libs" "$snap_file" VERSION usr/lib/x86_64-linux-gnu

got="$(cat "$work/libs/VERSION")"
if [ "$got" != "$want" ]; then
  echo "core24 libraries are driver $got, snap/snapcraft.yaml is $want" >&2
  exit 1
fi

tar -C "$work/libs" -czf npu-libs-2404.tar.gz VERSION usr
sha256sum npu-libs-2404.tar.gz > npu-libs-2404.tar.gz.sha256
echo "Created npu-libs-2404.tar.gz (driver $got) from $snap_file"