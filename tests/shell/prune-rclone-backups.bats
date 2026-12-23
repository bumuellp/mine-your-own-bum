#!/usr/bin/env bats

setup() {
    REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
    PRUNE_SCRIPT="${REPO_ROOT}/iac/files/scripts/prune-rclone-backups.sh"

    MOCK_BIN="${BATS_TEST_TMPDIR}/bin"
    mkdir -p "$MOCK_BIN"
    export PATH="${MOCK_BIN}:${PATH}"

    export RCLONE_CALLS="${BATS_TEST_TMPDIR}/rclone_calls.log"
    export MOCK_LSF_OUTPUT="${BATS_TEST_TMPDIR}/lsf_output.txt"
    : >"$RCLONE_CALLS"
    : >"$MOCK_LSF_OUTPUT"

    cat <<'EOF' >"${MOCK_BIN}/rclone"
#!/usr/bin/env bash
echo "$*" >>"$RCLONE_CALLS"
if [ "$1" = "lsf" ]; then
    cat "$MOCK_LSF_OUTPUT"
elif [ "$1" = "deletefile" ]; then
    exit "${MOCK_DELETE_EXIT:-0}"
fi
exit 0
EOF
    chmod +x "${MOCK_BIN}/rclone"

    export RCLONE_REMOTE="backup"
    export RCLONE_DEST_DIR="my-bucket/minecraft-backups"
    export BACKUP_RETENTION_COUNT="3"
    export BACKUP_NAME="world"
}

@test "prune-rclone-backups skips pruning when backup_status ($1) is non-zero" {
    cat <<'EOF' >"$MOCK_LSF_OUTPUT"
world-20261101-120000.tar.zst
world-20261102-120000.tar.zst
world-20261103-120000.tar.zst
world-20261104-120000.tar.zst
EOF

    run "$PRUNE_SCRIPT" 1
    [ "$status" -eq 0 ]
    [[ "$output" == *"skipping remote rclone prune"* ]]
    [ ! -s "$RCLONE_CALLS" ]
}

@test "prune-rclone-backups deletes only backups older than BACKUP_RETENTION_COUNT" {
    cat <<'EOF' >"$MOCK_LSF_OUTPUT"
world-20261101-120000.tar.zst
world-20261102-120000.tar.zst
world-20261103-120000.tar.zst
world-20261104-120000.tar.zst
world-20261105-120000.tar.zst
unrelated-file.txt
EOF

    run "$PRUNE_SCRIPT" 0
    [ "$status" -eq 0 ]

    grep -q "deletefile backup:my-bucket/minecraft-backups/world-20261102-120000.tar.zst" "$RCLONE_CALLS"
    grep -q "deletefile backup:my-bucket/minecraft-backups/world-20261101-120000.tar.zst" "$RCLONE_CALLS"
    ! grep -q "world-20261105-120000.tar.zst" "$RCLONE_CALLS" || false
    ! grep -q "world-20261104-120000.tar.zst" "$RCLONE_CALLS" || false
    ! grep -q "world-20261103-120000.tar.zst" "$RCLONE_CALLS" || false
    ! grep -q "unrelated-file.txt" "$RCLONE_CALLS" || false
}

@test "prune-rclone-backups does not delete when backup count is within retention limit" {
    cat <<'EOF' >"$MOCK_LSF_OUTPUT"
world-20261104-120000.tar.zst
world-20261105-120000.tar.zst
EOF

    run "$PRUNE_SCRIPT" 0
    [ "$status" -eq 0 ]
    ! grep -q "deletefile" "$RCLONE_CALLS" || false
}

@test "prune-rclone-backups respects invalid retention, missing env, and empty/non-matching lsf" {
    BACKUP_RETENTION_COUNT="0" run "$PRUNE_SCRIPT" 0
    [ "$status" -eq 0 ]
    [ ! -s "$RCLONE_CALLS" ]

    BACKUP_RETENTION_COUNT="abc" run "$PRUNE_SCRIPT" 0
    [ "$status" -eq 0 ]
    [ ! -s "$RCLONE_CALLS" ]

    RCLONE_REMOTE="" run "$PRUNE_SCRIPT" 0
    [ "$status" -eq 0 ]
    [[ "$output" == *"not set"* ]]
    [ ! -s "$RCLONE_CALLS" ]

    printf 'notes.txt\nreadme.md\n' >"$MOCK_LSF_OUTPUT"
    run "$PRUNE_SCRIPT" 0
    [ "$status" -eq 0 ]
    ! grep -q "deletefile" "$RCLONE_CALLS" || false
}

@test "prune-rclone-backups handles unsorted lsf, mixed extensions, boundary, PRUNE_BACKUPS_COUNT, and delete failure" {
    # Exactly 3 matching files with retention=3 -> 0 deletes
    cat <<'EOF' >"$MOCK_LSF_OUTPUT"
world-20261103-120000.tar.zst
world-20261101-120000.tar.gz
world-20261102-120000.tgz
EOF
    run "$PRUNE_SCRIPT" 0
    [ "$status" -eq 0 ]
    ! grep -q "deletefile" "$RCLONE_CALLS" || false

    # Unsorted with 4 files, custom BACKUP_NAME, trailing slash, and PRUNE_BACKUPS_COUNT=2
    : >"$RCLONE_CALLS"
    cat <<'EOF' >"$MOCK_LSF_OUTPUT"
custom-20261102-120000.tar.gz
custom-20261104-120000.tar.zst
custom-20261101-120000.tgz
custom-20261103-120000.tar.zst
world-20261101-120000.tar.zst
EOF
    unset BACKUP_RETENTION_COUNT
    PRUNE_BACKUPS_COUNT="2" BACKUP_NAME="custom" RCLONE_DEST_DIR="my-bucket/minecraft-backups/" run "$PRUNE_SCRIPT"
    [ "$status" -eq 0 ]
    grep -q "deletefile backup:my-bucket/minecraft-backups/custom-20261102-120000.tar.gz" "$RCLONE_CALLS"
    grep -q "deletefile backup:my-bucket/minecraft-backups/custom-20261101-120000.tgz" "$RCLONE_CALLS"
    ! grep -q "custom-20261104" "$RCLONE_CALLS" || false
    ! grep -q "custom-20261103" "$RCLONE_CALLS" || false
    ! grep -q "world-20261101" "$RCLONE_CALLS" || false

    # deletefile failure propagates
    MOCK_DELETE_EXIT=1 BACKUP_RETENTION_COUNT="1" BACKUP_NAME="custom" run "$PRUNE_SCRIPT" 0
    [ "$status" -ne 0 ]
}
