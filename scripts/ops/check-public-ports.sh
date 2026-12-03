#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
	printf 'Usage: %s <host> --ssh-expected open|closed\n' "$0" >&2
}

host=""
ssh_expected=""

while [[ $# -gt 0 ]]; do
	case "$1" in
		--ssh-expected)
			if [[ $# -lt 2 ]]; then
				usage
				exit 2
			fi
			ssh_expected="$2"
			shift 2
			;;
		*)
			if [[ -n "$host" ]]; then
				usage
				exit 2
			fi
			host="$1"
			shift
			;;
	esac
done

if [[ -z "$host" || ( "$ssh_expected" != "open" && "$ssh_expected" != "closed" ) ]]; then
	usage
	exit 2
fi

if ! command -v timeout >/dev/null 2>&1; then
	printf 'timeout command is required.\n' >&2
	exit 1
fi

failures=0

pass() {
	printf 'PASS %s\n' "$1"
}

fail() {
	printf 'FAIL %s\n' "$1" >&2
	failures=$((failures + 1))
}

probe() {
	local port="$1" state
	if timeout 5 bash -c "exec 3<>/dev/tcp/${host}/${port}" >/dev/null 2>&1; then
		state="open"
	else
		state="closed"
	fi
	printf '%s' "$state"
}

check() {
	local name="$1" port="$2" expected="$3" state
	state="$(probe "$port")"
	if [[ "$state" == "$expected" ]]; then
		pass "${name} port ${port} ${state} (expected ${expected})"
	else
		fail "${name} port ${port} ${state} (expected ${expected})"
	fi
}

check "https" "443" "open"
check "http" "80" "open"
check "ssh" "22" "$ssh_expected"

for port in 3000 5432 8080 8081 8082 8083 8084; do
	check "forbidden" "$port" "closed"
done

if [[ "$failures" -ne 0 ]]; then
	printf '%s port check(s) failed.\n' "$failures" >&2
	exit 1
fi

printf 'All public port checks passed.\n'
