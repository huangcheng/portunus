# Portunus — TOML Catalog Mode B (recipes off DEFAULT_APPS)

**Date:** 2026-12-02  
**Status:** design  
**Parent:** `2026-11-13-toml-app-catalog-design.md` (Release B)  
**Related:** `catalog/apps/README.md`, `gateway/portunus_gateway/catalog.py` (`DEFAULT_APPS`, `ensure_defaults`)

## 1. Problem

Recipes are maintained twice: hand-edited `DEFAULT_APPS` in Python and packaged `catalog/apps/*.toml`. Mode A still seeds and migrates from the Python list. That duplicates work, drifts, and blocks treating TOML as the sole recipe authority.

## 2. Intent

Make **on-disk TOML** (`PORTUNUS_APPS_DIR` or packaged `catalog/apps`) the only recipe source operators and deploys edit. The DB holds **live** MCP state (and, temporarily, identity rows if the SPA still needs them). Stop hand-editing `DEFAULT_APPS`.

## 3. Goals

1. Gateway loads recipes from TOML at start (already true via `toml_catalog`); Mode B **serves** those recipes without requiring a parallel Python seed for new apps.
2. **`DEFAULT_APPS` is generated from TOML at gateway start** (or a checked-in generator run in CI) — never hand-edited. Migrations that today key off `DEFAULT_APPS` keep working against the generated list.
3. SPA **Connect by `slug` only**; stop requiring `catalog_apps` integer ids for Connect.
4. `ensure_defaults` shrinks to: connector migrations (`catalog_migrate`), delists, taxonomy backfill, and optional identity upsert — **not** the recipe authoring surface.
5. `test_packaged_apps_cover_default_apps` becomes “generated seeds match TOML” (or is deleted once generation is the only path).

## 4. Non-goals (this Mode B cut)

- Physical `DROP TABLE catalog_apps` (Deferred; table may remain for SQL-read rollback).
- Artifact installers / pin-map / runner ensure changes.
- Removing rclone shim or skill_bridge runtimes.
- Multi-tenant / billing.

## 5. Approaches

| Approach | Tradeoff |
|---|---|
| A. Delete `DEFAULT_APPS`; every caller reads `toml_catalog` loaded set | Touches many call sites; migrations need a seed dict API from loaded TOML |
| B. Generate `DEFAULT_APPS` from TOML at process start | Keeps existing migration/tests shape; one loader; no dual edit |
| C. Keep dual edit until Mode B+ | Status quo debt |

**Chosen: B.** Generate from TOML at gateway start so `ensure_defaults` and egress helpers keep a list-shaped API without hand maintenance.

## 6. Design

### 6.1 Load order

1. Resolve apps dir (`PORTUNUS_APPS_DIR` / packaged).
2. `load_apps_dir` → enabled recipes.
3. Build `DEFAULT_APPS`-compatible list (slug, label, name, description, connection, egress, tags, categories, sort_order, spec) from each recipe.
4. `set_loaded`; start serving `/api/apps` in catalog_mode **B** (`id` = slug).

### 6.2 Connect / SPA

- Connect accepts `slug` only (legacy int `id` → 400 `bad_input` once SPA is cut over).
- Pre-Connect TOML-only recipes appear without a `catalog_apps` row.
- Optional: upsert identity row on successful Connect for rollback to Mode A tooling (not required for B).

### 6.3 ensure_defaults

- No longer “insert every DEFAULT_APPS into empty DB” as the product catalog path for Mode B listing (listing comes from TOML).
- Still runs: `migrate_catalog_to_seed_oauth` and other shape migrations; delists; optional upsert of identity rows for already-connected servers.
- Missing oauth/http/skill_bridge seeds: either insert identity-only rows for Connect bookkeeping or skip DB insert entirely if SPA is slug-only — **builder call: skip DB insert for recipe listing; insert/upsert only when a server exists or Connect needs an int id during transitional A→B.** Prefer: Mode B listing never needs the insert; keep insert only if something else still queries `CatalogApp` by slug for Connect. Audit call sites before deleting the insert loop.

### 6.4 Authoring workflow

1. Add/edit `catalog/apps/<slug>.toml` only.
2. Icons / skill manifests as today.
3. Deploy: `deploy/gateway-deploy.sh` (rsync TOML + restart loads recipes).
4. No Python seed PR churn.

### 6.5 Anti-goals

- A “working” Mode B that still requires editing `catalog.py` for every app.
- Silent dual sources where TOML and generated list can diverge after load.

## 7. Success

- New catalog app = TOML (+ icon/manifest) only; gateway restart surfaces it.
- No hand edits to a Python `DEFAULT_APPS` literal.
- Connect works by slug; Apps page does not depend on SQL int ids.
- Existing migrations (rclone→oauth, etc.) still run from generated seeds.
