# TOML Catalog Mode B Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make packaged/override TOML the sole recipe authority; generate list-shaped seeds at load; Connect by slug only.

**Architecture:** At gateway start, `load_apps_dir` builds a `DEFAULT_APPS`-compatible list from TOML. Registry and `ensure_defaults` consume that list. SPA drops int-id Connect. Hand-edited `DEFAULT_APPS` literal is removed.

**Tech Stack:** `portunus_gateway.toml_catalog`, `catalog.py`, `registry.py`, `operator_api.py`, dashboard Apps Connect.

**Spec:** `docs/superpowers/specs/2026-12-02-toml-catalog-mode-b-design.md`

## Global Constraints

- Generate seeds from TOML at process start — do not hand-edit Python recipe lists.
- Parent design `2026-11-13-toml-app-catalog-design.md` Release B semantics for catalog_mode B.
- No physical `DROP TABLE catalog_apps` in this cut.
- `migrate_catalog_to_seed_oauth` and delists keep working against generated seeds.
- Deploy path remains `deploy/gateway-deploy.sh` (TOML rsync + restart).

## Review Focus

- Loaded TOML with a new slug appears on `GET /api/apps` without a prior `CatalogApp` row.
- Connect with only `slug` succeeds; Connect with legacy int `id` returns 400 after SPA cutover.
- Generated seed `spec` passes `validate_spec` for every packaged TOML.
- rclone→oauth migrations still fire when generated seed is oauth and DB row is rclone-stale.
- Hand-edited `DEFAULT_APPS` literal is gone; CI fails if someone reintroduces a dual-maintained list.

---

### Task 1: Generate seeds from loaded TOML

**Files:**
- Modify: `gateway/portunus_gateway/toml_catalog.py`
- Modify: `gateway/portunus_gateway/catalog.py` (replace literal `DEFAULT_APPS` with getter / module assign after load)
- Modify: `gateway/portunus_gateway/main.py` (load order)
- Test: `gateway/tests/test_toml_catalog.py`

**Interfaces:**
- Produces: `recipes_to_default_apps(loaded) -> list[dict]`
- Produces: `set_default_apps(apps: list[dict])` or assign `catalog.DEFAULT_APPS = …` after load
- Consumes: existing `load_apps_dir` / `set_loaded`

- [x] **Step 1: Failing test** — `test_recipes_to_default_apps_maps_pcloud_oauth_url` asserting generated entry matches `catalog/apps/pcloud.toml` url/connection

- [x] **Step 2: Implement mapper + wire main.py load before CatalogStore.ensure_defaults**

- [x] **Step 3: Run** `cd gateway && uv run pytest tests/test_toml_catalog.py tests/test_egress.py -q`

- [ ] **Step 4: Commit** `catalog: generate DEFAULT_APPS from TOML at gateway start`

---

### Task 2: Retire hand-edited DEFAULT_APPS literal

**Files:**
- Modify: `gateway/portunus_gateway/catalog.py` (delete the big list; keep manifests helpers / RCLONE_SHIM / migrations)
- Modify: `gateway/tests/test_packaged_apps_cover_default_apps` → assert generator round-trip
- Modify: `.cursor/skills/add-portunus-app/SKILL.md`, `catalog/apps/README.md`, `AGENTS.md`

- [x] **Step 1: Failing test** — packaged TOML count == `len(DEFAULT_APPS)` after load fixture

- [x] **Step 2: Remove literal; update docs to “edit TOML only”**

- [x] **Step 3: Run** `cd gateway && uv run pytest tests/test_toml_catalog.py tests/test_skill_bridge_catalog.py -q`

- [ ] **Step 4: Commit** `catalog: drop hand-maintained DEFAULT_APPS literal`

---

### Task 3: catalog_mode B + slug-only Connect

**Files:**
- Modify: `gateway/portunus_gateway/operator_api.py` / apps list handlers
- Modify: `gateway/portunus_gateway/registry.py` (recipe lookups prefer loaded TOML)
- Modify: `dashboard/src/` Apps Connect callers (pass `slug`, not int id)
- Test: gateway operator API tests + dashboard typecheck

**Interfaces:**
- Produces: `GET /api/apps` includes `"catalog_mode": "B"`; recipe `id` = slug string
- Produces: Connect body `{ "slug": "…" }` only

- [x] **Step 1: Failing tests** for mode B payload and Connect-by-slug

- [x] **Step 2: Implement API + SPA**

- [x] **Step 3: Run** gateway API tests + `cd dashboard && npm run build`

- [ ] **Step 4: Commit** `catalog: Mode B slug Connect; stop requiring catalog_apps int ids`

---

### Task 4: Shrink ensure_defaults insert path

**Files:**
- Modify: `gateway/portunus_gateway/catalog.py` (`ensure_defaults`)
- Test: migration tests still green; empty-DB listing comes from TOML load not insert

- [x] **Step 1: Audit CatalogApp reads used for Apps listing vs Connect**

- [x] **Step 2: Remove or gate empty-DB full-seed insert when catalog_mode B**

- [x] **Step 3: Run** full `gateway/tests/test_skill_bridge_catalog.py` + toml/egress

- [ ] **Step 4: Commit** `catalog: ensure_defaults migrations-only under Mode B`

---

### Task 5: Deploy smoke

- [x] **Step 1: `deploy/gateway-deploy.sh` on vultr** (2026-12-04: healthy; ensure_defaults 0; 42 seeds; digest 9f29a3639e90)

- [x] **Step 2: Confirm new TOML-only slug appears after restart without Python edit** (Mode B list: `id`/`slug` string ids; `catalog_mode` B; `catalog_readonly` true; no hand-edited `DEFAULT_APPS` literal)

- [x] **Step 3: Connect one oauth app by slug; Probe** (production `pcloud` already Connected with `recipe_slug=pcloud`, 22 tools; live HTTP re-probe blocked by Turnstile on password login)
