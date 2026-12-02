#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
	printf 'Usage: %s <object-name> [database]\n' "$0" >&2
	printf '       %s --dump FILE --database DATABASE --private-key FILE\n' "$0" >&2
}

mode="object"
object=""
dump_source=""
database=""
private_key="${AGE_PRIVATE_KEY:-}"

if [[ "${1:-}" == "--dump" ]]; then
	mode="file"
	while [[ $# -gt 0 ]]; do
		case "$1" in
			--dump)
				if [[ $# -lt 2 ]]; then usage; exit 2; fi
				dump_source="$2"
				shift 2
				;;
			--database)
				if [[ $# -lt 2 ]]; then usage; exit 2; fi
				database="$2"
				shift 2
				;;
			--private-key)
				if [[ $# -lt 2 ]]; then usage; exit 2; fi
				private_key="$2"
				shift 2
				;;
			*) usage; exit 2 ;;
		esac
	done
	if [[ -z "$dump_source" || -z "$database" || -z "$private_key" ]]; then
		usage
		exit 2
	fi
else
	if [[ $# -lt 1 || $# -gt 2 ]]; then
		usage
		exit 2
	fi
	object="$1"
	base="${object##*/}"
	database="${2:-${base%%-*}}"
fi

if [[ ! "$database" =~ ^[A-Za-z0-9_]+$ ]]; then
	printf 'Invalid database name: %s\n' "$database" >&2
	exit 2
fi
if [[ -z "$private_key" ]]; then
	printf 'AGE_PRIVATE_KEY is not set.\n' >&2
	exit 1
fi
if [[ ! -f "$private_key" ]]; then
	printf 'AGE_PRIVATE_KEY file does not exist: %s\n' "$private_key" >&2
	exit 1
fi
if [[ "$mode" == "file" && ! -f "$dump_source" ]]; then
	printf 'Dump file does not exist: %s\n' "$dump_source" >&2
	exit 1
fi

bucket="${BACKUP_BUCKET:-myatlas-backups}"
staging="${STAGING_DIR:-/var/tmp/myatlas-restore}"
container="${RESTORE_CONTAINER:-myatlas-restore-$(date -u +%s)}"
image="${RESTORE_IMAGE:-postgis/postgis:18-3.6}"
auth_args=(--auth "${OCI_CLI_AUTH:-instance_principal}")
if [[ "$mode" == "file" ]]; then
	base="${dump_source##*/}"
else
	base="${object##*/}"
fi
encrypted_file="$staging/$base"
dump_file="$staging/${base%.age}.dump"

mkdir -p "$staging"
trap 'docker rm -f "$container" >/dev/null 2>&1 || true; rm -f "$encrypted_file" "$dump_file"' EXIT

if [[ "$mode" == "file" ]]; then
	cp "$dump_source" "$encrypted_file"
else
	oci os object get "${auth_args[@]}" --bucket-name "$bucket" --name "$object" --file "$encrypted_file"
fi
age -d -i "$private_key" -o "$dump_file" "$encrypted_file"
docker run --rm -d --name "$container" -e POSTGRES_PASSWORD=postgres "$image" >/dev/null

ready=0
for _ in {1..30}; do
	if docker exec "$container" pg_isready -U postgres >/dev/null 2>&1; then
		ready=1
		break
	fi
	sleep 1
done
if [[ "$ready" -ne 1 ]]; then
	printf 'Restored PostgreSQL container did not become ready.\n' >&2
	exit 1
fi

docker exec "$container" psql -U postgres -c "CREATE DATABASE $database" >/dev/null
docker exec -i "$container" pg_restore -U postgres -d "$database" --no-owner --no-privileges < "$dump_file"

if [[ "$database" == "account_db" ]]; then
	marker="$(
		docker exec "$container" psql -U postgres -d "$database" -At \
			-c 'select count(*) from account_service_marker;'
	)"
	if [[ "$marker" != "1" ]]; then
		printf 'account_service_marker count was %s, expected 1.\n' "$marker" >&2
		exit 1
	fi
	flyway="$(
		docker exec "$container" psql -U postgres -d "$database" -At \
			-c 'select installed_rank, version, description, success from flyway_schema_history;'
	)"
	if ! grep -Eq '(^|[|[:space:]])t([|[:space:]]|$)' <<< "$flyway"; then
		printf 'No successful Flyway row found in the restored database.\n' >&2
		exit 1
	fi
	printf 'restore verification ok\naccount_service_marker count: %s\nflyway_schema_history:\n%s\n' "$marker" "$flyway"
else
	printf 'restore complete; account marker checks skipped for %s\n' "$database"
fi
