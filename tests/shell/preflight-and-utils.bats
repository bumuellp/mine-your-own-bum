#!/usr/bin/env bats

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"

    export SETTINGS_FILE="${BATS_TEST_TMPDIR}/settings.yaml"
    export SECRETS_FILE="${BATS_TEST_TMPDIR}/secrets.yaml"
    export ALL_OK=0

    MOCK_BIN="${BATS_TEST_TMPDIR}/bin"
    mkdir -p "$MOCK_BIN"
    export PATH="${MOCK_BIN}:${PATH}"

    cat <<'EOF' >"${MOCK_BIN}/sleep"
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "${MOCK_BIN}/sleep"
}

@test "50-server validates keyboard_layout, volume bounds, idle_timeout, and container images" {
    DECRYPTED=""
    cat <<'EOF' >"$SETTINGS_FILE"
server:
  keyboard_layout: ""
  volume_size_gb: "abc"
  always_on: false
  idle_timeout_minutes: "soon"
containers:
  minecraft_server: ""
  backup: ""
EOF
    run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${REPO_ROOT}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/50-server.sh'; exit \$ALL_OK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"keyboard_layout"* ]]
    [[ "$output" == *"integer >= 10"* ]]
    [[ "$output" == *"integer >= 1"* ]]
    [[ "$output" == *"Container Images"* ]]

    cat <<'EOF' >"$SETTINGS_FILE"
server:
  keyboard_layout: "de"
  volume_size_gb: 10
  always_on: true
  idle_timeout_minutes: 0
containers:
  minecraft_server: "itzg/minecraft-server:latest"
  backup: "itzg/mc-backup:latest"
EOF
    run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${REPO_ROOT}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/50-server.sh'; exit \$ALL_OK"
    [ "$status" -eq 0 ]
}
