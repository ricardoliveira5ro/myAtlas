#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
	printf 'Usage: %s [https://host[/path]]\n' "$0" >&2
}

base="${1:-https://myatlas.services}"
base="${base%/}"

if [[ ! "$base" =~ ^https://([^/]+)(/.*)?$ ]]; then
	usage
	exit 2
fi

host="${BASH_REMATCH[1]}"
path_prefix="${BASH_REMATCH[2]:-}"
path_prefix="${path_prefix%/}"
https_base="https://${host}${path_prefix}"
http_base="http://${host}${path_prefix}"
www_base="https://www.${host}${path_prefix}"
scope="${SMOKE_SCOPE:-full}"

case "$scope" in
	full | instance1 | instance2) ;;
	*)
		printf 'SMOKE_SCOPE must be full, instance1, or instance2\n' >&2
		exit 2
		;;
esac

headers="$(mktemp)"
body="$(mktemp)"
trap 'rm -f "$headers" "$body"' EXIT
failures=0

pass() {
	printf 'PASS %s\n' "$1"
}

fail() {
	printf 'FAIL %s\n' "$1" >&2
	failures=$((failures + 1))
}

request() {
	: > "$headers"
	: > "$body"
	curl \
		--silent --show-error \
		--connect-timeout 5 \
		--max-time 15 \
		--output "$body" \
		--dump-header "$headers" \
		--write-out '%{http_code}' \
		"$1"
}

request_retry() {
	local url="$1" attempt code
	for attempt in 1 2 3; do
		if code="$(request "$url")"; then
			case "$code" in
				502|503|504) ;;
				*)
					printf '%s' "$code"
					return 0
					;;
			esac
		fi
		if ((attempt < 3)); then
			sleep 2
		fi
	done
	if [[ -n "${code:-}" ]]; then
		printf '%s' "$code"
		return 0
	fi
	return 1
}

header_value() {
	local name="$1" line value
	while IFS= read -r line; do
		line="${line%$'\r'}"
		if [[ "${line,,}" == "${name,,}: "* ]]; then
			value="${line#*:}"
			value="${value#"${value%%[![:space:]]*}"}"
			printf '%s' "$value"
			return 0
		fi
	done < "$headers"
	return 1
}

check_status() {
	local name="$1" expected="$2" url="$3" code
	if ! code="$(request_retry "$url")"; then
		fail "$name (transport failure)"
		return
	fi
	if [[ "$code" == "$expected" ]]; then
		pass "$name ($code)"
	else
		fail "$name (expected $expected, got $code)"
	fi
}

check_redirect() {
	local name="$1" expected_status="$2" expected_location="$3" url="$4" code location
	if ! code="$(request_retry "$url")"; then
		fail "$name (transport failure)"
		return
	fi
	location="$(header_value location || true)"
	if [[ "$code" == "$expected_status" && "$location" == "$expected_location" ]]; then
		pass "$name ($code -> $location)"
	else
		fail "$name (expected $expected_status -> $expected_location, got $code -> $location)"
	fi
}

check_request_id() {
	local name="$1" url="$2" code request_id
	if ! code="$(request_retry "$url")"; then
		fail "$name (transport failure)"
		return
	fi
	request_id="$(header_value x-request-id || true)"
	if [[ "$code" == "200" && "$request_id" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
		pass "$name ($code, X-Request-ID $request_id)"
	else
		fail "$name (expected 200 with UUID X-Request-ID, got $code with '$request_id')"
	fi
}

if [[ "$scope" == "full" || "$scope" == "instance1" ]]; then
	check_status "https_root" "200" "${https_base}/"
	check_redirect "http_to_https" "308" "${https_base}/" "${http_base}/"
	check_redirect "www_to_apex" "301" "${https_base}/" "${www_base}/"
	check_request_id "ping_identity" "${https_base}/api/v1/identity/ping"

	if ! code="$(request_retry "${https_base}/api/v1/unknown")"; then
		fail "unknown_api (transport failure)"
	else
		content_type="$(header_value content-type || true)"
		if [[ "$code" == "404" && "$content_type" == *"application/problem+json"* ]]; then
			pass "unknown_api ($code, $content_type)"
		else
			fail "unknown_api (expected 404 application/problem+json, got $code, $content_type)"
		fi
	fi

	check_status "actuator" "404" "${https_base}/actuator/health"
	check_status "web_root" "200" "${https_base}/"
fi

if [[ "$scope" == "full" || "$scope" == "instance2" ]]; then
	for service in atlas media social; do
		check_request_id "ping_${service}" "${https_base}/api/v1/${service}/ping"
	done
fi

if [[ "$failures" -ne 0 ]]; then
	printf '%s check(s) failed.\n' "$failures" >&2
	exit 1
fi

printf 'All smoke checks passed.\n'
