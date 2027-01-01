#!/usr/bin/env bash
# ==============================================================================
# List the Golden Images That Need Building
# Exports the architectures without an image for the current config to
# $GITHUB_OUTPUT. FORCE=true lists every architecture. Needs HCLOUD_TOKEN.
# ==============================================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/golden-image.sh
source "${REPO_ROOT}/scripts/lib/golden-image.sh"

HASH="$(golden_image_value module.image.hash)"
echo "Config hash: ${HASH}"

ARCHITECTURES=()
for arch in arm x86; do
	# Stops on API errors instead of building (or skipping) blindly
	image="$(current_golden_image "$arch" "$HASH")"
	if [ -z "$image" ]; then
		echo "${arch}: no image for this config, building one"
		ARCHITECTURES+=("$arch")
	elif [ "${FORCE:-false}" = "true" ]; then
		echo "${arch}: image ${image} is up to date, rebuilding it as requested"
		ARCHITECTURES+=("$arch")
	else
		echo "${arch}: image ${image} is up to date"
	fi
done

if [ -n "${GITHUB_OUTPUT:-}" ]; then
	echo "architectures=$(jq -cn '$ARGS.positional' --args "${ARCHITECTURES[@]}")" >>"$GITHUB_OUTPUT"
fi
