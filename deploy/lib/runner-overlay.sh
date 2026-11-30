# Shared by fleet-runner-code.sh and fleet-providers-update.sh (source it; needs SSH_OPTS).
#
# Runner code lives in $OVERLAY/<name> on each host and is bind-mounted read-only into
# the runner (docker-compose.runner.yml). The mount is live, so uploads go to a per-run
# staging dir first and are published under a host flock only after every upload succeeded.
# Bind-mounted dirs cannot be renamed under a live mount; flock serializes publishers.

RUNNER_VENDOR_BIN=/var/lib/portunus/vendor-bin
RUNNER_OVERLAY_LOCK=/var/lock/portunus-runner-overlay.lock
# Must match the ./runner-overlay sources in docker-compose.runner.yml (project dir).
DEFAULT_RUNNER_OVERLAY=/opt/stacks/portunus/runner-overlay

# name|container_target — must match docker-compose.runner.yml volume targets.
# Dependencies first, consumer last: a live runner must not see new runner against old shared.
RUNNER_CODE_PACKAGES=(
  "portunus_shared|/app/packages/portunus_shared/portunus_shared"
  "portunus_skill_bridge|/app/packages/portunus_skill_bridge"
  "portunus_runner|/app/runner/portunus_runner"
)

# Reject .. segments / empty overlay roots (callers pass this into remote rsync --delete).
overlay_path_ok() {
  local p="${1%/}" seg segs
  [[ "$p" =~ ^/[A-Za-z0-9._/-]+$ ]] || return 1
  # Every segment must be a real name: "//", "/.", ".." would let rsync --delete reach
  # the filesystem root or a sibling (portable; BSD realpath has no -m).
  IFS=/ read -r -a segs <<<"${p#/}"
  [[ ${#segs[@]} -ge 1 ]] || return 1
  for seg in "${segs[@]}"; do
    [[ -n "$seg" && "$seg" != "." && "$seg" != ".." ]] || return 1
  done
}

# Docker's own rule: alphanumeric first, so a name is never parsed as an option.
container_name_ok() {
  [[ -z "${1:-}" || "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]
}

# Prefer PORTUNUS_SKILL_BRIDGE_SRC, then $1/packages/..., then the image path.
resolve_skill_bridge_src() {
  local root="${1:-}"
  if [[ -n "${PORTUNUS_SKILL_BRIDGE_SRC:-}" && -d "${PORTUNUS_SKILL_BRIDGE_SRC}" ]]; then
    printf '%s\n' "$PORTUNUS_SKILL_BRIDGE_SRC"
    return 0
  fi
  local cand candidates=()
  [[ -n "$root" ]] && candidates+=("$root/packages/portunus_skill_bridge")
  candidates+=(/app/packages/portunus_skill_bridge)
  for cand in "${candidates[@]}"; do
    if [[ -d "$cand" ]]; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

# Local layout check before any upload (same rules as the remote publish guard).
overlay_src_ok() {
  local name="$1" src="$2"
  case "$name" in
    portunus_skill_bridge)
      [[ -f "$src/portunus_skill_bridge/__init__.py" && -f "$src/pyproject.toml" ]] || {
        echo "FAIL: $src has the wrong layout (need pyproject.toml + portunus_skill_bridge/__init__.py)" >&2
        return 1
      }
      ;;
    *)
      [[ -f "$src/__init__.py" ]] || {
        echo "FAIL: $src looks empty (missing __init__.py)" >&2
        return 1
      }
      ;;
  esac
}

# remote_bash host script args... — the script goes over stdin, so the remote login shell
# only parses `bash -s -- <args>`; callers pass validated plain paths/names.
remote_bash() {
  local host="$1" script="$2"
  shift 2
  ssh "${SSH_OPTS[@]}" "$host" "bash -s -- $(printf '%q ' "$@")" <<<"$script"
}

# overlay_sync host overlay name src [name src ...] — stage every package, then under a
# host flock publish them all into the live overlay.
overlay_sync() {
  local host="$1" overlay="$2"
  shift 2
  [[ $# -ge 2 && $(( $# % 2 )) -eq 0 ]] || {
    echo "overlay_sync: need name src pairs" >&2
    return 2
  }
  overlay_path_ok "$overlay" || {
    echo "overlay path must be absolute [A-Za-z0-9._/-] without ..: $overlay" >&2
    return 2
  }
  local run_id names=() pairs=("$@")
  # Fail fast on a bad local tree before any upload.
  while [[ $# -ge 2 ]]; do
    [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]] || {
      echo "overlay_sync: invalid package name: $1" >&2
      return 2
    }
    overlay_src_ok "$1" "$2" || return 1
    shift 2
  done
  set -- "${pairs[@]}"
  # Entropy so two deployers in the same second cannot share a staging tree.
  run_id="$(date +%s).$$.$RANDOM.$(openssl rand -hex 4 2>/dev/null || echo "$RANDOM$RANDOM")"
  while [[ $# -ge 2 ]]; do
    local name="$1" src="$2"
    shift 2
    names+=("$name")
    remote_bash "$host" 'mkdir -p "$1"' "$overlay/.staging/$run_id/$name" || {
      remote_bash "$host" 'rm -rf "$1"' "$overlay/.staging/$run_id" || true
      return 1
    }
    if ! rsync -az --delete \
      --exclude '__pycache__' --exclude '*.pyc' --exclude '.venv' --exclude 'tests' \
      -e "ssh ${SSH_OPTS[*]}" "$src/" "$host:$overlay/.staging/$run_id/$name/"; then
      remote_bash "$host" 'rm -rf "$1"' "$overlay/.staging/$run_id" || true
      return 1
    fi
  done
  remote_bash "$host" 'set -euo pipefail
overlay=$1 vendor_bin=$2 lock=$3 run_id=$4; shift 4
mkdir -p "$vendor_bin" "$(dirname "$lock")" "$overlay/.staging"
# Clean this run'\''s staging on every exit (including lock timeout).
trap '\''rm -rf "$overlay/.staging/$run_id"'\'' EXIT
exec 9>"$lock"
flock -w 120 9 || { echo "could not lock runner overlay ($lock)" >&2; exit 1; }
# Drop leftover staging trees from failed earlier runs (wide window: dir mtime stops
# advancing once rsync has created its top-level entries).
find "$overlay/.staging" -mindepth 1 -maxdepth 1 -type d ! -name "$run_id" -mmin +720 -exec rm -rf {} + 2>/dev/null || true
# Validate every staged tree before touching the live overlay.
for name in "$@"; do
  staged="$overlay/.staging/$run_id/$name"
  case "$name" in
    portunus_skill_bridge)
      [[ -f "$staged/portunus_skill_bridge/__init__.py" && -f "$staged/pyproject.toml" ]] || {
        echo "FAIL: staged $name has the wrong layout (need pyproject.toml + portunus_skill_bridge/__init__.py)" >&2
        exit 1
      }
      ;;
    *)
      [[ -f "$staged/__init__.py" ]] || {
        echo "FAIL: staged $name looks empty (missing __init__.py)" >&2
        exit 1
      }
      ;;
  esac
done
for name in "$@"; do
  staged="$overlay/.staging/$run_id/$name"
  mkdir -p "$overlay/$name"
  if ! rsync -a --delete --delay-updates "$staged/" "$overlay/$name/"; then
    echo "FAIL: publish $name into $overlay/$name (overlay may be incomplete)" >&2
    exit 1
  fi
done' "$overlay" "$RUNNER_VENDOR_BIN" "$RUNNER_OVERLAY_LOCK" "$run_id" "${names[@]}"
}

# runner_restart host container mount... — mount is "target=source". Restarts the runner
# once it is known to bind-mount every given dir, then requires it to stay up. Prints a
# NOTE and succeeds when the host has no runner container at all (staged for first up).
# `docker restart` keeps the container's image; a rebuilt image needs `docker compose up -d`.
runner_restart() {
  local host="$1" container="$2"
  shift 2
  remote_bash "$host" 'set -euo pipefail
lock=$1 container=$2; shift 2
# Same lock as publishing: never restart while another deployer rewrites the overlay.
mkdir -p "$(dirname "$lock")"
exec 9>"$lock"
flock -w 120 9 || { echo "could not lock runner overlay ($lock)" >&2; exit 1; }
if [[ -z "$container" ]]; then
  # Prefer running matches; stopped-only matches fail (published but not live).
  if ! running=$(docker ps --format "{{.Names}}") || ! all=$(docker ps -a --format "{{.Names}}"); then
    echo "docker ps failed on this host; is docker reachable?" >&2
    exit 1
  fi
  mapfile -t found < <(grep -E "portunus.*runner" <<<"$running" || true)
  if [[ ${#found[@]} -gt 1 ]]; then
    echo "several running runner containers (${found[*]}); set PORTUNUS_RUNNER_CONTAINER" >&2
    exit 1
  fi
  container=${found[0]:-}
  if [[ -z "$container" ]]; then
    mapfile -t stopped < <(grep -E "portunus.*runner" <<<"$all" || true)
    if [[ ${#stopped[@]} -gt 0 ]]; then
      echo "FAIL: runner container(s) exist but are not running (${stopped[*]}); code published but not live" >&2
      exit 1
    fi
    echo "NOTE: no runner container on this host; code is staged for the first up"
    exit 0
  fi
fi
if ! state=$(docker inspect -f "{{.State.Status}}" "$container" 2>/dev/null); then
  echo "FAIL: cannot inspect runner container '\''$container'\'' (wrong name, or docker unreachable)" >&2
  exit 1
fi
if [[ "$state" != running ]]; then
  echo "FAIL: runner container '\''$container'\'' is $state (not running); code published but not live" >&2
  exit 1
fi
norm() { realpath -m "$1" 2>/dev/null || echo "$1"; }
mounts=$(docker inspect -f "{{range .Mounts}}{{.Destination}}={{.Source}}{{println}}{{end}}" "$container")
missing=()
for want in "$@"; do
  t=${want%%=*}; s=${want#*=}; ns=$(norm "$s"); ok=0
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    mt=${line%%=*}; ms=${line#*=}
    if [[ "$mt" == "$t" && "$(norm "$ms")" == "$ns" ]]; then ok=1; break; fi
  done <<<"$mounts"
  [[ "$ok" -eq 1 ]] || missing+=("$want")
done
if [[ ${#missing[@]} -gt 0 ]]; then
  echo "$container does not bind-mount (target=source):" >&2
  printf "  %s\n" "${missing[@]}" >&2
  echo "The code is published but not live: update docker-compose.runner.yml and recreate." >&2
  exit 1
fi
docker restart "$container" >/dev/null
before=$(docker inspect -f "{{.RestartCount}}" "$container")
# Lock only covers publish→restart; release before the poll so other deployers can publish.
exec 9>&-
ok=0
for _ in 1 2 3 4 5 6 7 8; do
  sleep 5
  state=$(docker inspect -f "{{.State.Running}} {{.RestartCount}}" "$container")
  if [[ "$state" != "true $before" ]]; then
    echo "FAIL: $container is not staying up after restart (docker logs $container)" >&2
    exit 1
  fi
  ok=$((ok + 1))
  [[ "$ok" -ge 4 ]] && break  # ~20s stable; crash-loops show up as RestartCount changes
done
echo "OK: $container"' "$RUNNER_OVERLAY_LOCK" "$container" "$@"
}
