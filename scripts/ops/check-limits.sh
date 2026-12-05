#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
	printf 'Usage: %s --compartment-id <COMPARTMENT_OCID> --availability-domain <AD_NAME> [--bucket <name>] [--namespace-name <namespace>]\n' "$0" >&2
	printf 'Environment fallbacks: COMPARTMENT_OCID, AD_NAME, BACKUP_BUCKET, NAMESPACE_NAME\n' >&2
}

compartment_id="${COMPARTMENT_OCID:-}"
ad_name="${AD_NAME:-}"
bucket_name="${BACKUP_BUCKET:-myatlas-backups}"
namespace_name="${NAMESPACE_NAME:-}"

while [[ $# -gt 0 ]]; do
	case "$1" in
		--compartment-id)
			[[ $# -ge 2 ]] || { usage; exit 2; }
			compartment_id="$2"
			shift 2
			;;
		--availability-domain)
			[[ $# -ge 2 ]] || { usage; exit 2; }
			ad_name="$2"
			shift 2
			;;
		--bucket)
			[[ $# -ge 2 ]] || { usage; exit 2; }
			bucket_name="$2"
			shift 2
			;;
		--namespace-name)
			[[ $# -ge 2 ]] || { usage; exit 2; }
			namespace_name="$2"
			shift 2
			;;
		-h|--help)
			usage
			exit 0
			;;
		*)
			usage
			exit 2
			;;
	esac
done

if [[ -z "$compartment_id" || -z "$ad_name" ]]; then
	usage
	exit 2
fi

for command in oci jq; do
	if ! command -v "$command" >/dev/null 2>&1; then
		printf 'Required command not found: %s\n' "$command" >&2
		exit 1
	fi
done

readonly max_instances=2
readonly max_ocpus=1
readonly max_memory_gb=1
readonly max_storage_gb=200
readonly max_reserved_public_ips=1
readonly max_ephemeral_public_ips=1
readonly max_bucket_bytes=$((20 * 1024 * 1024 * 1024))

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
failures=0

pass() {
	printf 'PASS %s\n' "$1"
}

fail() {
	printf 'FAIL %s\n' "$1" >&2
	failures=$((failures + 1))
}

fetch() {
	local label="$1" output="$2"
	shift 2
	if ! "$@" > "$output" 2> "$tmp_dir/error"; then
		printf 'FAIL %s query failed\n' "$label" >&2
		cat "$tmp_dir/error" >&2
		cat "$output" >&2
		exit 1
	fi
}

fetch "instances" "$tmp_dir/instances.json" \
	oci compute instance list --compartment-id "$compartment_id" --all --output json
fetch "boot volumes" "$tmp_dir/boot-volumes.json" \
	oci bv boot-volume list --compartment-id "$compartment_id" --availability-domain "$ad_name" --all --output json
fetch "boot volume attachments" "$tmp_dir/boot-attachments.json" \
	oci compute boot-volume-attachment list --compartment-id "$compartment_id" --availability-domain "$ad_name" --all --output json
fetch "block volumes" "$tmp_dir/block-volumes.json" \
	oci bv volume list --compartment-id "$compartment_id" --all --output json
fetch "regional public IPs" "$tmp_dir/public-ips-region.json" \
	oci network public-ip list --compartment-id "$compartment_id" --scope REGION --all --output json
fetch "availability-domain public IPs" "$tmp_dir/public-ips-ad.json" \
	oci network public-ip list --compartment-id "$compartment_id" --scope AVAILABILITY_DOMAIN --availability-domain "$ad_name" --all --output json
jq -s '{data: ((.[0].data + .[1].data) | unique_by(.id // .["ip-address"]))}' "$tmp_dir/public-ips-region.json" "$tmp_dir/public-ips-ad.json" > "$tmp_dir/public-ips.json"
bucket_command=(oci os bucket get --bucket-name "$bucket_name" --fields approximateSize --fields approximateCount --output json)
if [[ -n "$namespace_name" ]]; then
	bucket_command+=(--namespace-name "$namespace_name")
fi
fetch "backup bucket" "$tmp_dir/bucket.json" "${bucket_command[@]}"

printf 'Compartment: %s\n' "$compartment_id"
printf 'Availability domain: %s\n' "$ad_name"
printf '\nInstances:\n'
jq -r '.data[] | "  \(.["display-name"]) shape=\(.shape) state=\(.["lifecycle-state"]) ocpus=\(.["shape-config"].ocpus // "?") memory_gb=\(.["shape-config"]["memory-in-gbs"] // "?")"' "$tmp_dir/instances.json"
printf '\nBoot volumes:\n'
jq -r '.data[] | "  \(.["display-name"]) size_gb=\(.["size-in-gbs"] // "?") state=\(.["lifecycle-state"])"' "$tmp_dir/boot-volumes.json"
printf '\nBlock volumes:\n'
jq -r '.data[] | "  \(.["display-name"]) size_gb=\(.["size-in-gbs"] // "?") state=\(.["lifecycle-state"])"' "$tmp_dir/block-volumes.json"
printf '\nPublic IPs:\n'
jq -r '.data[] | "  \(.["ip-address"]) lifetime=\(.lifetime) assigned_entity=\(.["assigned-entity-id"] // "none")"' "$tmp_dir/public-ips.json"

instance_count="$(jq '.data | length' "$tmp_dir/instances.json")"
bad_instances="$(jq -r '[.data[] | select((.shape != "VM.Standard.E2.1.Micro") or ((.["shape-config"].ocpus // 1) > 1) or ((.["shape-config"]["memory-in-gbs"] // 1) > 1) or (.["lifecycle-state"] != "RUNNING")) | .["display-name"]] | join(", ")' "$tmp_dir/instances.json")"
boot_count="$(jq '.data | length' "$tmp_dir/boot-volumes.json")"
boot_total_gb="$(jq '[.data[] | (.["size-in-gbs"] // 0)] | add // 0' "$tmp_dir/boot-volumes.json")"
block_count="$(jq '.data | length' "$tmp_dir/block-volumes.json")"
block_total_gb="$(jq '[.data[] | (.["size-in-gbs"] // 0)] | add // 0' "$tmp_dir/block-volumes.json")"
storage_total_gb=$((boot_total_gb + block_total_gb))
orphan_boots="$(jq -r --slurpfile attachments "$tmp_dir/boot-attachments.json" '($attachments[0].data | map(select(.["lifecycle-state"] == "ATTACHED")) | map(.["boot-volume-id"])) as $attached | [.data[] | select(.id as $id | ($attached | index($id)) == null) | .["display-name"]] | join(", ")' "$tmp_dir/boot-volumes.json")"
reserved_count="$(jq '[.data[] | select(.lifetime == "RESERVED")] | length' "$tmp_dir/public-ips.json")"
ephemeral_count="$(jq '[.data[] | select(.lifetime == "EPHEMERAL")] | length' "$tmp_dir/public-ips.json")"
unattached_reserved="$(jq -r '[.data[] | select(.lifetime == "RESERVED" and (.["assigned-entity-id"] == null or .["private-ip-id"] == null)) | .["ip-address"]] | join(", ")' "$tmp_dir/public-ips.json")"
approximate_size="$(jq -r '.data["approximate-size"] // empty' "$tmp_dir/bucket.json")"
approximate_count="$(jq -r '.data["approximate-count"] // empty' "$tmp_dir/bucket.json")"

if [[ "$instance_count" -eq "$max_instances" ]]; then
	pass "instances: ${instance_count}/${max_instances}"
else
	fail "instances: expected exactly ${max_instances}, found ${instance_count}"
fi

if [[ -z "$bad_instances" ]]; then
	pass "instance shapes and state: E2.1.Micro at ${max_ocpus} OCPU / ${max_memory_gb} GB, RUNNING"
else
	fail "unexpected instances: ${bad_instances}"
fi

if [[ "$boot_count" -eq 2 ]]; then
	pass "boot volumes: ${boot_count}/2"
else
	fail "boot volumes: expected exactly 2, found ${boot_count}"
fi

if [[ "$block_count" -eq 1 ]]; then
	pass "block volumes: ${block_count}/1"
else
	fail "block volumes: expected exactly 1, found ${block_count}"
fi

if [[ "$storage_total_gb" -le "$max_storage_gb" ]]; then
	pass "block storage: ${storage_total_gb} GB/${max_storage_gb} GB"
else
	fail "block storage: ${storage_total_gb} GB exceeds ${max_storage_gb} GB"
fi

if [[ -z "$orphan_boots" ]]; then
	pass "boot volumes: no orphans"
else
	fail "orphan boot volumes: ${orphan_boots}"
fi

if [[ "$reserved_count" -eq "$max_reserved_public_ips" ]]; then
	pass "reserved public IPs: ${reserved_count}/${max_reserved_public_ips}"
else
	fail "reserved public IPs: expected exactly ${max_reserved_public_ips}, found ${reserved_count}"
fi

if [[ "$ephemeral_count" -eq "$max_ephemeral_public_ips" ]]; then
	pass "ephemeral public IPs: ${ephemeral_count}/${max_ephemeral_public_ips}"
else
	fail "ephemeral public IPs: expected exactly ${max_ephemeral_public_ips}, found ${ephemeral_count}"
fi

if [[ -z "$unattached_reserved" ]]; then
	pass "reserved public IPs: attached"
else
	fail "unattached reserved public IPs: ${unattached_reserved}"
fi

printf '\nBackup bucket: %s\n' "$bucket_name"
printf 'Bucket approximate-size bytes: %s\n' "$approximate_size"
printf 'Bucket approximate-count: %s\n' "$approximate_count"

if [[ "$approximate_size" =~ ^[0-9]+$ ]]; then
	if (( approximate_size < max_bucket_bytes )); then
		pass "bucket usage: ${approximate_size}/${max_bucket_bytes} bytes"
	else
		fail "bucket usage: ${approximate_size} bytes exceeds ${max_bucket_bytes} bytes"
	fi
else
	fail "bucket usage: approximate-size is missing or non-numeric"
fi

if [[ "$failures" -ne 0 ]]; then
	printf '\n%s limit check(s) failed.\n' "$failures" >&2
	exit 1
fi

printf '\nAll limit checks passed.\n'
