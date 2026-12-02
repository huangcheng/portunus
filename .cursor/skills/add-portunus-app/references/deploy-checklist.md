# Deploy and verify checklist

Use your own SSH host aliases / inventory. Below, `$GATEWAY` is the host that runs the gateway container; `$RUNNERS` is a space-separated list of runner hosts. Overlay paths are wherever you bind-mount the repo (often next to your compose files).

## Sync code

Gateway (bind-mounted overlays + SPA + catalog TOML + `ensure_defaults`):

```bash
# Defaults: HOST=vultr STACK=/opt/stacks/portunus CONTAINER=portunus-portunus-1
deploy/gateway-deploy.sh
# Flags: --no-build  --no-restart  --skip-ensure
# Env:   PORTUNUS_GATEWAY_HOST  PORTUNUS_STACK  PORTUNUS_GATEWAY_CONTAINER
```

This builds the dashboard, rsyncs `gateway/portunus_gateway/`, `catalog/apps/`,
`packages/portunus_skill_bridge/`, and `dashboard/dist/`, restarts the gateway,
waits for `/healthz`, then runs `CatalogStore.ensure_defaults()`.

Runners (**required** after any `portunus_runner`, `portunus_shared` or `portunus_skill_bridge` change):

```bash
deploy/fleet-runner-code.sh runner-a runner-b   # your SSH aliases
```

It rsyncs the three packages to `/opt/stacks/portunus/runner-overlay/` on each host and restarts the runner. `docker-compose.runner.yml` bind-mounts that overlay (and `/var/lib/portunus/vendor-bin` for vendor CLIs), so `docker compose up -d` recreates keep the code. Never `docker cp` code into a runner: it is lost on the next recreate.

json_cli skill trees → every runner host at `/var/lib/portunus/skills/<dir>` (and empty state dir under `/var/lib/portunus/skill-state/<slug>`).

Or kick **Sync fleet** (Workflows page / `POST /api/fleet/providers-update` → always-on `fleet-providers-update`): rclone → skill trees → vendor CLIs discovered from `cli.provision` in skill-bridge manifests → `portunus_skill_bridge` into each runner.

Absolute-path CLIs **and** Node wrappers with a sidecar binary must declare `cli.provision` (`github_release` or `http_file`) so sync installs them for the runner — do not rely on runtime `npx` or a binary that exists only on the host (Contabo `/usr/local/bin` is invisible inside Docker). Sync stores `/usr/local/bin/<x>` dests at `/var/lib/portunus/vendor-bin/<x>` on the host; the runner symlinks them back on start.

Dashboard: `cd dashboard && npm run build`, then rsync `dist/` (and `public/icons/apps/` if icons are not already in the build output).

## Refresh catalog

`deploy/gateway-deploy.sh` already runs `ensure_defaults`. To re-run alone:

```bash
deploy/gateway-deploy.sh --no-build --no-restart
```

Confirm the slug row exists and `spec.manifest.auth` matches the packaged YAML.

## Operator smoke

1. Wait until `GET /api/status` shows `runner_connected: true`.
2. Connect the app in the dashboard (or `POST /api/servers/{id}/skill-auth` with `action: login` / `status`).
3. Expect `logged_in: true` (platform auth) or vaulted secrets saved (bearer).
4. `POST /api/servers/{id}/probe` → tool list non-empty.
5. Enable server (`POST .../enable` with `{"enabled":true}`) so agents see it — dashboard Probe does this automatically.

## Failure signatures

| Symptom | Likely cause |
|---|---|
| Probe `upstream_crash` / Manifest validation error on runner | Stale `portunus_skill_bridge` on that runner |
| Auth works, tools = 0 | Probe never succeeded or server left disabled |
| oauth_link `授权码无效` | Operator scanned authorize URL with vendor 扫一扫 — use Open/Copy browser flow |
| Login URL missing / job not sticky | `browser_capture` off, wrapper never opens `BROWSER` with the printed URL, or status polls not hitting the same runner site |
| Auth OK on host CLI, fails in Connect | Missing `cli.provision` / binary not inside runner container; or keyring-only session (use file store under `STATE_DIR`) |
| Tiny icon | Slug missing from 48×48 `.app-brand-image` CSS list |
| Wrong brand mark | Used parent-account favicon instead of product apple-touch / logo |
| Catalog missing new oauth/http app on live DB | Gateway code stale — re-run `deploy/gateway-deploy.sh` so `ensure_defaults` inserts the seed |
| Still 1 old tool after expanding manifest | `ensure_defaults` refresh + **Probe** again on the connected server |

## Local package check on a runner

```bash
docker exec portunus-portunus-runner-1 python -c '
from portunus_skill_bridge.manifest import load_manifest
from pathlib import Path
import portunus_skill_bridge
p = Path(portunus_skill_bridge.__file__).resolve().parent.parent / "manifests" / "<slug>.example.yaml"
m = load_manifest(p)
print(m.name, m.auth.type, len(m.tools))
'
```
