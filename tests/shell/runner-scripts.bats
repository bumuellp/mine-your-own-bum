#!/usr/bin/env bats

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    MOCK_BIN="${BATS_TEST_TMPDIR}/bin"
    mkdir -p "$MOCK_BIN"
    export PATH="${MOCK_BIN}:${PATH}"

    cat <<'EOF' >"${MOCK_BIN}/sleep"
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "${MOCK_BIN}/sleep"
}

@test "verify-server-readiness rejects missing SERVER_IP, handles crashloop reset, and fails on timeout" {
    local script="${REPO_ROOT}/.github/scripts/verify-server-readiness.sh"
    local count_file="${BATS_TEST_TMPDIR}/nc_count"
    local hex_log="${BATS_TEST_TMPDIR}/slp_hex.log"

    SERVER_IP="" run "$script"
    [ "$status" -eq 1 ]
    [[ "$output" == *"SERVER_IP environment variable is required"* ]]

    cat <<'EOF' >"${MOCK_BIN}/timeout"
#!/usr/bin/env bash
shift
exec "$@"
EOF
    cat <<EOF >"${MOCK_BIN}/nc"
#!/usr/bin/env bash
cat | od -An -tx1 | tr -d ' \n' >"${hex_log}"
c="\$(cat "${count_file}" 2>/dev/null || echo 0)"
c=\$((c + 1))
echo "\$c" >"${count_file}"
case "\$c" in
1|3|4)
    printf '\x00\x05{"version":{"name":"1.21.1"},"players":{"online":0}}\n'
    ;;
2)
    printf 'not-json-half-open'
    ;;
esac
EOF
    chmod +x "${MOCK_BIN}/timeout" "${MOCK_BIN}/nc"

    # Pass -> Fail (crashloop reset) -> Pass -> Pass succeeds on attempt 4 with custom port 25570 (0x63e2)
    echo "0" >"$count_file"
    SERVER_IP="127.0.0.1" SERVER_PORT="25570" MAX_ATTEMPTS="5" RETRY_INTERVAL="0" REQUIRED_CONSECUTIVE="2" run "$script"
    [ "$status" -eq 0 ]
    [[ "$output" == *"resetting readiness counter"* ]]
    [[ "$output" == *"is ONLINE and answering SLP status pings"* ]]
    grep -q "08002f026d6363e2010100" "$hex_log"

    # Timeout exhaustion when nc always fails
    cat <<'EOF' >"${MOCK_BIN}/nc"
#!/usr/bin/env bash
cat >/dev/null
exit 1
EOF
    chmod +x "${MOCK_BIN}/nc"
    SERVER_IP="127.0.0.1" MAX_ATTEMPTS="2" RETRY_INTERVAL="0" REQUIRED_CONSECUTIVE="2" run "$script"
    [ "$status" -eq 1 ]
    [[ "$output" == *"failed to answer 2 consecutive SLP pings"* ]]
}

@test "bootstrap-volume times out with error for explicit or discovered missing block device" {
    local script="${REPO_ROOT}/iac/files/scripts/bootstrap-volume.sh"
    cat <<'EOF' >"${MOCK_BIN}/find"
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "${MOCK_BIN}/find"

    run "$script" "999999999" "${BATS_TEST_TMPDIR}/mnt"
    [ "$status" -eq 1 ]
    [[ "$output" == *"not found after 60 seconds"* ]]

    run "$script" "" "${BATS_TEST_TMPDIR}/mnt"
    [ "$status" -eq 1 ]
    [[ "$output" == *"not found after 60 seconds"* ]]
}

@test "mc-block-metadata.service adds the firewall rule once, before Docker starts" {
    local unit="${REPO_ROOT}/iac/files/systemd/mc-block-metadata.service"
    local rules="${BATS_TEST_TMPDIR}/rules"
    : >"$rules"
    cat <<EOF >"${MOCK_BIN}/iptables"
#!/usr/bin/env bash
action="\$1"; shift
case "\$action" in
-C) grep -qxF -- "\$*" "$rules" ;;
-I) echo "\$*" >>"$rules" ;;
esac
EOF
    chmod +x "${MOCK_BIN}/iptables"

    grep -qx 'Before=docker.service' "$unit"
    local command
    command="$(sed -n "s/^ExecStart=\/bin\/sh -c '\(.*\)'$/\1/p" "$unit")"
    [ -n "$command" ]
    sh -c "$command"
    sh -c "$command"
    [ "$(cat "$rules")" = "DOCKER-USER -d 169.254.169.254/32 -j DROP" ]
}

@test "containers never start without the metadata block" {
    # After a reboot
    grep -qx 'RequiredBy=docker.service' "${REPO_ROOT}/iac/files/systemd/mc-block-metadata.service"

    # On the first boot, where Docker already runs before cloud-init
    local template="${REPO_ROOT}/iac/templates/cloud-init.yaml.tftpl"
    local starts
    starts="$(grep 'docker compose up' "$template")"
    [ -n "$starts" ]
    ! grep -v -- '- systemctl is-active --quiet mc-block-metadata.service && ' <<<"$starts" || false
}
