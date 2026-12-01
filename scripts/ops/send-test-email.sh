#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
	printf 'Usage: %s <recipient-email>\n' "$0" >&2
	printf 'Requires RESEND_API_KEY in the process environment.\n' >&2
}

if [[ $# -ne 1 ]]; then
	usage
	exit 2
fi

recipient="$1"

if [[ ! "$recipient" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]; then
	printf 'Invalid recipient email address.\n' >&2
	exit 2
fi

if [[ -z "${RESEND_API_KEY:-}" ]]; then
	printf 'RESEND_API_KEY is not set in the process environment.\n' >&2
	exit 1
fi

response_file="$(mktemp)"
trap 'rm -f "$response_file"' EXIT

if ! http_code="$(
	curl \
		--silent --show-error \
		--max-time 30 \
		--proto '=https' --proto-redir '=https' \
		--output "$response_file" \
		--write-out '%{http_code}' \
		--config - <<EOF
url = "https://api.resend.com/emails"
header = "Authorization: Bearer ${RESEND_API_KEY}"
header = "Content-Type: application/json"
request = POST
data = "{\"from\":\"no-reply@myatlas.services\",\"to\":[\"${recipient}\"],\"subject\":\"My Atlas Stage 2 email test\",\"text\":\"Stage 2 Resend delivery test from instance 1.\"}"
EOF
)"; then
	printf 'Resend request failed at the transport layer.\n' >&2
	exit 1
fi

if [[ ! "$http_code" =~ ^2[0-9][0-9]$ ]]; then
	printf 'Resend returned HTTP %s; response:\n' "$http_code" >&2
	cat "$response_file" >&2
	printf '\n' >&2
	exit 1
fi

printf 'Resend returned HTTP %s; response:\n' "$http_code"
cat "$response_file"
printf '\n'
