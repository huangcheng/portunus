#!/usr/bin/env bash
# Sync gateway overlays from this checkout, rebuild the SPA, restart the gateway,
# and run ensure_defaults so new/migrated catalog seeds appear.
#
#   deploy/gateway-deploy.sh [--no-build] [--no-restart] [--skip-ensure]
#
# Env:
#   PORTUNUS_GATEWAY_HOST         SSH Host alias (default: vultr)
#   PORTUNUS_STACK                Remote compose/overlay root (default: /opt/stacks/portunus)
#   PORTUNUS_GATEWAY_CONTAINER    Gateway container name (default: portunus-portunus-1)
#
# Runners/workers are out of scope: use deploy/fleet-providers-update.sh / Sync fleet UI.
# portunus_shared is synced because the gateway bind-mounts it; restart the worker
# separately if its in-memory imports must pick up shared changes.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# shellcheck source=deploy/lib/runner-overlay.sh
source "$HERE/lib/runner-overlay.sh"

SSH_OPTS=(-o ConnectTimeout=15 -o BatchMode=yes)
HOST="${PORTUNUS_GATEWAY_HOST:-vultr}"
STACK="${PORTUNUS_STACK:-/opt/stacks/portunus}"
STACK="${STACK%/}"
CONTAINER="${PORTUNUS_GATEWAY_CONTAINER:-portunus-portunus-1}"
BUILD=1
RESTART=1
ENSURE=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-build) BUILD=0; shift ;;
    --no-restart) RESTART=0; shift ;;
    --skip-ensure) ENSURE=0; shift ;;
    -h|--help)
      sed -n '2,/^[^#]/p' "$0" | sed '$d'
      exit 0
      ;;
    --)
      shift
      [[ $# -eq 0 ]] || {
        echo "unexpected argument: $1 (hosts via PORTUNUS_GATEWAY_HOST)" >&2
        exit 2
      }
      break
      ;;
    -*)
      echo "unknown option: $1" >&2
      exit 2
      ;;
    *)
      echo "unexpected argument: $1 (hosts via PORTUNUS_GATEWAY_HOST)" >&2
      exit 2
      ;;
  esac
done

for cmd in ssh rsync; do
  command -v "$cmd" >/dev/null || { echo "gateway-deploy: $cmd not found in PATH" >&2; exit 1; }
done
if [[ "$BUILD" -eq 1 ]]; then
  command -v npm >/dev/null || { echo "gateway-deploy: npm not found in PATH" >&2; exit 1; }
fi

[[ "$HOST" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*(@[A-Za-z0-9][A-Za-z0-9._-]*)?$ ]] || {
  echo "PORTUNUS_GATEWAY_HOST must be an ssh alias/hostname (no leading '-', no whitespace): $HOST" >&2
  exit 2
}
overlay_path_ok "$STACK" || {
  echo "PORTUNUS_STACK must be an absolute path of [A-Za-z0-9._/-] without .." >&2
  exit 2
}
container_name_ok "$CONTAINER" || {
  echo "PORTUNUS_GATEWAY_CONTAINER must be a container name" >&2
  exit 2
}

ssh_h() {
  ssh "${SSH_OPTS[@]}" "$HOST" "$@"
}

echo "gateway-deploy: host=$HOST stack=$STACK container=$CONTAINER"

if [[ "$BUILD" -eq 1 ]]; then
  echo "gateway-deploy: building dashboard…"
  (cd "$ROOT/dashboard" && npm run build)
fi

if [[ ! -d "$ROOT/dashboard/dist" || -z "$(ls -A "$ROOT/dashboard/dist")" ]]; then
  echo "gateway-deploy: dashboard/dist missing or empty (run without --no-build)" >&2
  exit 1
fi

for src in \
  "$ROOT/gateway/portunus_gateway" \
  "$ROOT/catalog/apps" \
  "$ROOT/packages/portunus_shared" \
  "$ROOT/packages/portunus_skill_bridge" \
  "$ROOT/gateway/alembic" \
  "$ROOT/gateway/alembic.ini" \
  "$ROOT/dashboard/dist"
do
  [[ -e "$src" ]] || { echo "gateway-deploy: missing $src" >&2; exit 1; }
done

if [[ "$RESTART" -eq 1 ]]; then
  echo "gateway-deploy: checking bind mounts…"
  mount_srcs=$(ssh_h "docker inspect -f '{{range .Mounts}}{{.Source}} {{end}}' $CONTAINER")
  for need in \
    "$STACK/gateway/portunus_gateway" \
    "$STACK/catalog" \
    "$STACK/packages/portunus_shared" \
    "$STACK/packages/portunus_skill_bridge" \
    "$STACK/dashboard/dist"
  do
    case " $mount_srcs " in
      *" $need "*) ;;
      *)
        echo "gateway-deploy: $CONTAINER does not bind-mount $need (synced but not live)" >&2
        exit 1
        ;;
    esac
  done
fi

