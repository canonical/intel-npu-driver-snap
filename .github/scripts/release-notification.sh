#!/usr/bin/env bash
# Build the Mattermost message for the intel-npu-driver release on
# latest/stable, and mark its GitHub release as a full release.
#
# Usage: release-notification.sh <message file> [tag]
#
# With no tag, the revision on latest/stable (amd64) is looked up in the store
# and matched to its GitHub release (tag <version>-rev<N>).
#
# Environment: GH_TOKEN, GITHUB_REPOSITORY, TEST_OBSERVER_API_KEY (optional),
# DRY_RUN=1 to leave the GitHub release unchanged.
set -euo pipefail

out="$1"
tag="${2:-}"
snap=intel-npu-driver
repo="${GITHUB_REPOSITORY:?}"
store_api="${SNAP_STORE_API:-https://api.snapcraft.io}"
to_url_base="${TEST_OBSERVER_URL:-https://test-observer.canonical.com}"
to_api="${TEST_OBSERVER_API_URL:-https://test-observer-api.canonical.com}"

read -r stable_version stable_rev < <(curl -sf --retry 3 -H 'Snap-Device-Series: 16' \
    "${store_api}/v2/snaps/info/${snap}?fields=version,revision" \
  | jq -r '.["channel-map"][]
      | select(.channel.track == "latest" and .channel.risk == "stable"
               and .channel.architecture == "amd64")
      | "\(.version) \(.revision)"') || true

if [ -z "$tag" ]; then
  if ! [[ "${stable_rev:-}" =~ ^[0-9]+$ ]]; then
    echo "::error::Cannot read the latest/stable revision of ${snap}" >&2
    exit 1
  fi
  tag="${stable_version}-rev${stable_rev}"
fi

if ! release=$(gh release view "$tag" --repo "$repo" --json tagName,url,publishedAt,createdAt,body); then
  echo "::error::No GitHub release found for '${tag}'" >&2
  exit 1
fi
url=$(jq -r .url <<< "$release")
rel_date=$(jq -r '.publishedAt // .createdAt' <<< "$release")
body=$(jq -r .body <<< "$release")

version="${tag%-rev*}"
revision="${tag##*-rev}"
if ! [[ "$revision" =~ ^[0-9]+$ ]]; then
  echo "::error::Cannot parse the revision from tag '${tag}'" >&2
  exit 1
fi
echo "${snap}: ${tag} (latest/stable is ${stable_version:-none} rev ${stable_rev:-none})"

store_note=""
if [ "${stable_rev:-}" != "$revision" ]; then
  echo "::warning::latest/stable is revision '${stable_rev:-}', not ${revision}"
  store_note=" :warning: (latest/stable is rev ${stable_rev:-none})"
fi

# Base, architectures and the upstream tag from snapcraft.yaml at the tag.
git fetch -q origin "refs/tags/${tag}:refs/tags/${tag}" 2>/dev/null || true
read -r base arches upstream_tag < <(git show "${tag}:snap/snapcraft.yaml" | python3 -c '
import sys, yaml
y = yaml.safe_load(sys.stdin)
tags = [p["source-tag"] for p in y["parts"].values() if "source-tag" in p]
print(y["base"], ",".join(sorted(y.get("platforms") or {})) or "amd64", tags[0])
')
arches="${arches//,/, }"
upstream_url="https://github.com/intel/linux-npu-driver/releases/tag/${upstream_tag}"

days_line=""
if upstream_date=$(gh api "repos/intel/linux-npu-driver/releases/tags/${upstream_tag}" --jq .published_at 2>/dev/null); then
  days=$(( ($(date -d "$rel_date" +%s) - $(date -d "$upstream_date" +%s)) / 86400 ))
  days_line="- :hourglass_flowing_sand: **Upstream → snap:** ${days} days ($(date -u -d "$upstream_date" +%F) → $(date -u -d "$rel_date" +%F))"
else
  echo "::warning::No upstream linux-npu-driver release found for ${upstream_tag}"
fi

# Commit count from the "## Changes ..." section of the release notes, and a
# compare link to the previous revision tag it names.
changes=$(awk '/^## Changes/ {f=1; next} /^## / {f=0} f && /^- / {n++} END {print n+0}' <<< "$body")
prev=$(sed -n 's/^## Changes since \(.*\)$/\1/p' <<< "$body" | head -1)
changes_line="- :memo: **Changes:** ${changes} commits"
if [ -n "$prev" ]; then
  changes_line+=" · [full changelog](https://github.com/${repo}/compare/${prev}...${tag})"
fi

# Test Observer artefact for this version, or the snaps dashboard.
to_url="${to_url_base}/#/snaps"
if [ -n "${TEST_OBSERVER_API_KEY:-}" ] && to_json=$(curl -sf --retry 3 \
    -H "Authorization: Bearer ${TEST_OBSERVER_API_KEY}" \
    --get "${to_api}/v1/test-executions" \
    --data-urlencode families=snap \
    --data-urlencode "artefacts=${snap}" \
    --data-urlencode "artefact_versions=${version}" \
    --data-urlencode artefact_tracks=latest \
    --data-urlencode limit=50); then
  to_id=$(jq -r '[.test_executions[].artefact.id] | unique | max // empty' <<< "$to_json")
  if [ -n "$to_id" ]; then
    to_url="${to_url_base}/#/snaps/${to_id}"
  else
    echo "::warning::No Test Observer artefact found for ${snap} ${version}"
  fi
else
  echo "::warning::Test Observer lookup failed, linking the snaps dashboard"
fi

# core26 builds also ship the core24 libraries on the npu-libs slot.
libs_note=""
[ "$base" != core24 ] && libs_note=" (core24 libraries on the \`npu-libs\` slot)"

{
  echo "**New release:** [${snap} ${version} (rev ${revision})](${url})"
  echo "- :ocean: **Upstream:** [linux-npu-driver ${upstream_tag}](${upstream_url})"
  [ -n "$days_line" ] && echo "$days_line"
  echo "- :bricks: **Snap base:** \`${base}\`${libs_note} · **Arch:** ${arches}"
  echo "- :shopping_trolley: **Store:** [${snap}](https://snapcraft.io/${snap}) · \`latest/stable\` rev ${revision}${store_note}"
  echo "- :test_tube: **Test Observer:** [test results](${to_url})"
  echo "$changes_line"
} > "$out"

# The release was created as a pre-release on edge; it is now on stable.
if [ "${DRY_RUN:-}" = 1 ]; then
  echo "DRY_RUN: gh release edit ${tag} --prerelease=false --latest"
else
  gh release edit "$tag" --repo "$repo" --prerelease=false --latest
fi
