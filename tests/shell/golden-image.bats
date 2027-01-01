#!/usr/bin/env bats

setup_file() {
    # Download the shared module once. setup copies it for every test
    tofu -chdir="${BATS_TEST_DIRNAME}/../../golden-image" init -input=false
}

setup() {
    SOURCE_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    export REPO_ROOT="${BATS_TEST_TMPDIR}/repo"
    mkdir -p "${REPO_ROOT}/.github" "${REPO_ROOT}/config" "${REPO_ROOT}/bin"
    cp -R "${SOURCE_ROOT}/.github/scripts" "${REPO_ROOT}/.github/"
    cp -R "${SOURCE_ROOT}/scripts" "${SOURCE_ROOT}/packer" "${SOURCE_ROOT}/golden-image" "${REPO_ROOT}/"
    SETTINGS="${REPO_ROOT}/config/settings.yaml"
    cat <<'EOF' >"$SETTINGS"
server:
  server_type: "cax21"
  fallback_server_types: ["cx33"]
  location: "fsn1"
  keyboard_layout: "us"
  use_golden_image: true
  ssh_keys: ["key"]
minecraft:
  modrinth_modpack: "pack:beta"
containers:
  minecraft_server: "itzg/minecraft-server:1"  # renovate: comment
  backup: 'itzg/mc-backup:1'
  mc_agent: ""
packer:
  arm_builder: "cax11"
EOF
    source "${REPO_ROOT}/scripts/lib/golden-image.sh"

    # Fake Hetzner API. $IMAGES: "<id>:<architecture>:<hash>:<status> ...", oldest first
    export IMAGES="" DELETED="${BATS_TEST_TMPDIR}/deleted"
    export GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output" HCLOUD_TOKEN="token"
    : >"$DELETED"
    cat <<'EOF' >"${REPO_ROOT}/bin/curl"
#!/usr/bin/env bash
[ "${IMAGES_API_DOWN:-false}" = "false" ] || [[ "$*" != */v1/images* ]] || exit 22
case "$*" in
*DELETE*/v1/images/*) echo "$*" | sed "s|.*/||" >>"$DELETED" ;;
*/v1/images)
    [[ "$*" == *label_selector=role=minecraft-golden-image* ]] || exit 2
    arch="$(grep -oE 'architecture=(arm|x86)' <<<"$*" | cut -d= -f2)"
    tr ' ' '\n' <<<"$IMAGES" | jq -Rn --arg arch "$arch" '{images: [inputs | split(":") | select(.[1] == $arch)
        | {id: (.[0] | tonumber), created: .[0], status: .[3], labels: {config_hash: .[2]}}]}'
    ;;
*server_types?name=cax21) echo '{"server_types":[{"architecture":"arm","locations":[{"name":"fsn1","available":true}]}]}' ;;
*server_types?name=cx33) echo '{"server_types":[{"architecture":"x86","locations":[{"name":"fsn1","available":true}]}]}' ;;
*/v1/ssh_keys) echo '{"ssh_keys":[{"id":1,"name":"key"}]}' ;;
*/v1/servers) echo 200 ;;
esac
EOF
    chmod +x "${REPO_ROOT}/bin/curl"
    export PATH="${REPO_ROOT}/bin:${PATH}"
}

hash() {
    golden_image_value module.image.hash
}

expect_architectures() {
    : >"$GITHUB_OUTPUT"
    "${REPO_ROOT}/.github/scripts/golden-images-to-build.sh"
    [ "$(cat "$GITHUB_OUTPUT")" = "architectures=$1" ]
}

run_preflight() {
    run bash -c "SETTINGS_FILE='${SETTINGS}'; SECRETS_FILE=secrets; DECRYPTED='hcloud_token: tok'; ALL_OK=0; unset GITHUB_ENV; source '${REPO_ROOT}/scripts/lib/common.sh'; source '${REPO_ROOT}/scripts/preflight.d/10-hetzner.sh'; exit \$ALL_OK"
}

@test "golden image hash changes with everything that reaches the image" {
    local before
    before="$(hash)"
    [[ "$before" =~ ^[0-9a-f]{16}$ ]]

    cp "$SETTINGS" "${BATS_TEST_TMPDIR}/settings.bak"
    for change in 's/minecraft-server:1/minecraft-server:2/' 's/"us"/"de"/' 's/^containers:/&\n  new_sidecar: "example\/new:1"/'; do
        sed -i "$change" "$SETTINGS"
        [ "$(hash)" != "$before" ]
        cp "${BATS_TEST_TMPDIR}/settings.bak" "$SETTINGS"
    done

    echo "echo new" >"${REPO_ROOT}/packer/provision.sh"
    [ "$(hash)" != "$before" ]
}

@test "golden image hash ignores other settings" {
    local before
    before="$(hash)"
    sed -i 's/pack:beta/pack:2.0/; s/# renovate: comment/# other/; s/"cax11"/["cax11", "cax21"]/' "$SETTINGS"
    [ "$(hash)" = "$before" ]
}

