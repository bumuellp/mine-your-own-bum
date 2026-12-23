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

@test "preflight.sh runs all modules in order, continues past failure, and returns aggregate exit code" {
    local repo="${BATS_TEST_TMPDIR}/pf_repo"
    mkdir -p "${repo}/scripts/preflight.d" "${repo}/scripts/lib" "${repo}/config"
    cp "${REPO_ROOT}/scripts/preflight.sh" "${repo}/scripts/"
    cp "${REPO_ROOT}/scripts/lib/common.sh" "${repo}/scripts/lib/"
    echo "server:" >"${repo}/config/settings.yaml"
    echo "hcloud_token: tok" >"${repo}/config/secrets.yaml"

    printf 'echo "MOD_10"\n' >"${repo}/scripts/preflight.d/10-pass.sh"
    printf 'echo "MOD_20"\n' >"${repo}/scripts/preflight.d/20-cond.sh"
    printf 'echo "MOD_30"\n' >"${repo}/scripts/preflight.d/30-after.sh"

    run "${repo}/scripts/preflight.sh"
    [ "$status" -eq 0 ]
    [[ "$output" == *"All pre-flight checks passed"* ]]

    printf 'echo "MOD_20_FAIL"\nALL_OK=1\n' >"${repo}/scripts/preflight.d/20-cond.sh"
    run "${repo}/scripts/preflight.sh"
    [ "$status" -eq 1 ]
    [[ "$output" == *"MOD_10"* ]]
    [[ "$output" == *"MOD_20_FAIL"* ]]
    [[ "$output" == *"MOD_30"* ]]
    [[ "$output" == *"One or more pre-flight checks failed"* ]]
}

@test "20-credentials validates passphrase, console password, always_on skip, and PAT_WATCHDOG check" {
    export CURL_LOG="${BATS_TEST_TMPDIR}/cred_curl.log"
    : >"$CURL_LOG"
    cat <<'EOF' >"${MOCK_BIN}/curl"
#!/usr/bin/env bash
echo "$*" >>"$CURL_LOG"
echo "${MOCK_PAT_HTTP:-200}"
EOF
    cat <<'EOF' >"${MOCK_BIN}/git"
#!/usr/bin/env bash
echo "git@github.com:owner/repo.git"
EOF
    chmod +x "${MOCK_BIN}/curl" "${MOCK_BIN}/git"

    local fake_repo="${BATS_TEST_TMPDIR}/cred_repo"
    mkdir -p "$fake_repo"
    echo "2026-03-10" >"${fake_repo}/.github-api-version"

    printf 'server:\n  always_on: true\n' >"$SETTINGS_FILE"
    export DECRYPTED='state_encryption_passphrase: "short"
console_password: "CHANGE_ME"'
    run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${fake_repo}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/20-credentials.sh'; exit \$ALL_OK"
    [ "$status" -eq 1 ]

    export DECRYPTED='state_encryption_passphrase: "valid-passphrase-16chars"
console_password: "real-console-password"'
    run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${fake_repo}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/20-credentials.sh'; exit \$ALL_OK"
    [ "$status" -eq 0 ]
    [ ! -s "$CURL_LOG" ]

    # always_on=false checks PAT_WATCHDOG via git remote fallback
    printf 'server:\n  always_on: false\n' >"$SETTINGS_FILE"
    GITHUB_REPOSITORY="" PAT_WATCHDOG="pat_override" MOCK_PAT_HTTP=200 run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${fake_repo}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/20-credentials.sh'; exit \$ALL_OK"
    [ "$status" -eq 0 ]
    grep -q "repos/owner/repo/actions/workflows/server-stop.yml" "$CURL_LOG"
    grep -q "Authorization: Bearer pat_override" "$CURL_LOG"

    GITHUB_REPOSITORY="owner/repo" PAT_WATCHDOG="pat_bad" MOCK_PAT_HTTP=403 run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${fake_repo}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/20-credentials.sh'; exit \$ALL_OK"
    [ "$status" -eq 1 ]
}

