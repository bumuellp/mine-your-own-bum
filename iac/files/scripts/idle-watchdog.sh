#!/usr/bin/env bash
# ==============================================================================
# Idle Watchdog Daemon for Mine Your Own Bum
# Polls active players via RCON. Flushes chunks cleanly and dispatches GitHub Actions
# stop workflow when player count remains 0 for consecutive polling intervals.
# ==============================================================================
set -euo pipefail

log_console() {
	echo "[mc-watchdog] $*" | tee -a /dev/kmsg /dev/console 2>/dev/null || echo "[mc-watchdog] $*"
}

trap 'log_console "[FATAL] Watchdog failed at line $LINENO (exit code: $?)"' ERR

# Source configuration file if present
if [ -f "/etc/default/minecraft-watchdog" ]; then
	# shellcheck disable=SC1091
	. "/etc/default/minecraft-watchdog"
fi

ALWAYS_ON="${ALWAYS_ON:-false}"
IDLE_TIMEOUT_MINUTES="${IDLE_TIMEOUT_MINUTES:-15}"
GITHUB_REPOSITORY="${GITHUB_REPOSITORY:-}"
GITHUB_PAT="${GITHUB_PAT:-}"
STATE_FILE="${STATE_FILE:-/var/run/mc-idle-counter}"
PENDING_STOP_FILE="${PENDING_STOP_FILE:-/var/run/mc-idle-stopping}"
BOOT_FAIL_FILE="${BOOT_FAIL_FILE:-/var/run/mc-boot-fail-counter}"
BOOT_TIMEOUT_MINUTES="${BOOT_TIMEOUT_MINUTES:-15}"
RCON_TIMEOUT_SECONDS="${RCON_TIMEOUT_SECONDS:-20}"

if [ "$ALWAYS_ON" = "true" ]; then
	exit 0
fi

dispatch_stop_workflow() {
	if [ -n "$GITHUB_PAT" ] && [ -n "$GITHUB_REPOSITORY" ]; then
		log_console "Dispatching GitHub Actions stop workflow on repository '${GITHUB_REPOSITORY}'..."
		if curl --fail --retry 3 --retry-delay 5 --max-time 15 -sS -X POST \
			-H "Accept: application/vnd.github+json" \
			-H "Authorization: Bearer ${GITHUB_PAT}" \
			-H "X-GitHub-Api-Version: ${GITHUB_API_VERSION:-2026-03-10}" \
			"https://api.github.com/repos/${GITHUB_REPOSITORY}/actions/workflows/server-stop.yml/dispatches" \
			-d '{"ref":"main","inputs":{"reason":"idle-watchdog"}}'; then
			log_console "GitHub Actions stop workflow dispatched successfully."
			rm -f "$STATE_FILE" "$PENDING_STOP_FILE"
			return 0
		else
			log_console "ERROR: Failed to dispatch stop workflow to GitHub API. Will retry on next interval."
			return 1
		fi
	else
		log_console "WARN: GITHUB_PAT or GITHUB_REPOSITORY not configured. Skipping workflow dispatch."
		rm -f "$STATE_FILE" "$PENDING_STOP_FILE"
		return 0
	fi
}

# If a stop is already pending (e.g. previous dispatch attempt failed), retry immediately
if [ -f "$PENDING_STOP_FILE" ]; then
	log_console "Pending stop detected from previous interval. Retrying GitHub Actions dispatch..."
	if dispatch_stop_workflow; then
		sync
		systemctl poweroff || true
	fi
	exit 0
fi

# Ensure docker container mc-server is active; if it never starts, count boot-fail
# ticks so an orphaned VM still terminates instead of billing forever.
if ! docker ps -q --filter "name=mc-server" | grep -q .; then
	BOOT_TICKS=0
	if [ -f "$BOOT_FAIL_FILE" ]; then
		BOOT_TICKS="$(cat "$BOOT_FAIL_FILE" 2>/dev/null || echo 0)"
	fi
	BOOT_TICKS=$((BOOT_TICKS + 1))
	echo "$BOOT_TICKS" >"$BOOT_FAIL_FILE"
	echo "Idle Watchdog: mc-server container not running. Boot/init ticks: ${BOOT_TICKS}/${BOOT_TIMEOUT_MINUTES}"

	if [ "$BOOT_TICKS" -ge "$BOOT_TIMEOUT_MINUTES" ]; then
		log_console "mc-server failed to start within ${BOOT_TIMEOUT_MINUTES} minutes. Initiating emergency shutdown..."
		touch "$PENDING_STOP_FILE"
		if dispatch_stop_workflow; then
			sync
			systemctl poweroff || true
		fi
	fi
	exit 0
