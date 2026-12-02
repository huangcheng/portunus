# Portunus app recipes

TOML Connect recipes (design `2026-11-13-toml-app-catalog-design.md`).

- Filename stem **must** equal `slug` (`[a-z0-9-]{1,64}`).
- Gateway loads this directory at start (`PORTUNUS_APPS_DIR` overrides).
- **Source of truth** for Connect recipes (Mode B). Gateway generates
  `DEFAULT_APPS` from these files at load (`recipes_to_default_apps`).
- When adding an app: edit/add the TOML here (+ icons / skill manifests). Do
  **not** hand-edit a Python `DEFAULT_APPS` list.
- Validate: `cd gateway && uv run pytest tests/test_toml_catalog.py`