echo "gateway-deploy: rsync overlays…"
# Package tree: --delete keeps host code aligned with checkout (no operator-owned files).
# --delay-updates reduces mid-sync ImportError windows on the live bind mount.
rsync -az --delete --delay-updates -e "ssh ${SSH_OPTS[*]}" \
  --exclude '__pycache__' --exclude '*.pyc' \
  "$ROOT/gateway/portunus_gateway/" "$HOST:$STACK/gateway/portunus_gateway/"
# Catalog recipes: no --delete — host may keep operator-owned overlays (e.g. EU Infisical URL).
# Host-only leftovers are reported (dry-run) so renames/removals are visible.
host_only="$(
  rsync -ain --delete -e "ssh ${SSH_OPTS[*]}" \
    "$ROOT/catalog/apps/" "$HOST:$STACK/catalog/apps/" \
    | awk '/^\*deleting / { sub(/^\*deleting +/, ""); print }' || true
)"
if [[ -n "$host_only" ]]; then
  echo "gateway-deploy: host-only catalog recipes (not pruned; use manual delete if stale):"
  while IFS= read -r p; do printf '  %s\n' "$p"; done <<<"$host_only"
fi
rsync -az -e "ssh ${SSH_OPTS[*]}" \
  "$ROOT/catalog/apps/" "$HOST:$STACK/catalog/apps/"
rsync -az --delete --delay-updates -e "ssh ${SSH_OPTS[*]}" \
  --exclude '__pycache__' --exclude '*.pyc' --exclude '.venv' --exclude 'tests' \
  "$ROOT/packages/portunus_shared/" "$HOST:$STACK/packages/portunus_shared/"
rsync -az --delete --delay-updates -e "ssh ${SSH_OPTS[*]}" \
  --exclude '__pycache__' --exclude '*.pyc' --exclude '.venv' --exclude 'tests' \
  "$ROOT/packages/portunus_skill_bridge/" "$HOST:$STACK/packages/portunus_skill_bridge/"
rsync -az --delete --delay-updates -e "ssh ${SSH_OPTS[*]}" \
  --exclude '__pycache__' --exclude '*.pyc' \
  "$ROOT/gateway/alembic/" "$HOST:$STACK/gateway/alembic/"
rsync -az -e "ssh ${SSH_OPTS[*]}" \
  "$ROOT/gateway/alembic.ini" "$HOST:$STACK/gateway/alembic.ini"
rsync -az --delete --delay-updates -e "ssh ${SSH_OPTS[*]}" \
  "$ROOT/dashboard/dist/" "$HOST:$STACK/dashboard/dist/"

if [[ "$RESTART" -eq 1 ]]; then
  echo "gateway-deploy: restarting $CONTAINER…"
  ssh_h "docker restart $CONTAINER"
  ready=0
  for i in $(seq 1 45); do
    if ssh_h "docker exec $CONTAINER python -c \"import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/healthz', timeout=3)\"" \
      >/dev/null 2>&1; then
      echo "gateway-deploy: healthy after ~$((i * 2))s"
      ready=1
      break
    fi
    sleep 2
  done
  if [[ "$ready" -ne 1 ]]; then
    echo "gateway-deploy: gateway did not become healthy" >&2
    exit 1
  fi
fi

if [[ "$ENSURE" -eq 1 ]]; then
  echo "gateway-deploy: ensure_defaults…"
  # Mirror gateway lifespan: resolve apps dir → load/set_loaded → refresh seeds → ensure_defaults.
  # Also run migrations so --no-restart still applies alembic revisions synced above.
  # Pipe over stdin so the remote shell does not re-expand the Python source.
  ssh_h "docker exec -i $CONTAINER python -" <<'PY'
import asyncio
import os
from portunus_gateway.catalog import CatalogStore, DEFAULT_APPS, set_default_apps
from portunus_gateway.db.session import async_session
from portunus_gateway.toml_catalog import load_apps_dir, recipes_to_default_apps, resolve_apps_dir, set_loaded
from sqlalchemy import func, select
from portunus_gateway.db.models import CatalogApp

if os.environ.get("PORTUNUS_SKIP_MIGRATE") != "1":
    from portunus_gateway.main import run_migrations
    run_migrations()

apps_dir = resolve_apps_dir()
if apps_dir is None:
    raise SystemExit("no catalog apps dir (PORTUNUS_APPS_DIR / packaged)")
loaded = load_apps_dir(apps_dir)
broken = [r.stem for r in loaded.recipes if any(x.startswith("parse:") for x in r.disable_reasons)]
if broken:
    # Warn only: host-only operator overlays can be stale; gateway already disabled them.
    print("warn: recipe(s) failed to parse:", broken)
set_loaded(loaded)
set_default_apps(recipes_to_default_apps(loaded))
if not DEFAULT_APPS:
    raise SystemExit(f"no enabled recipes loaded from {apps_dir}")

async def main():
    n = await CatalogStore(async_session).ensure_defaults()
    async with async_session() as s:
        count = (await s.execute(select(func.count()).select_from(CatalogApp))).scalar_one()
    print(
        "ensure_defaults",
        n,
        "catalog_apps",
        count,
        "default_seeds",
        len(DEFAULT_APPS),
        "digest",
        loaded.digest[:12],
    )
asyncio.run(main())
PY
fi

echo "gateway-deploy: done"