fi

# Query player count via RCON
# With a time limit: a game that accepts the connection but hangs would block the watchdog forever
# Without colors: rcon-cli prints them as numbers (\e[33m), which would look like 33 players
RCON_OUTPUT="$(timeout "$RCON_TIMEOUT_SECONDS" docker exec mc-server rcon-cli list 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' || true)"
if [ -z "$RCON_OUTPUT" ]; then
	BOOT_TICKS=0
	if [ -f "$BOOT_FAIL_FILE" ]; then
		BOOT_TICKS="$(cat "$BOOT_FAIL_FILE" 2>/dev/null || echo 0)"
	fi
	BOOT_TICKS=$((BOOT_TICKS + 1))
	echo "$BOOT_TICKS" >"$BOOT_FAIL_FILE"
	echo "Idle Watchdog: Server engine not ready yet. Boot/init ticks: ${BOOT_TICKS}/${BOOT_TIMEOUT_MINUTES}"

	if [ "$BOOT_TICKS" -ge "$BOOT_TIMEOUT_MINUTES" ]; then
		log_console "Server failed to become responsive after ${BOOT_TIMEOUT_MINUTES} minutes (crashloop or hang). Initiating emergency shutdown..."
		touch "$PENDING_STOP_FILE"
		docker stop mc-backup || true
		docker stop mc-server || true
		if dispatch_stop_workflow; then
			sync
			systemctl poweroff || true
		fi
	fi
	exit 0
fi

# Reset boot fail counter once RCON is responsive
rm -f "$BOOT_FAIL_FILE"

# PaperMC output: "There are X of a max of Y players online: ..."
PLAYER_COUNT="$(echo "$RCON_OUTPUT" | grep -oP 'There are \K[0-9]+' || echo "$RCON_OUTPUT" | grep -oE '[0-9]+' | head -n 1 || echo "")"

if [ -z "$PLAYER_COUNT" ]; then
	log_console "WARN: No player count in the answer of the game, so an empty server is not stopped: ${RCON_OUTPUT:0:200}"
	exit 0
fi

if [ "$PLAYER_COUNT" -gt 0 ]; then
	echo "0" >"$STATE_FILE"
	exit 0
fi

CURRENT_TICKS=0
if [ -f "$STATE_FILE" ]; then
	CURRENT_TICKS="$(cat "$STATE_FILE" 2>/dev/null || echo 0)"
fi
CURRENT_TICKS=$((CURRENT_TICKS + 1))
echo "$CURRENT_TICKS" >"$STATE_FILE"

echo "Idle Watchdog: 0 players online. Idle ticks: ${CURRENT_TICKS}/${IDLE_TIMEOUT_MINUTES}"

if [ "$CURRENT_TICKS" -ge "$IDLE_TIMEOUT_MINUTES" ]; then
	log_console "Idle timeout reached (${IDLE_TIMEOUT_MINUTES}m). Initiating graceful shutdown..."
	touch "$PENDING_STOP_FILE"

	# 1. Broadcast warning
	timeout "$RCON_TIMEOUT_SECONDS" docker exec mc-server rcon-cli say "Server idle for ${IDLE_TIMEOUT_MINUTES} minutes. Stopping..." || true
	sleep 5

	# 2. Trigger session-end backup via mc-backup while server and RCON are active
	if docker ps -q --filter "name=mc-backup" | grep -q .; then
		log_console "Triggering session-end backup via mc-backup..."
		docker exec mc-backup backup-now || true
	fi

	# 3. Cleanly stop containers (sends SIGTERM, flushes world chunks, prevents restart loop)
	docker stop mc-backup || true
	docker stop mc-server || true

	# 4. Trigger GitHub Actions stop workflow
	if dispatch_stop_workflow; then
		sync
		systemctl poweroff || true
	fi
fi
