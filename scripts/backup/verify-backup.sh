#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
	printf 'Usage: %s [--prefix PREFIX]\n' "$0" >&2
}

prefix="${BACKUP_PREFIX:-daily/}"
case "${1:-}" in
	"") ;;
	--prefix)
		if [[ $# -ne 2 ]]; then
			usage
			exit 2
		fi
		prefix="$2"
		;;
	*) usage; exit 2 ;;
esac

bucket="${BACKUP_BUCKET:-myatlas-backups}"
auth_args=(--auth "${OCI_CLI_AUTH:-instance_principal}")
object="$(
	oci os object list "${auth_args[@]}" --bucket-name "$bucket" --prefix "$prefix" \
		--query 'data[].name' --output json |
		python3 -c 'import json,sys; print(*json.load(sys.stdin), sep="\n")' | sort | tail -n 1
)"
if [[ -z "$object" ]]; then
	printf 'No backup objects found under %s.\n' "$prefix" >&2
	exit 1
fi

tmp_file="$(mktemp)"
trap 'rm -f "$tmp_file"' EXIT
oci os object get "${auth_args[@]}" --bucket-name "$bucket" --name "$object" --file "$tmp_file"
if [[ ! -s "$tmp_file" ]]; then
	printf 'Backup object %s is empty.\n' "$object" >&2
	exit 1
fi
if [[ "$(head -c 21 "$tmp_file")" != "age-encryption.org/v1" ]]; then
	printf 'age header check failed for %s.\n' "$object" >&2
	exit 1
fi

size="$(wc -c < "$tmp_file" | tr -d '[:space:]')"
printf 'object: %s\nbytes: %s\nage header ok\n' "$object" "$size"
