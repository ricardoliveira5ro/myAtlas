#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
	printf 'Usage: %s [--dry-run]\n' "$0" >&2
}

dry_run=0
case "${1:-}" in
	"") ;;
	--dry-run) dry_run=1 ;;
	*) usage; exit 2 ;;
esac
if [[ $# -gt 1 ]]; then
	usage
	exit 2
fi

databases=(account_db atlas_db media_db social_db)
bucket="${BACKUP_BUCKET:-myatlas-backups}"
timestamp="${BACKUP_TIMESTAMP:-$(date -u +%Y%m%dT%H%M%SZ)}"
day="${BACKUP_DAY_OF_WEEK:-$(date -u +%A)}"
staging="${STAGING_DIR:-/var/tmp/myatlas-backups}"
auth_args=(--auth "${OCI_CLI_AUTH:-instance_principal}")

if [[ $dry_run -eq 0 && -z "${AGE_PUBLIC_KEY:-}" ]]; then
	printf 'AGE_PUBLIC_KEY is not set.\n' >&2
	exit 1
fi

postgres_container="${POSTGRES_CONTAINER:-}"
if [[ $dry_run -eq 0 && -z "$postgres_container" ]]; then
	postgres_container="$(docker ps --filter 'label=com.docker.compose.service=postgres' --format '{{.Names}}' | head -n 1)"
	if [[ -z "$postgres_container" ]]; then
		printf 'Could not find a running PostgreSQL container.\n' >&2
		exit 1
	fi
fi

for database in "${databases[@]}"; do
	daily_object="daily/${database}-${timestamp}.dump.age"
	printf '%s -> %s\n' "$database" "$daily_object"
	if [[ "$day" == "Sunday" ]]; then
		weekly_object="weekly/${database}-${timestamp}.dump.age"
		printf '%s -> %s\n' "$database" "$weekly_object"
	fi
	if [[ $dry_run -eq 1 ]]; then
		continue
	fi

	encrypted_file="$staging/${database}-${timestamp}.dump.age"
	mkdir -p "$staging"
	docker exec "$postgres_container" pg_dump -U "${POSTGRES_ADMIN_USER:-postgres}" -Fc --no-owner --no-privileges "$database" |
		age -r "$AGE_PUBLIC_KEY" -o "$encrypted_file"
	oci os object put "${auth_args[@]}" --bucket-name "$bucket" --name "$daily_object" --file "$encrypted_file"
	if [[ "$day" == "Sunday" ]]; then
		oci os object put "${auth_args[@]}" --bucket-name "$bucket" --name "$weekly_object" --file "$encrypted_file"
	fi
done

if [[ $dry_run -eq 0 ]]; then
	find "$staging" -maxdepth 1 -type f -name '*.dump.age' -mtime +2 -delete
fi
