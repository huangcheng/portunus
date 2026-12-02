"""Reusable catalog connector migrations (stdio/rclone → remote oauth)."""

from __future__ import annotations

from collections.abc import Callable
from typing import Any

from sqlalchemy import delete, select
from sqlalchemy.ext.asyncio import AsyncSession

from .db.models import CatalogApp, Server, Tool, VaultEntry

# Common vault keys left behind by rclone-shim pastes and prior OAuth connects.
RCLONE_OAUTH_PURGE = frozenset(
    {
        "RCLONE_REMOTE_CONFIG",
        "Authorization",
        "portunus.oauth_client_secret",
        "portunus.oauth_refresh_token",
    }
)


async def migrate_catalog_to_seed_oauth(
    session: AsyncSession,
    *,
    slug: str,
    seed: dict[str, Any] | None,
    stale_row: Callable[[CatalogApp], bool],
    stale_server: Callable[[Server], bool],
    purge_vault: frozenset[str],
) -> bool:
    """Rewrite a stale catalog recipe + matching servers to the seed's oauth shape.

    Returns True when the catalog row was migrated (caller commits + logs).
    Linked servers that fail ``stale_server`` are left alone (custom / already remote).
    """
    # Deferred: avoid import cycle with catalog.ensure_defaults → this module.
    from .catalog import _normalize_labels, validate_spec

    if seed is None or seed.get("connection") != "oauth":
        return False
    if not isinstance(seed.get("spec"), dict):
        return False

    row = (
        await session.execute(select(CatalogApp).where(CatalogApp.slug == slug))
    ).scalar_one_or_none()
    if row is None or not stale_row(row):
        return False

    want_spec = validate_spec("oauth", seed["spec"])
    row.connection = "oauth"
    row.description = seed["description"]
    row.tags = _normalize_labels(seed.get("tags"), field="tags")
    row.spec = want_spec

    linked = (
        await session.execute(select(Server).where(Server.slug == slug))
    ).scalars().all()
    for srv in linked:
        if not stale_server(srv):
            continue
        if purge_vault:
            stale_env = (
                await session.execute(
                    select(VaultEntry).where(
                        VaultEntry.server_id == srv.id,
                        VaultEntry.name.in_(sorted(purge_vault)),
                    )
                )
            ).scalars().all()
            for entry in stale_env:
                await session.delete(entry)
        await session.execute(delete(Tool).where(Tool.server_id == srv.id))
        srv.kind = "remote"
        srv.command = None
        srv.args = []
        srv.url = want_spec["url"]
        srv.oauth = {
            k: v for k, v in want_spec.items() if k not in {"url", "setup_hints"}
        }
        srv.has_oauth_refresh = False
        srv.token_expires_at = None
        srv.enabled = False
        srv.vault_version = int(srv.vault_version or 0) + 1
    return True
