#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
scripts_dir="$repo_root/scripts/backup"
backup_script="$scripts_dir/backup-databases.sh"
restore_script="$scripts_dir/restore-database.sh"
verify_script="$scripts_dir/verify-backup.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
bin="$work/bin"
mkdir -p "$bin"

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

assert_contains() {
	local file="$1" needle="$2"
	grep -Fq -- "$needle" "$file" || fail "expected '$needle' in $file"
}

assert_not_contains() {
	local file="$1" needle="$2"
	if grep -Fq -- "$needle" "$file"; then
		fail "did not expect '$needle' in $file"
	fi
}

make_backup_stubs() {
	cat > "$bin/docker" <<'EOS'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$*" >> "${OCI_LOG:-/dev/null}"
printf 'fake dump\n'
EOS
	cat > "$bin/age" <<'EOS'
#!/usr/bin/env bash
set -Eeuo pipefail
out=""
while [[ $# -gt 0 ]]; do
	case "$1" in
		-r|-i) shift 2 ;;
		-o) out="$2"; shift 2 ;;
		-d) shift ;;
		*) shift ;;
	esac
done
cat > /dev/null
printf 'age-encryption.org/v1\nstub payload\n' > "$out"
EOS
	cat > "$bin/oci" <<'EOS'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$*" >> "${OCI_LOG:-/dev/null}"
EOS
	chmod +x "$bin/docker" "$bin/age" "$bin/oci"
}

make_verify_stubs() {
	cat > "$bin/oci" <<'EOS'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$*" >> "${OCI_LOG:-/dev/null}"
if [[ "$*" == *"object list"* ]]; then
	printf '[\n  "daily/account_db-%s.dump.age"\n]\n' "${VERIFY_OBJECT_TAG:-20261201T000000Z}"
	exit 0
fi
file=""
while [[ $# -gt 0 ]]; do
	if [[ "$1" == "--file" ]]; then
		file="$2"
		shift 2
	else
		shift
	fi
done
printf '%s\n' "${VERIFY_CONTENT:-age-encryption.org/v1}" > "$file"
EOS
	chmod +x "$bin/oci"
}

make_restore_stubs() {
	cat > "$bin/oci" <<'EOS'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$*" >> "${OCI_LOG:-/dev/null}"
file=""
while [[ $# -gt 0 ]]; do
	if [[ "$1" == "--file" ]]; then
		file="$2"
		shift 2
	else
		shift
	fi
done
printf 'age-encryption.org/v1\nstub payload\n' > "$file"
EOS
	cat > "$bin/age" <<'EOS'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$*" >> "${OCI_LOG:-/dev/null}"
out=""
while [[ $# -gt 0 ]]; do
	case "$1" in
		-r|-i) shift 2 ;;
		-o) out="$2"; shift 2 ;;
		-d) shift ;;
		*) shift ;;
	esac
done
printf 'fake restored dump\n' > "$out"
EOS
	cat > "$bin/docker" <<'EOS'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$*" >> "${OCI_LOG:-/dev/null}"
case "$*" in
	*" run "*) printf 'restore-container\n' ;;
	*"pg_isready"*) printf 'accepting connections (quick)\n' ;;
	*"CREATE DATABASE"*) printf 'CREATE DATABASE\n' ;;
	*"pg_restore"*)
		cat > /dev/null
		printf 'restore ok\n'
		;;
	*"account_service_marker"*) printf '1\n' ;;
	*"flyway_schema_history"*) printf '1|1|init|t\n' ;;
esac
EOS
	chmod +x "$bin/oci" "$bin/age" "$bin/docker"
}

test_backup_dry_run() {
	local out="$work/dry.out" staging="$work/staging-dry"
	make_backup_stubs
	PATH="$bin:$PATH" STAGING_DIR="$staging" BACKUP_DAY_OF_WEEK=Sunday BACKUP_TIMESTAMP=20261201T000000Z \
		bash "$backup_script" --dry-run > "$out" 2>&1
	assert_contains "$out" "account_db-20261201T000000Z.dump.age"
	assert_contains "$out" "atlas_db-20261201T000000Z.dump.age"
	assert_contains "$out" "media_db-20261201T000000Z.dump.age"
	assert_contains "$out" "social_db-20261201T000000Z.dump.age"
	assert_contains "$out" "daily/"
	assert_contains "$out" "weekly/"
	[[ ! -d "$staging" ]] || fail "dry-run created staging directory"
}

