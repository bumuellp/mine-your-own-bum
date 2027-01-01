#!/usr/bin/env bash
# ==============================================================================
# Delete Outdated Golden Images
# Keeps the newest image for the current config and deletes all others of its
# architecture, except unfinished ones. Without a current image, nothing is
# deleted. Only run this for the main branch: other branches may have a
# different config. Needs HCLOUD_TOKEN.
# Usage: delete-outdated-golden-images.sh <architecture>...
# ==============================================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/golden-image.sh
source "${REPO_ROOT}/scripts/lib/golden-image.sh"

HASH="$(golden_image_value module.image.hash)"

for arch in "$@"; do
	current="$(current_golden_image "$arch" "$HASH")"
	if [ -z "$current" ]; then
		echo "${arch}: no image for this config, deleting nothing"
		continue
	fi

	outdated="$(golden_images "$arch" | jq -r --argjson current "$current" '.[] | select(.id != $current and .status != "creating") | .id')"
	echo "${arch}: keeping image ${current}"
	while IFS= read -r image; do
		[ -n "$image" ] || continue
		curl -fsS --retry 3 -X DELETE -H "Authorization: Bearer ${HCLOUD_TOKEN}" \
			"https://api.hetzner.cloud/v1/images/${image}"
		echo "${arch}: deleted image ${image}"
	done <<<"$outdated"
done