@test "30-dns validates disabled DNS, IONOS dot check, and IONOS/deSEC/Hetzner API responses" {
    export CURL_LOG="${BATS_TEST_TMPDIR}/dns_curl.log"
    : >"$CURL_LOG"
    cat <<'EOF' >"${MOCK_BIN}/curl"
#!/usr/bin/env bash
echo "$*" >>"$CURL_LOG"
printf '%s\n%s\n' "${MOCK_DNS_BODY:-[]}" "${MOCK_DNS_HTTP:-200}"
EOF
    chmod +x "${MOCK_BIN}/curl"

    # Disabled skips curl
    printf 'dns:\n  enabled: false\n  provider: "ionos"\n  domain: "ex.de"\n' >"$SETTINGS_FILE"
    export DECRYPTED=""
    run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${REPO_ROOT}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/30-dns.sh'; exit \$ALL_OK"
    [ "$status" -eq 0 ]
    [ ! -s "$CURL_LOG" ]

    # IONOS without dot in token fails before API call
    printf 'dns:\n  enabled: true\n  provider: "ionos"\n  domain: "ex.de"\n' >"$SETTINGS_FILE"
    export DECRYPTED='dns_token: "no_dot_token"'
    run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${REPO_ROOT}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/30-dns.sh'; exit \$ALL_OK"
    [ "$status" -eq 1 ]
    [ ! -s "$CURL_LOG" ]

    # IONOS 200 match passes, 200 miss fails
    export DECRYPTED='dns_token: "prefix.secret"'
    MOCK_DNS_HTTP=200 MOCK_DNS_BODY='[{"name":"ex.de"}]' run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${REPO_ROOT}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/30-dns.sh'; exit \$ALL_OK"
    [ "$status" -eq 0 ]
    MOCK_DNS_HTTP=200 MOCK_DNS_BODY='[{"name":"other.de"}]' run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${REPO_ROOT}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/30-dns.sh'; exit \$ALL_OK"
    [ "$status" -eq 1 ]

    # deSEC and Hetzner 200 match pass, 401 fails
    printf 'dns:\n  enabled: true\n  provider: "desec"\n  domain: "ex.de"\n' >"$SETTINGS_FILE"
    MOCK_DNS_HTTP=200 MOCK_DNS_BODY='[{"name":"ex.de"}]' run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${REPO_ROOT}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/30-dns.sh'; exit \$ALL_OK"
    [ "$status" -eq 0 ]

    printf 'dns:\n  enabled: true\n  provider: "hetzner"\n  domain: "ex.de"\n' >"$SETTINGS_FILE"
    MOCK_DNS_HTTP=200 MOCK_DNS_BODY='{"zones":[{"name":"ex.de"}]}' run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${REPO_ROOT}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/30-dns.sh'; exit \$ALL_OK"
    [ "$status" -eq 0 ]
    MOCK_DNS_HTTP=401 MOCK_DNS_BODY='{"error":"unauth"}' run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${REPO_ROOT}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/30-dns.sh'; exit \$ALL_OK"
    [ "$status" -eq 1 ]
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

@test "60-minecraft validates CurseForge key, Bedrock whitelist, Modrinth channels, and JVM RAM guard" {
    cat <<'EOF' >"${MOCK_BIN}/curl"
#!/usr/bin/env bash
out_file=""
args=("$@")
for ((i=0; i<${#args[@]}; i++)); do
    if [ "${args[$i]}" = "-o" ]; then
        out_file="${args[$((i+1))]}"
    fi
done
url="${args[$((${#args[@]}-1))]}"
if [[ "$url" == *"/v1/server_types"* ]]; then
    echo '{"server_types":[{"memory":8}]}'
    exit 0
fi
if [ -n "$out_file" ]; then
    if [[ "$url" == *"/project/missing-mod/version"* ]]; then
        echo "404"
        exit 0
    fi
    if [[ "$url" == *"/project/beta-only/version"* ]]; then
        echo '[{"id":"v1","version_number":"1.0-beta","version_type":"beta"}]' >"$out_file"
    else
        echo '[{"id":"v1","version_number":"1.0","version_type":"release"}]' >"$out_file"
    fi
    echo "200"
fi
EOF
    chmod +x "${MOCK_BIN}/curl"

    # 1. Invalid online_mode, missing cf_api_key, Bedrock .Gamertag, unversioned geyser, and 6G OOM on 8GB host
    cat <<'EOF' >"$SETTINGS_FILE"
server:
  server_type: "cpx32"
minecraft:
  version: "1.21.1"
  jvm_memory: "6G"
  online_mode: "maybe"
  enforce_secure_profile: "yes"
  whitelist_enabled: true
  whitelist:
    - ".BadBedrock"
  modrinth_projects:
    - "geyser"
  curseforge_projects:
    - "projecte"
EOF
    export DECRYPTED='hcloud_token: "real_tok"
cf_api_key: "CHANGE_ME"'
    run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${REPO_ROOT}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/60-minecraft.sh'; exit \$ALL_OK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Minecraft CurseForge"* ]]
    [[ "$output" == *"Floodgate UUID"* ]]
    [[ "$output" == *"geyser:beta"* ]]
    [[ "$output" == *"risks Linux/cgroup OOM kills"* ]]

    # 2. Modrinth channel mismatch (release requested for beta-only mod) & 404
    cat <<'EOF' >"$SETTINGS_FILE"
server:
  server_type: "cpx32"
minecraft:
  version: "1.21.1"
  jvm_memory: "5120M"
  online_mode: true
  enforce_secure_profile: true
  whitelist_enabled: true
  whitelist:
    - "00000000-0000-0000-0009-01f2e789ba07"
  modrinth_projects:
    - "beta-only"
    - "missing-mod"
EOF
    export DECRYPTED='hcloud_token: "real_tok"'
    PREFLIGHT_SKIP_MODRINTH_API=false run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${REPO_ROOT}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/60-minecraft.sh'; exit \$ALL_OK"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Use 'beta-only:beta'"* ]]
    [[ "$output" == *"not found on Modrinth"* ]]

    # 3. Valid boundary 5120M + beta-only:beta passes
    sed -i 's/- "beta-only"/- "beta-only:beta"/' "$SETTINGS_FILE"
    sed -i '/missing-mod/d' "$SETTINGS_FILE"
    PREFLIGHT_SKIP_MODRINTH_API=false run bash -c "source '${REPO_ROOT}/scripts/lib/common.sh'; REPO_ROOT='${REPO_ROOT}'; SETTINGS_FILE='${SETTINGS_FILE}'; SECRETS_FILE='${SECRETS_FILE}'; ALL_OK=0; source '${REPO_ROOT}/scripts/preflight.d/60-minecraft.sh'; exit \$ALL_OK"
    [ "$status" -eq 0 ]
}

@test "resolve-modrinth-sides classifies mods, resolves modpack loader, handles API failure, and formats github-output" {
    cat <<'EOF' >"${MOCK_BIN}/curl"
#!/usr/bin/env bash
out_file=""
args=("$@")
for ((i=0; i<${#args[@]}; i++)); do
    if [ "${args[$i]}" = "-o" ]; then
        out_file="${args[$((i+1))]}"
    fi
done
url="${args[$((${#args[@]}-1))]}"
if [ -n "$out_file" ]; then
    if [ "${MOCK_MR_FAIL:-false}" = "true" ]; then
        echo "503"
        exit 0
    fi
    if [[ "$url" == *"/v2/projects"* ]]; then
        echo '[{"id":"id1","slug":"req-mod","client_side":"required"},{"id":"id2","slug":"opt-mod","client_side":"optional"},{"id":"id3","slug":"srv-mod","client_side":"unsupported"}]' >"$out_file"
    elif [[ "$url" == *"/v2/project/my-pack/version"* ]]; then
        echo '[{"version_type":"beta","loaders":["neoforge"]},{"version_type":"release","loaders":["fabric"]}]' >"$out_file"
    fi
    echo "200"
fi
EOF
    chmod +x "${MOCK_BIN}/curl"

    cat <<'EOF' >"$SETTINGS_FILE"
minecraft:
  server_type: "MODRINTH"
  version: "1.21.1"
  modrinth_modpack: "my-pack:beta"
  modrinth_projects:
    - "req-mod:1.0"
    - "opt-mod"
    - "srv-mod:beta"
EOF

    export GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/mr_out"
    : >"$GITHUB_OUTPUT"
    run "${REPO_ROOT}/scripts/resolve-modrinth-sides.sh" --github-output
    [ "$status" -eq 0 ]
    grep -q '^client_required_mods=req-mod:1.0$' "$GITHUB_OUTPUT"
    grep -q '^client_optional_mods=opt-mod$' "$GITHUB_OUTPUT"
    grep -q '^server_only_mods=srv-mod:beta$' "$GITHUB_OUTPUT"
    grep -q '^modloader=neoforge$' "$GITHUB_OUTPUT"

    # API failure degrades gracefully: all mods become CLIENT_REQUIRED & modloader falls back to server_type
    MOCK_MR_FAIL="true" run "${REPO_ROOT}/scripts/resolve-modrinth-sides.sh"
    [ "$status" -eq 0 ]
    [[ "$output" == *"CLIENT_REQUIRED_MODS=req-mod:1.0,opt-mod,srv-mod:beta"* ]]
    [[ "$output" == *"MC_MODLOADER=modrinth"* ]]
}

@test "get-bedrock-uuid validates args, URI-encodes gamertag, handles errors, and formats 64-bit XUID" {
    export CURL_LOG="${BATS_TEST_TMPDIR}/bedrock_curl.log"
    : >"$CURL_LOG"
    cat <<'EOF' >"${MOCK_BIN}/curl"
#!/usr/bin/env bash
echo "$*" >>"$CURL_LOG"
if [ "${MOCK_BEDROCK_FAIL:-false}" = "true" ]; then
    exit 22
fi
if [ -n "${MOCK_BEDROCK_RESP:-}" ]; then
    echo "$MOCK_BEDROCK_RESP"
else
    echo '{"xuid":2535461234567890}'
fi
EOF
    chmod +x "${MOCK_BIN}/curl"

    run "${REPO_ROOT}/scripts/get-bedrock-uuid.sh"
    [ "$status" -eq 1 ]
    [[ "$output" == *"Usage:"* ]]

    MOCK_BEDROCK_FAIL="true" run "${REPO_ROOT}/scripts/get-bedrock-uuid.sh" ".TestPlayer"
    [ "$status" -eq 1 ]

    MOCK_BEDROCK_RESP='{}' run "${REPO_ROOT}/scripts/get-bedrock-uuid.sh" ".TestPlayer"
    [ "$status" -eq 1 ]

    run "${REPO_ROOT}/scripts/get-bedrock-uuid.sh" ".My Gamer"
    [ "$status" -eq 0 ]
    grep -q "xuid/My%20Gamer" "$CURL_LOG"
    [[ "$output" == *"00000000-0000-0000-0009-01fd123a6ad2"* ]]

    MOCK_BEDROCK_RESP='{"xuid":1}' run "${REPO_ROOT}/scripts/get-bedrock-uuid.sh" "One"
    [ "$status" -eq 0 ]
    [[ "$output" == *"00000000-0000-0000-0000-000000000001"* ]]
}