test_backup_sunday_and_cleanup() {
	local out="$work/sunday.out" log="$work/sunday.log" staging="$work/staging-sunday"
	make_backup_stubs
	mkdir -p "$staging"
	touch -d '3 days ago' "$staging/old.dump.age"
	: > "$log"
	PATH="$bin:$PATH" OCI_LOG="$log" OCI_CLI_AUTH=api_key AGE_PUBLIC_KEY=age1test \
		BACKUP_DAY_OF_WEEK=Sunday BACKUP_TIMESTAMP=20261201T000000Z STAGING_DIR="$staging" \
		BACKUP_BUCKET=myatlas-backups bash "$backup_script" > "$out" 2>&1
	assert_contains "$log" "--auth api_key"
	assert_contains "$log" "daily/account_db-20261201T000000Z.dump.age"
	assert_contains "$log" "weekly/account_db-20261201T000000Z.dump.age"
	assert_contains "$log" "weekly/social_db-20261201T000000Z.dump.age"
	assert_contains "$log" "pg_dump -U postgres -Fc --no-owner --no-privileges account_db"
	assert_not_contains "$log" "--auth instance_principal"
	[[ ! -e "$staging/old.dump.age" ]] || fail "old staging file was not deleted"
}

test_backup_monday_no_weekly() {
	local out="$work/monday.out" log="$work/monday.log" staging="$work/staging-monday"
	make_backup_stubs
	mkdir -p "$staging"
	: > "$log"
	PATH="$bin:$PATH" OCI_LOG="$log" OCI_CLI_AUTH=api_key AGE_PUBLIC_KEY=age1test \
		BACKUP_DAY_OF_WEEK=Monday BACKUP_TIMESTAMP=20261201T000000Z STAGING_DIR="$staging" \
		BACKUP_BUCKET=myatlas-backups bash "$backup_script" > "$out" 2>&1
	assert_contains "$log" "daily/account_db-20261201T000000Z.dump.age"
	assert_not_contains "$log" "weekly/"
}

test_verify_success() {
	local out="$work/verify.out" log="$work/verify.log"
	make_verify_stubs
	: > "$log"
	PATH="$bin:$PATH" OCI_LOG="$log" OCI_CLI_AUTH=api_key BACKUP_BUCKET=myatlas-backups \
		BACKUP_PREFIX=daily/ bash "$verify_script" > "$out" 2>&1
	assert_contains "$out" "daily/account_db-20261201T000000Z.dump.age"
	assert_contains "$out" "age header ok"
	assert_contains "$log" "--auth api_key"
	assert_contains "$log" "--output json"
	assert_not_contains "$log" "--output text"
}

test_verify_bad_header() {
	local out="$work/verify-bad.out" log="$work/verify-bad.log"
	make_verify_stubs
	: > "$log"
	if PATH="$bin:$PATH" OCI_LOG="$log" VERIFY_CONTENT=not-an-age-file BACKUP_BUCKET=myatlas-backups \
		bash "$verify_script" > "$out" 2>&1; then
		fail "verify accepted a non-age object"
	fi
	assert_contains "$out" "age header"
}

test_restore() {
	local out="$work/restore.out" log="$work/restore.log" staging="$work/staging-restore"
	make_restore_stubs
	mkdir -p "$staging"
	: > "$work/age.key"
	: > "$log"
	PATH="$bin:$PATH" OCI_LOG="$log" OCI_CLI_AUTH=api_key BACKUP_BUCKET=myatlas-backups \
		AGE_PRIVATE_KEY="$work/age.key" STAGING_DIR="$staging" RESTORE_CONTAINER=myatlas-restore-test \
		bash "$restore_script" daily/account_db-20261201T000000Z.dump.age > "$out" 2>&1
	assert_contains "$log" "--auth api_key"
	assert_contains "$log" "CREATE DATABASE account_db"
	assert_contains "$log" "pg_restore"
	assert_contains "$log" "--no-owner --no-privileges"
	assert_contains "$log" "account_service_marker"
	assert_contains "$log" "flyway_schema_history"
	assert_contains "$out" "restore verification ok"
	assert_contains "$out" "account_service_marker count: 1"
	assert_contains "$out" "1|1|init|t"
}

test_restore_local_dump() {
	local out="$work/restore-local.out" log="$work/restore-local.log" staging="$work/staging-restore-local"
	make_restore_stubs
	mkdir -p "$staging"
	printf 'age-encryption.org/v1\n' > "$work/account_db-local.dump.age"
	: > "$work/age-local.key"
	: > "$log"
	PATH="$bin:$PATH" OCI_LOG="$log" STAGING_DIR="$staging" RESTORE_CONTAINER=myatlas-restore-local \
		bash "$restore_script" --dump "$work/account_db-local.dump.age" --database account_db --private-key "$work/age-local.key" > "$out" 2>&1
	assert_not_contains "$log" "object get"
	assert_contains "$log" "-d -i"
	assert_contains "$log" "CREATE DATABASE account_db"
	assert_contains "$log" "pg_restore"
	assert_contains "$out" "restore verification ok"
	assert_contains "$out" "account_service_marker count: 1"
	assert_contains "$out" "1|1|init|t"
	[[ -f "$work/account_db-local.dump.age" ]] || fail "source dump was deleted"
}

test_backup_dry_run
test_backup_sunday_and_cleanup
test_backup_monday_no_weekly
test_verify_success
test_verify_bad_header
test_restore
test_restore_local_dump
printf 'M6.3 tests passed\n'
