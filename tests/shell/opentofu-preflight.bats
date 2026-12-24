#!/usr/bin/env bats

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    # shellcheck source=scripts/lib/common.sh
    source "${REPO_ROOT}/scripts/lib/common.sh"

    export SETTINGS_FILE="${BATS_TEST_TMPDIR}/settings.yaml"
    export SECRETS_FILE="${BATS_TEST_TMPDIR}/secrets.yaml"
    export ALL_OK=0
}

@test "40-opentofu reuses initialized backend and preserves iac/.terraform and lock file" {
    local fake_repo="${BATS_TEST_TMPDIR}/repo_init"
    local mock_bin="${BATS_TEST_TMPDIR}/bin_init"
    local tofu_log="${BATS_TEST_TMPDIR}/tofu_init.log"
    mkdir -p "${fake_repo}/iac/.terraform" "${mock_bin}"
    echo '{"backend":{"type":"s3"}}' >"${fake_repo}/iac/.terraform/terraform.tfstate"
    echo '# lock' >"${fake_repo}/iac/.terraform.lock.hcl"
    cat <<'EOF' >"${fake_repo}/iac/versions.tf"
terraform {
  backend "s3" {
    key = "mine-your-own-bum/terraform.tfstate"
  }
}
EOF
    cat <<EOF >"${mock_bin}/tofu"
#!/usr/bin/env bash
echo "\$*" >>"${tofu_log}"
if [ "\$1" = "init" ]; then
    echo "unexpected tofu init" >&2
    exit 99
fi
exit 0
EOF
    chmod +x "${mock_bin}/tofu"
    export PATH="${mock_bin}:${PATH}"
    export DECRYPTED='s3_bucket: "state-b"
s3_endpoint: "https://example.invalid"
s3_access_key: "ak"
s3_secret_key: "sk"
state_encryption_passphrase: "valid-passphrase-16chars"'

    run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${fake_repo}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/40-opentofu.sh'; exit \$ALL_OK"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Reusing initialized OpenTofu backend"* ]]
    ! grep -q '^init' "$tofu_log" || false
    grep -q '^state pull$' "$tofu_log"
    grep -q '^validate$' "$tofu_log"
    [ -f "${fake_repo}/iac/.terraform/terraform.tfstate" ]
    [ -f "${fake_repo}/iac/.terraform.lock.hcl" ]
}

@test "40-opentofu initializes in isolated TF_DATA_DIR when uninitialized and cleans up" {
    local fake_repo="${BATS_TEST_TMPDIR}/repo_uninit"
    local mock_bin="${BATS_TEST_TMPDIR}/bin_uninit"
    local tofu_log="${BATS_TEST_TMPDIR}/tofu_uninit.log"
    local data_dir_file="${BATS_TEST_TMPDIR}/tf_data_dir"
    mkdir -p "${fake_repo}/iac" "${mock_bin}"
    cat <<'EOF' >"${fake_repo}/iac/versions.tf"
terraform {
  backend "s3" {
    key = "mine-your-own-bum/terraform.tfstate"
  }
}
EOF
    cat <<EOF >"${mock_bin}/tofu"
#!/usr/bin/env bash
[ -n "\${TF_DATA_DIR:-}" ] || exit 98
[ "\${TF_DATA_DIR}" != "${fake_repo}/iac/.terraform" ] || exit 97
echo "\${TF_DATA_DIR}" >"${data_dir_file}"
echo "\$*" >>"${tofu_log}"
if [ "\$1" = "init" ]; then
    touch "${fake_repo}/iac/.terraform.lock.hcl"
fi
exit 0
EOF
    chmod +x "${mock_bin}/tofu"
    export PATH="${mock_bin}:${PATH}"
    export DECRYPTED='s3_bucket: "state-b"
s3_endpoint: "https://example.invalid"
s3_access_key: "ak"
s3_secret_key: "sk"
state_encryption_passphrase: "valid-passphrase-16chars"'

    run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${fake_repo}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/40-opentofu.sh'; exit \$ALL_OK"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Connected and authenticated successfully"* ]]
    grep -q '^init ' "$tofu_log"
    grep -q '^state pull$' "$tofu_log"
    grep -q '^validate$' "$tofu_log"
    [ ! -e "${fake_repo}/iac/.terraform" ]
    [ ! -e "${fake_repo}/iac/.terraform.lock.hcl" ]
    local recorded_dir
    recorded_dir="$(cat "$data_dir_file")"
    [ -n "$recorded_dir" ]
    [ ! -e "$recorded_dir" ]
}

