#!/usr/bin/env bash
# ==============================================================================
# Persistent Volume Bootstrap for Hetzner Cloud
# Detects attached SCSI block volume, formats with ext4 on first attach,
# registers mount in /etc/fstab, and mounts to target directory.
# ==============================================================================
set -euo pipefail

log() {
	echo "[mc-bootstrap] $*" | tee -a /dev/kmsg /dev/console 2>/dev/null || echo "[mc-bootstrap] $*"
}

trap 'log "[FATAL] Volume bootstrap failed at line $LINENO (exit code: $?)"' ERR

VOLUME_ID="${1:-${VOLUME_ID:-}}"
MOUNT_POINT="${2:-${MOUNT_POINT:-/mnt/mc-data}}"

if [ -n "$VOLUME_ID" ]; then
	DEVICE="/dev/disk/by-id/scsi-0HC_Volume_${VOLUME_ID}"
else
	# Fallback: find any attached Hetzner volume
	DEVICE="$(find /dev/disk/by-id/ -name "scsi-0HC_Volume_*" 2>/dev/null | head -n 1 || true)"
fi

log "Waiting for persistent block storage device: ${DEVICE:-<unknown>}..."
for i in $(seq 1 30); do
	if [ -n "$DEVICE" ] && [ -b "$DEVICE" ]; then
		log "Found block device: $DEVICE on attempt $i."
		break
	fi
	sleep 2
	if [ -z "$DEVICE" ]; then
		DEVICE="$(find /dev/disk/by-id/ -name "scsi-0HC_Volume_*" 2>/dev/null | head -n 1 || true)"
	fi
done

if [ -z "$DEVICE" ] || [ ! -b "$DEVICE" ]; then
	log "ERROR: Persistent block volume device was not found after 60 seconds."
	exit 1
fi

mkdir -p "$MOUNT_POINT"

# Check if filesystem already exists
udevadm settle --timeout=10 2>/dev/null || true
FSTYPE="$(lsblk -no FSTYPE "$DEVICE" 2>/dev/null | tr -d '[:space:]' || true)"
if [ -z "$FSTYPE" ] && ! blkid -p "$DEVICE" >/dev/null 2>&1; then
	log "Device $DEVICE is unformatted. Formatting with ext4 (label: mc-data)..."
	mkfs.ext4 -L mc-data "$DEVICE"
else
	log "Existing filesystem (${FSTYPE:-detected}) on $DEVICE. Preserving world data."
fi

# Add persistent mount to /etc/fstab if missing
FSTAB_ENTRY="$DEVICE $MOUNT_POINT ext4 defaults,nofail,discard 0 2"
if ! grep -qs "$MOUNT_POINT" /etc/fstab; then
	log "Adding persistent mount entry to /etc/fstab..."
	echo "$FSTAB_ENTRY" >>/etc/fstab
fi

# Mount volume and verify
mount -a
mkdir -p "${MOUNT_POINT}/backups" "${MOUNT_POINT}/logs"
chown 1000:1000 "${MOUNT_POINT}/logs" 2>/dev/null || true
log "Persistent volume successfully mounted at ${MOUNT_POINT}."
