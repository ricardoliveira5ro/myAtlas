#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
  cat <<'EOF'
Usage: rollout.sh <instance1|instance2> [tag]

Pulls GHCR images for the host role, recreates services, and (on instance1)
runs the public smoke test. Intended for systemd-timer pull-based deploys.

Environment:
  ROLLOUT_ENV_FILE   Override env file (default: /srv/myatlas/app/infra/compose/.env.production)
  ROLLOUT_APP_DIR    Override app dir (default: /srv/myatlas/app)
  ROLLOUT_REGISTRY   Override image registry (default: ghcr.io/ricardoliveira5ro/myatlas)
  ROLLOUT_NO_SMOKE   Set to 1 to skip smoke test on instance1
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

role="${1:-}"
tag="${2:-${ROLLOUT_TAG:-main}}"
if [[ "$role" != "instance1" && "$role" != "instance2" ]]; then
  usage >&2
  exit 2
fi

app_dir="${ROLLOUT_APP_DIR:-/srv/myatlas/app}"
env_file="${ROLLOUT_ENV_FILE:-$app_dir/infra/compose/.env.production}"
registry="${ROLLOUT_REGISTRY:-ghcr.io/ricardoliveira5ro/myatlas}"
compose_file="$app_dir/infra/compose/production-${role}.yml"
lock_file="/var/lock/myatlas-rollout-${role}.lock"

if [[ ! -f "$env_file" ]]; then
  printf 'Missing env file: %s\n' "$env_file" >&2
  exit 1
fi
if [[ ! -f "$compose_file" ]]; then
  printf 'Missing compose file: %s\n' "$compose_file" >&2
  exit 1
fi

case "$role" in
  instance1) services=(postgres account web caddy) ;;
  instance2) services=(atlas media social) ;;
esac

mkdir -p "$(dirname "$lock_file")" 2>/dev/null || true
exec 9>"$lock_file"
if ! flock -n 9; then
  printf 'Another rollout is running for %s; exiting.\n' "$role" >&2
  exit 0
fi

log() { printf '[rollout:%s] %s\n' "$role" "$*"; }

read_env() {
  local key="$1"
  sed -n "s/^${key}=//p" "$env_file" | tail -n 1
}

current_tag="$(read_env IMAGE_TAG)"
current_registry="$(read_env IMAGE_REGISTRY)"
log "current registry=${current_registry:-<unset>} tag=${current_tag:-<unset>} target registry=$registry tag=$tag"

tmp_env="$(mktemp)"
cleanup() { rm -f "$tmp_env"; }
trap cleanup EXIT

# Build candidate env without mutating the real env file until rollout succeeds.
cp "$env_file" "$tmp_env"
if grep -q '^IMAGE_REGISTRY=' "$tmp_env"; then
  sed -i "s|^IMAGE_REGISTRY=.*|IMAGE_REGISTRY=${registry}|" "$tmp_env"
else
  printf 'IMAGE_REGISTRY=%s\n' "$registry" >> "$tmp_env"
fi
if grep -q '^IMAGE_TAG=' "$tmp_env"; then
  sed -i "s|^IMAGE_TAG=.*|IMAGE_TAG=${tag}|" "$tmp_env"
else
  printf 'IMAGE_TAG=%s\n' "$tag" >> "$tmp_env"
fi

docker compose -f "$compose_file" --env-file "$tmp_env" config >/dev/null

compose_tmp() {
  docker compose -f "$compose_file" --env-file "$tmp_env" "$@"
}

pull_services=()
for svc in "${services[@]}"; do
  case "$svc" in
    caddy|postgres) ;;
    *) pull_services+=("$svc") ;;
  esac
done

if ((${#pull_services[@]} > 0)); then
  log "pulling: ${pull_services[*]}"
  compose_tmp pull "${pull_services[@]}"
fi

# Only persist target env after images are available.
mv "$tmp_env" "$env_file"
trap - EXIT

compose() {
  docker compose -f "$compose_file" --env-file "$env_file" "$@"
}

log "starting services: ${services[*]}"
if [[ "$role" == "instance1" ]]; then
  compose up -d --wait --wait-timeout 600 postgres
  compose up -d --wait --wait-timeout 600 --remove-orphans account web caddy
else
  compose up -d --wait --wait-timeout 600 --remove-orphans "${services[@]}"
fi

compose ps

if [[ "$role" == "instance1" && "${ROLLOUT_NO_SMOKE:-0}" != "1" ]]; then
  smoke="${ROLLOUT_SMOKE_SCRIPT:-$app_dir/scripts/ops/smoke-test.sh}"
  if [[ ! -x "$smoke" ]]; then
    smoke="/srv/myatlas/bin/smoke-test.sh"
  fi
  if [[ -x "$smoke" ]]; then
    log "running smoke test"
    "$smoke" https://myatlas.services
  else
    log "smoke script not found; skipping"
  fi
fi

log "rollout complete (tag=$tag)"
if [[ -n "${current_tag:-}" && "$current_tag" != "$tag" ]]; then
  log "rollback: $0 $role $current_tag"
fi