@test "40-opentofu handles missing S3 params, state pull/validate failures, and preserves pre-existing lock file" {
    local fake_repo="${BATS_TEST_TMPDIR}/repo_40_edge"
    local mock_bin="${BATS_TEST_TMPDIR}/bin_40_edge"
    local tofu_log="${BATS_TEST_TMPDIR}/tofu_40_edge.log"
    local data_dir_file="${BATS_TEST_TMPDIR}/tf_data_dir_edge"
    mkdir -p "${fake_repo}/iac" "${mock_bin}"
    cat <<'EOF' >"${fake_repo}/iac/versions.tf"
terraform {}
EOF
    cat <<EOF >"${mock_bin}/tofu"
#!/usr/bin/env bash
echo "\$*" >>"${tofu_log}"
if [ -n "\${TF_DATA_DIR:-}" ]; then
    echo "\${TF_DATA_DIR}" >"${data_dir_file}"
fi
case "\$1" in
init)
    exit "\${MOCK_INIT_RC:-0}"
    ;;
state)
    exit "\${MOCK_PULL_RC:-0}"
    ;;
validate)
    if [ "\${MOCK_VALIDATE_RC:-0}" -ne 0 ]; then
        echo "Error: Simulated syntax error in main.tf" >&2
        exit "\${MOCK_VALIDATE_RC}"
    fi
    exit 0
    ;;
esac
EOF
    chmod +x "${mock_bin}/tofu"
    export PATH="${mock_bin}:${PATH}"

    # 1. Missing S3 parameter aborts without calling tofu
    export DECRYPTED='s3_bucket: ""
s3_endpoint: "https://example.invalid"
s3_access_key: "ak"
s3_secret_key: "sk"
state_encryption_passphrase: "valid-passphrase-16chars"'
    run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${fake_repo}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/40-opentofu.sh'; exit \$ALL_OK"
    [ "$status" -eq 1 ]
    [ ! -s "$tofu_log" ]

    export DECRYPTED='s3_bucket: "state-b"
s3_endpoint: "https://example.invalid"
s3_access_key: "ak"
s3_secret_key: "sk"
state_encryption_passphrase: "valid-passphrase-16chars"'

    # 2. Uninitialized with pre-existing lock file & init failure: preserves lock file & cleans TF_DATA_DIR
    echo "# preexisting" >"${fake_repo}/iac/.terraform.lock.hcl"
    MOCK_INIT_RC=1 run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${fake_repo}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/40-opentofu.sh'; exit \$ALL_OK"
    [ "$status" -eq 1 ]
    [ -f "${fake_repo}/iac/.terraform.lock.hcl" ]
    [ "$(cat "${fake_repo}/iac/.terraform.lock.hcl")" = "# preexisting" ]
    [ ! -e "$(cat "$data_dir_file")" ]

    # 3. Initialized backend: state pull failure still runs validate, validate failure prints error
    mkdir -p "${fake_repo}/iac/.terraform"
    echo '{}' >"${fake_repo}/iac/.terraform/terraform.tfstate"
    : >"$tofu_log"
    MOCK_PULL_RC=1 MOCK_VALIDATE_RC=1 run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${fake_repo}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/40-opentofu.sh'; exit \$ALL_OK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Failed to decrypt remote state"* ]]
    [[ "$output" == *"Simulated syntax error in main.tf"* ]]
    grep -q '^state pull$' "$tofu_log"
    grep -q '^validate$' "$tofu_log"
}
