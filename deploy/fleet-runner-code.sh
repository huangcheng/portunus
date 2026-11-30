#!/usr/bin/env bash
# Deploy runner code (portunus_runner, portunus_shared, portunus_skill_bridge) from
# this checkout to each runner host's overlay dir, then restart the runner.
#
# docker-compose.runner.yml bind-mounts the overlay read-only over the image's copy,
# so the code survives `docker compose up -d` recreates. The image only needs a
# rebuild when Python dependencies change.
#
#   deploy/fleet-runner-code.sh [--no-restart] host [host ...]
#   PORTUNUS_FLEET_HOSTS="runner-a runner-b" deploy/fleet-runner-code.sh
#
# Restart keeps the container's image: after rebuilding it, use `docker compose up -d`.
#
# --no-restart only publishes the code (e.g. before switching a host to the overlay
# compose); otherwise the runner must mount every overlay dir plus
# /var/lib/portunus/vendor-bin and stay up after the restart.
#
# Env:
#   PORTUNUS_RUNNER_OVERLAY    Host overlay dir (default /opt/stacks/portunus/runner-overlay);
#                              must match the ./runner-overlay sources in docker-compose.runner.yml
#   PORTUNUS_RUNNER_CONTAINER  Runner container name (required if a host runs several)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
SSH_OPTS=(-o ConnectTimeout=15 -o BatchMode=yes)
if [[ ! -r "$HERE/lib/runner-overlay.sh" ]]; then
  echo "missing $HERE/lib/runner-overlay.sh: re-sync deploy/ (with deploy/lib) to this host" >&2
  exit 2
fi
# shellcheck source=deploy/lib/runner-overlay.sh
source "$HERE/lib/runner-overlay.sh"
OVERLAY="${PORTUNUS_RUNNER_OVERLAY:-$DEFAULT_RUNNER_OVERLAY}"
OVERLAY="${OVERLAY%/}"
RESTART=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-restart) RESTART=0; shift ;;
    -h|--help) sed -n '2,/^[^#]/p' "$0" | sed '$d'; exit 0 ;;
    --) shift; break ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
if [[ $# -eq 0 && -n "${PORTUNUS_FLEET_HOSTS:-}" ]]; then
  # shellcheck disable=SC2206
  set -- $PORTUNUS_FLEET_HOSTS
fi
[[ $# -ge 1 ]] || { echo "usage: $0 [--no-restart] host [host ...]  (or PORTUNUS_FLEET_HOSTS)" >&2; exit 2; }
for h in "$@"; do
  if [[ "$h" == -* ]]; then
    echo "unexpected option after hosts: $h (options must precede host names)" >&2
    exit 2
  fi
done
overlay_path_ok "$OVERLAY" || {
  echo "PORTUNUS_RUNNER_OVERLAY must be an absolute path of [A-Za-z0-9._/-] without .." >&2
  exit 2
}
CONTAINER="${PORTUNUS_RUNNER_CONTAINER:-}"
container_name_ok "$CONTAINER" || {
  echo "PORTUNUS_RUNNER_CONTAINER must be a container name" >&2
  exit 2
}

SYNC_ARGS=()
# portunus_runner.vendor_bin links CLIs from vendor-bin, so its mount is required too.
MOUNTS=("$RUNNER_VENDOR_BIN=$RUNNER_VENDOR_BIN")
for entry in "${RUNNER_CODE_PACKAGES[@]}"; do
  IFS='|' read -r name target <<<"$entry"
  case "$name" in
    portunus_runner) src="$ROOT/runner/portunus_runner" ;;
    portunus_shared) src="$ROOT/packages/portunus_shared/portunus_shared" ;;
    portunus_skill_bridge) src="$(resolve_skill_bridge_src "$ROOT")" || {
      echo "missing portunus_skill_bridge package" >&2; exit 2; } ;;
    *) echo "unknown package $name in RUNNER_CODE_PACKAGES" >&2; exit 2 ;;
  esac
  [[ -d "$src" ]] || { echo "missing source $src" >&2; exit 2; }
  SYNC_ARGS+=("$name" "$src")
  MOUNTS+=("$target=$OVERLAY/$name")
done

fail=0
for host in "$@"; do
  echo "=== runner code → $host ==="
  ok=1
  if ! overlay_sync "$host" "$OVERLAY" "${SYNC_ARGS[@]}"; then
    echo "FAIL: sync on $host" >&2
    ok=0
  elif [[ "$RESTART" -eq 0 ]]; then
    echo "published (not restarted)"
  elif ! runner_restart "$host" "$CONTAINER" "${MOUNTS[@]}"; then
    ok=0
  fi
  if [[ "$ok" -ne 1 ]]; then
    echo "FAIL: $host" >&2
    fail=1
  fi
done

[[ "$fail" -eq 0 ]] || { echo "fleet-runner-code: one or more hosts failed" >&2; exit 1; }
echo "fleet-runner-code: all hosts ok"
