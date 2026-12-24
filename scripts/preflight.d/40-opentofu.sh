#!/usr/bin/env bash
# ==============================================================================
# Pre-flight Check: OpenTofu S3 Backend, State Decryption & Code Validation
# ==============================================================================
# shellcheck disable=SC1091,SC2034
set -euo pipefail

if [ -z "${REPO_ROOT:-}" ]; then
	SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
	# shellcheck source=../lib/common.sh
	source "${SCRIPT_DIR}/../lib/common.sh"
	init_preflight
fi

S3_BUCKET="$(get_secret "s3_bucket")"
S3_ENDPOINT="$(get_secret "s3_endpoint")"
S3_ACCESS_KEY="$(get_secret "s3_access_key")"
S3_SECRET_KEY="$(get_secret "s3_secret_key")"
PASSPHRASE="$(get_secret "state_encryption_passphrase")"
HCLOUD_TOKEN="$(get_secret "hcloud_token")"

if [ -z "$S3_BUCKET" ] || [ -z "$S3_ENDPOINT" ] || [ -z "$S3_ACCESS_KEY" ] || [ -z "$S3_SECRET_KEY" ]; then
	echo -e "${RED}[✗] S3 Backend:${NC} Missing one or more S3 parameters in ${SECRETS_FILE}."
	ALL_OK=1
else
	export TF_VAR_state_encryption_passphrase="$PASSPHRASE"
	export TF_VAR_hcloud_token="${HCLOUD_TOKEN:-}"

	IAC_DIR="${REPO_ROOT}/iac"
	STATE_KEY="$(awk -F'"' '/key[ \t]*=/ {print $2; exit}' "${IAC_DIR}/versions.tf")"
	[ -n "$STATE_KEY" ] || STATE_KEY="mine-your-own-bum/terraform.tfstate"

	if [ -f "${IAC_DIR}/.terraform/terraform.tfstate" ]; then
		echo -e "${GREEN}[✓] S3 Backend & State Encryption:${NC} Reusing initialized OpenTofu backend."

		# Test state decryption on the real state file
		if (cd "${IAC_DIR}" && AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-$S3_ACCESS_KEY}" AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-$S3_SECRET_KEY}" tofu state pull >/dev/null 2>&1); then
			echo -e "${GREEN}[✓] OpenTofu State Decryption:${NC} Remote state '${STATE_KEY}' verified and readable."
		else
			echo -e "${RED}[✗] OpenTofu State Decryption:${NC} Failed to decrypt remote state. Verify state_encryption_passphrase."
			ALL_OK=1
		fi

		# Validate OpenTofu syntax, modules, and .tftpl templates
		if VALIDATE_OUT="$(cd "${IAC_DIR}" && tofu validate 2>&1)"; then
			echo -e "${GREEN}[✓] OpenTofu Code & Templates:${NC} Configuration and .tftpl templates validated successfully."
		else
			echo -e "${RED}[✗] OpenTofu Validation:${NC} Configuration or template syntax error detected."
			printf '%s\n' "$VALIDATE_OUT"
			ALL_OK=1
		fi
	else
		TMP_TF_DATA_DIR="$(mktemp -d)"
		HAD_LOCK_FILE=false
		[ -f "${IAC_DIR}/.terraform.lock.hcl" ] && HAD_LOCK_FILE=true

		if (cd "${IAC_DIR}" && TF_DATA_DIR="$TMP_TF_DATA_DIR" tofu init \
			-backend-config="bucket=${S3_BUCKET}" \
			-backend-config="endpoint=${S3_ENDPOINT}" \
			-backend-config="access_key=${S3_ACCESS_KEY}" \
			-backend-config="secret_key=${S3_SECRET_KEY}" \
			-backend-config="key=${STATE_KEY}" \
			-reconfigure >/dev/null 2>&1); then
			echo -e "${GREEN}[✓] S3 Backend & State Encryption:${NC} Connected and authenticated successfully."

			# Test state decryption on the real state file
			if (cd "${IAC_DIR}" && AWS_ACCESS_KEY_ID="${AWS_ACCESS_KEY_ID:-$S3_ACCESS_KEY}" AWS_SECRET_ACCESS_KEY="${AWS_SECRET_ACCESS_KEY:-$S3_SECRET_KEY}" TF_DATA_DIR="$TMP_TF_DATA_DIR" tofu state pull >/dev/null 2>&1); then
				echo -e "${GREEN}[✓] OpenTofu State Decryption:${NC} Remote state '${STATE_KEY}' verified and readable."
			else
				echo -e "${RED}[✗] OpenTofu State Decryption:${NC} Failed to decrypt remote state. Verify state_encryption_passphrase."
				ALL_OK=1
			fi

			# Validate OpenTofu syntax, modules, and .tftpl templates
			if VALIDATE_OUT="$(cd "${IAC_DIR}" && TF_DATA_DIR="$TMP_TF_DATA_DIR" tofu validate 2>&1)"; then
				echo -e "${GREEN}[✓] OpenTofu Code & Templates:${NC} Configuration and .tftpl templates validated successfully."
			else
				echo -e "${RED}[✗] OpenTofu Validation:${NC} Configuration or template syntax error detected."
				printf '%s\n' "$VALIDATE_OUT"
				ALL_OK=1
			fi
		else
			echo -e "${RED}[✗] S3 Backend:${NC} Initialization failed. Check bucket, endpoint, and S3 credentials."
			ALL_OK=1
		fi

		rm -rf "$TMP_TF_DATA_DIR"
		if [ "$HAD_LOCK_FILE" = "false" ]; then
			rm -f "${IAC_DIR}/.terraform.lock.hcl"
		fi
	fi
fi
