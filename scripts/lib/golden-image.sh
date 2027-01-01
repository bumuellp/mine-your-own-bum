#!/usr/bin/env bash
# ==============================================================================
# Golden image lookup, shared by the image build and the server start
# Needs REPO_ROOT, and HCLOUD_TOKEN for the image queries.
# ==============================================================================

# Print a value from the golden-image module. Usage: golden_image_value module.image.hash
golden_image_value() {
	# Downloads the shared module once. After that, it needs no network
	if ! timeout 60 tofu -chdir="${REPO_ROOT}/golden-image" init -input=false >/dev/null; then
		echo "ERROR: Could not prepare golden-image/ (see the message above)." >&2
		return 1
	fi
	# The wrapper of setup-opentofu never passes stdin on, so tofu would wait forever
	if ! timeout 30 tofu -chdir="${REPO_ROOT}/golden-image" console <<<"$1" | jq -er .; then
		echo "ERROR: Could not read '$1' from golden-image/ (on GitHub, setup-opentofu needs tofu_wrapper: false)." >&2
		return 1
	fi
}

# Print all golden images of an architecture (arm or x86) as a JSON array
golden_images() {
	curl -fsS --retry 3 -G -H "Authorization: Bearer ${HCLOUD_TOKEN}" \
		--data-urlencode "type=snapshot" \
		--data-urlencode "architecture=$1" \
		--data-urlencode "label_selector=role=minecraft-golden-image" \
		"https://api.hetzner.cloud/v1/images" | jq -ce '.images'
}

# Print the ID of the newest finished image with the given hash, or nothing.
# Usage: current_golden_image <architecture> <hash>
current_golden_image() {
	golden_images "$1" | jq -r --arg hash "$2" '
		map(select(.status == "available" and .labels.config_hash == $hash))
		| sort_by(.created) | last | .id // empty'
}
