"""list_apps merges TOML recipes with catalog_apps ids (mode A)."""

from __future__ import annotations

from pathlib import Path

import pytest

from portunus_gateway.toml_catalog import load_apps_dir, set_loaded


@pytest.fixture(autouse=True)
def _clear_loaded_catalog() -> None:
    set_loaded(None)
    yield
    set_loaded(None)


@pytest.mark.anyio
async def test_list_apps_prefers_toml_when_loaded(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("PORTUNUS_CATALOG_MODE", "A")
    apps = tmp_path / "apps"
    apps.mkdir()
    (apps / "httpapp.toml").write_text(
        'slug = "httpapp"\n'
        'label = "HTTP App"\n'
        'description = "d"\n'
        'connection = "http"\n'
        "popular = false\n"
        "categories = []\n"
        "tags = []\n"
        "sort_order = 5\n"
        "\n"
        "[spec]\n"
        'url = "https://example.com/mcp"\n',
        encoding="utf-8",
    )
    set_loaded(load_apps_dir(apps))

    from portunus_gateway.catalog import CatalogStore
    from portunus_gateway.db.models import Base
    from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

    engine = create_async_engine("sqlite+aiosqlite:///:memory:")
    async with engine.begin() as conn:
        await conn.run_sync(Base.metadata.create_all)
    sf = async_sessionmaker(engine, expire_on_commit=False)
    store = CatalogStore(sf)
    apps_list = await store.list_apps()
    slugs = [a["slug"] for a in apps_list]
    assert "httpapp" in slugs
    row = next(a for a in apps_list if a["slug"] == "httpapp")
    assert row["id"] is None  # no catalog_apps row yet
    assert row["catalog_mode"] == "A"
    assert row["label"] == "HTTP App"
    set_loaded(None)
    await engine.dispose()


@pytest.mark.anyio
async def test_list_apps_hides_delisted_toml_slug(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Stale catalog/apps/qqmail.toml must not resurrect a delisted card."""
    monkeypatch.setenv("PORTUNUS_CATALOG_MODE", "A")
    apps = tmp_path / "apps"
    apps.mkdir()
    (apps / "qqmail.toml").write_text(
        'slug = "qqmail"\n'
        'label = "QQ Mail"\n'
        'description = "stale official mcp"\n'
        'connection = "oauth"\n'
        "popular = true\n"
        "categories = []\n"
        "tags = []\n"
        "sort_order = 1\n"
        "\n"
        "[spec]\n"
        'url = "https://api.mail.qq.com/mcp"\n'
        'authorize_url = "https://wx.mail.qq.com/oauth/authorize"\n'
        'token_url = "https://wx.mail.qq.com/oauth/token"\n'
        "scopes = [\"mail:read\"]\n",
        encoding="utf-8",
    )
    (apps / "qqmail-imap.toml").write_text(
        'slug = "qqmail-imap"\n'
        'label = "QQ Mail"\n'
        'description = "himalaya"\n'
        'connection = "http"\n'
        "popular = true\n"
        "categories = []\n"
        "tags = []\n"
        "sort_order = 2\n"
        "\n"
        "[spec]\n"
        'url = "https://example.invalid/mcp"\n',
        encoding="utf-8",
    )
    set_loaded(load_apps_dir(apps))

    from portunus_gateway.catalog import CatalogStore
    from portunus_gateway.db.models import Base
    from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

    engine = create_async_engine("sqlite+aiosqlite:///:memory:")
    async with engine.begin() as conn:
        await conn.run_sync(Base.metadata.create_all)
    sf = async_sessionmaker(engine, expire_on_commit=False)
    store = CatalogStore(sf)
    apps_list = await store.list_apps()
    slugs = [a["slug"] for a in apps_list]
    assert "qqmail" not in slugs
    assert "qqmail-imap" in slugs
    set_loaded(None)
    await engine.dispose()


@pytest.mark.anyio
async def test_list_apps_mode_b_id_is_slug(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("PORTUNUS_CATALOG_MODE", "B")
    apps = tmp_path / "apps"
    apps.mkdir()
    (apps / "httpapp.toml").write_text(
        'slug = "httpapp"\n'
        'label = "HTTP App"\n'
        'description = "d"\n'
        'connection = "http"\n'
        "popular = false\n"
        "categories = []\n"
        "tags = []\n"
        "sort_order = 5\n"
        "\n"
        "[spec]\n"
        'url = "https://example.com/mcp"\n',
        encoding="utf-8",
    )
    set_loaded(load_apps_dir(apps))

    from portunus_gateway.catalog import CatalogStore
    from portunus_gateway.db.models import Base
    from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

    engine = create_async_engine("sqlite+aiosqlite:///:memory:")
    async with engine.begin() as conn:
        await conn.run_sync(Base.metadata.create_all)
    sf = async_sessionmaker(engine, expire_on_commit=False)
    store = CatalogStore(sf)
    apps_list = await store.list_apps()
    row = next(a for a in apps_list if a["slug"] == "httpapp")
    assert row["id"] == "httpapp"
    assert row["catalog_mode"] == "B"
    set_loaded(None)
    await engine.dispose()


@pytest.mark.anyio
async def test_ensure_defaults_skips_full_seed_in_mode_b(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("PORTUNUS_CATALOG_MODE", "B")
    apps = tmp_path / "apps"
    apps.mkdir()
    (apps / "httpapp.toml").write_text(
        'slug = "httpapp"\n'
        'label = "HTTP App"\n'
        'description = "d"\n'
        'connection = "http"\n'
        "popular = false\n"
        "categories = []\n"
        "tags = []\n"
        "sort_order = 5\n"
        "\n"
        "[spec]\n"
        'url = "https://example.com/mcp"\n',
        encoding="utf-8",
    )
    loaded = load_apps_dir(apps)
    set_loaded(loaded)

    from portunus_gateway.catalog import CatalogStore, set_default_apps
    from portunus_gateway.db.models import Base, CatalogApp
    from portunus_gateway.toml_catalog import recipes_to_default_apps
    from sqlalchemy import select
    from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

    # Align DEFAULT_APPS with the tiny loaded set (not packaged recipes).
    set_default_apps(recipes_to_default_apps(loaded))
    engine = create_async_engine("sqlite+aiosqlite:///:memory:")
    async with engine.begin() as conn:
        await conn.run_sync(Base.metadata.create_all)
    sf = async_sessionmaker(engine, expire_on_commit=False)
    store = CatalogStore(sf)
    inserted = await store.ensure_defaults()
    assert inserted == 0
    async with sf() as s:
        rows = (await s.execute(select(CatalogApp))).scalars().all()
    # http (non-skill_bridge) is not inserted under Mode B; listing still comes from TOML.
    assert rows == []
    listed = await store.list_apps()
    assert [a["slug"] for a in listed] == ["httpapp"]
    assert listed[0]["catalog_readonly"] is True
    set_loaded(None)
    await engine.dispose()


@pytest.mark.anyio
async def test_ensure_defaults_mode_b_still_inserts_skill_bridge(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """skill_bridge still needs CatalogApp rows for PORTUNUS_MANIFEST injection."""
    monkeypatch.setenv("PORTUNUS_CATALOG_MODE", "B")
    apps = tmp_path / "apps"
    apps.mkdir()
    (apps / "httpapp.toml").write_text(
        'slug = "httpapp"\n'
        'label = "HTTP App"\n'
        'description = "d"\n'
        'connection = "http"\n'
        "popular = false\n"
        "categories = []\n"
        "tags = []\n"
        "sort_order = 5\n"
        "\n"
        "[spec]\n"
        'url = "https://example.com/mcp"\n',
        encoding="utf-8",
    )
    loaded = load_apps_dir(apps)
    set_loaded(loaded)

    from portunus_gateway.catalog import (
        WEREAD_MANIFEST,
        CatalogStore,
        SKILL_BRIDGE_ARGS,
        SKILL_BRIDGE_COMMAND,
        set_default_apps,
    )
    from portunus_gateway.db.models import Base, CatalogApp
    from sqlalchemy import select
    from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

    set_default_apps(
        [
            {
                "slug": "httpapp",
                "label": "HTTP App",
                "name": "HTTP App",
                "description": "d",
                "connection": "http",
                "popular": False,
                "categories": [],
                "tags": [],
                "sort_order": 5,
                "spec": {"url": "https://example.com/mcp"},
            },
            {
                "slug": "weread",
                "label": "WeRead",
                "name": "WeRead",
                "description": "d",
                "connection": "skill_bridge",
                "popular": False,
                "categories": [],
                "tags": [],
                "sort_order": 6,
                "spec": {
                    "manifest": WEREAD_MANIFEST,
                    "secrets": [{"name": "WEREAD_API_KEY", "label": "API key"}],
                    "command": SKILL_BRIDGE_COMMAND,
                    "args": list(SKILL_BRIDGE_ARGS),
                },
            },
        ]
    )
    engine = create_async_engine("sqlite+aiosqlite:///:memory:")
    async with engine.begin() as conn:
        await conn.run_sync(Base.metadata.create_all)
    sf = async_sessionmaker(engine, expire_on_commit=False)
    store = CatalogStore(sf)
    added = await store.ensure_defaults()
    assert added >= 1
    async with sf() as s:
        rows = (await s.execute(select(CatalogApp))).scalars().all()
    slugs = {r.slug for r in rows}
    assert "weread" in slugs
    assert "httpapp" not in slugs
    set_loaded(None)
    await engine.dispose()


@pytest.mark.anyio
async def test_mode_b_connect_by_slug_without_catalog_row(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Mode B: TOML-only recipe is Connectable with recipe_slug; no catalog_apps row."""
    import os

    from portunus_gateway.db.models import Base, CatalogApp
    from portunus_gateway.registry import Registry
    from portunus_gateway.runner_pool import RunnerPool
    from portunus_gateway.vault import Vault
    from sqlalchemy import select
    from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

    monkeypatch.setenv("PORTUNUS_CATALOG_MODE", "B")
    apps = tmp_path / "apps"
    apps.mkdir()
    (apps / "httpapp.toml").write_text(
        'slug = "httpapp"\n'
        'label = "HTTP App"\n'
        'description = "d"\n'
        'connection = "http"\n'
        "popular = false\n"
        "categories = []\n"
        "tags = []\n"
        "sort_order = 5\n"
        "\n"
        "[spec]\n"
        'url = "https://example.com/mcp"\n',
        encoding="utf-8",
    )
    set_loaded(load_apps_dir(apps))
    engine = create_async_engine("sqlite+aiosqlite:///:memory:")
    try:
        async with engine.begin() as conn:
            await conn.run_sync(Base.metadata.create_all)
        sf = async_sessionmaker(engine, expire_on_commit=False)
        registry = Registry(
            sf,
            Vault({1: os.urandom(32)}),
            RunnerPool(),
            trusted_path=["/usr/bin", "/bin"],
            binary_allowlist=[],
        )
        view = await registry.create_server(
            name="HTTP App",
            slug="httpapp",
            kind="remote",
            command=None,
            args=[],
            env={},
            actor="test",
            url="https://example.com/mcp",
            recipe_slug="httpapp",
        )
        assert view["recipe_slug"] == "httpapp"
        async with sf() as s:
            assert (await s.execute(select(CatalogApp))).scalars().all() == []
    finally:
        set_loaded(None)
        await engine.dispose()