@test "Packer gets every image setting from the golden-image module" {
    local inputs variables
    inputs="$(golden_image_value 'jsonencode(module.image.packer_variables)')"
    [ "$(jq -c .container_images <<<"$inputs")" = '["itzg/mc-backup:1","itzg/minecraft-server:1"]' ]
    [ "$(jq -r .config_hash <<<"$inputs")" = "$(hash)" ]

    # The other variables only decide where to build. Don't add image settings to
    # this list: they belong into the module, or outdated images look current.
    variables="$(sed -nE 's/^variable "([a-z_0-9]+)".*/\1/p' "${REPO_ROOT}/packer/minecraft.pkr.hcl" | sort)"
    [ "$variables" = "$({ jq -r 'keys[]' <<<"$inputs"; printf '%s\n' hcloud_token server_type architecture location; } | sort)" ]

    # Without a default, a forgotten image setting stops the build
    for name in $(jq -r 'keys[]' <<<"$inputs"); do
        [ "$(sed -n "/^variable \"${name}\"/,/^}/p" "${REPO_ROOT}/packer/minecraft.pkr.hcl" | grep -c default)" -eq 0 ]
    done
}

@test "the example and the current settings have a golden image hash" {
    cp "${SOURCE_ROOT}/config/settings.example.yaml" "${REPO_ROOT}/config/"
    if [ -f "${SOURCE_ROOT}/config/settings.yaml" ]; then
        cp "${SOURCE_ROOT}/config/settings.yaml" "$SETTINGS"
        [[ "$(hash)" =~ ^[0-9a-f]{16}$ ]]
    fi
    rm -f "$SETTINGS"
    [[ "$(hash)" =~ ^[0-9a-f]{16}$ ]]
}

@test "a missing image setting is reported" {
    sed -i '/keyboard_layout/d' "$SETTINGS"
    run golden_image_value module.image.hash
    [ "$status" -ne 0 ]
    [[ "$output" == *"Could not read 'module.image.hash'"* ]]
}

@test "a failed download of the shared module is reported" {
    printf '#!/usr/bin/env bash\necho "no network" >&2\nexit 1\n' >"${REPO_ROOT}/bin/tofu"
    chmod +x "${REPO_ROOT}/bin/tofu"
    run golden_image_value module.image.hash
    [ "$status" -ne 0 ]
    [[ "$output" == *"no network"*"Could not prepare golden-image/"* ]]
}

@test "workflows that read the module turn off the OpenTofu wrapper" {
    local found=0 workflow
    for workflow in $(grep -lE 'golden-image\.sh|golden-images-to-build|scripts/preflight\.sh' "${SOURCE_ROOT}"/.github/workflows/*.yml); do
        found=$((found + 1))
        [ "$(grep -c 'uses: opentofu/setup-opentofu' "$workflow")" -eq "$(grep -c 'tofu_wrapper: false' "$workflow")" ]
    done
    [ "$found" -ge 2 ]
}

@test "golden-images-to-build lists architectures without a finished image for the config" {
    local hash
    hash="$(hash)"
    IMAGES="1:arm:0123456789abcdef:available 2:x86:${hash}:available" expect_architectures '["arm"]'
    IMAGES="1:arm:${hash}:creating 2:x86:${hash}:available" expect_architectures '["arm"]'
    IMAGES="1:arm:${hash}:available 2:x86:${hash}:available" expect_architectures '[]'
    FORCE=true IMAGES="1:arm:${hash}:available 2:x86:${hash}:available" expect_architectures '["arm","x86"]'
}

@test "delete-outdated-golden-images keeps the newest current image" {
    local hash
    hash="$(hash)"
    IMAGES="1:arm::available 2:arm:${hash}:available 3:arm:${hash}:available 4:arm:0123456789abcdef:available 5:arm:${hash}:creating 6:x86:${hash}:available 7:x86::available" \
        "${REPO_ROOT}/.github/scripts/delete-outdated-golden-images.sh" arm
    [ "$(sort "$DELETED" | xargs)" = "1 2 4" ]
}

@test "delete-outdated-golden-images deletes nothing without a current image" {
    IMAGES="1:arm:0123456789abcdef:available 2:arm:$(hash):creating" "${REPO_ROOT}/.github/scripts/delete-outdated-golden-images.sh" arm x86
    [ ! -s "$DELETED" ]
}

@test "golden image scripts stop when the Hetzner API fails" {
    export IMAGES_API_DOWN=true
    run "${REPO_ROOT}/.github/scripts/golden-images-to-build.sh"
    [ "$status" -ne 0 ]
    [ ! -s "$GITHUB_OUTPUT" ]
    run "${REPO_ROOT}/.github/scripts/delete-outdated-golden-images.sh" arm
    [ "$status" -ne 0 ]
    [ ! -s "$DELETED" ]

    run_preflight
    [ "$status" -eq 1 ]
    [[ "$output" == *"Could not list the snapshots"* ]]
}

@test "server start skips outdated golden images" {
    local hash
    hash="$(hash)"

    IMAGES="1:arm:${hash}:available 2:x86:${hash}:available" run_preflight
    [ "$status" -eq 0 ]
    [[ "$output" == *"Primary model 'cax21' (arm) is available"* ]]

    IMAGES="1:arm:0123456789abcdef:available 2:x86:${hash}:available" run_preflight
    [ "$status" -eq 0 ]
    [[ "$output" == *"fallback selected 'cx33' (x86)"* ]]
    [[ "$output" == *"Snapshot for the current config (x86) verified"* ]]

    IMAGES="1:arm:0123456789abcdef:available" run_preflight
    [ "$status" -eq 0 ]
    [[ "$output" == *"Primary model 'cax21' (arm) is available"* ]]
    [[ "$output" == *"falling back to base 'docker-ce'"* ]]
}
