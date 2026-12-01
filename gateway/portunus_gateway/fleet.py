"""Fleet inventory for ``GET /api/fleet`` (runners + children + gateway strip)."""

from __future__ import annotations

import importlib
import os
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from portunus_shared import package_fingerprint

from . import __version__ as gateway_version
from .runner_pool import RunnerPool
from .slots import SlotManager


def _iso_from_mono(mono: float | None, *, now_mono: float, now_wall: datetime) -> str | None:
    if mono is None:
        return None
    wall = now_wall.timestamp() - (now_mono - mono)
    return datetime.fromtimestamp(wall, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


_GATEWAY_FPS: dict[str, str] | None = None


def gateway_fingerprints() -> dict[str, str]:
    global _GATEWAY_FPS
    if _GATEWAY_FPS is not None:
        return dict(_GATEWAY_FPS)
    out: dict[str, str] = {}
    for name in _DRIFT_PACKAGES:
        try:
            mod = importlib.import_module(name)
            out[name] = package_fingerprint(Path(mod.__file__).resolve().parent)
        except (ImportError, OSError, TypeError):
            pass
    _GATEWAY_FPS = dict(out)
    return out


# Packages the gateway itself runs: a runner copy that differs is stale.
_DRIFT_PACKAGES = ("portunus_shared", "portunus_skill_bridge")
# The gateway never runs runner code (its image copy can lag), so runners are compared
# with each other instead: a fingerprint held by fewer runners than the majority is stale.
_PEER_DRIFT_PACKAGE = "portunus_runner"


def _peer_majority(fps_by_site: list[dict[str, str] | None], name: str) -> str | None:
    counts: dict[str, int] = {}
    for fps in fps_by_site:
        if isinstance(fps, dict) and isinstance(fps.get(name), str):
            counts[fps[name]] = counts.get(fps[name], 0) + 1
    ranked = sorted(counts.values(), reverse=True)
    if not ranked or (len(ranked) > 1 and ranked[0] == ranked[1]):
        return None  # no runners, or a tie: no basis to call either side stale
    return max(counts, key=lambda k: counts[k])
# Brief direct-child zombies are normal (asyncio reaps on exit); a pile is a reaping fault.
ZOMBIE_WARN = 10


def runner_warnings(health: dict[str, Any] | None) -> list[str]:
    if not health:
        return []
    out: list[str] = []
    if int(health.get("zombies") or 0) >= ZOMBIE_WARN:
        out.append("zombies")
    if health.get("runner_pid1") is True:
        out.append("no_init")
    return out


def db_backend_label(database_url: str) -> str:
    url = database_url.casefold()
    if url.startswith("postgresql") or "+asyncpg" in url or "+psycopg" in url:
        return "postgresql"
    if url.startswith("sqlite"):
        return "sqlite"
    return "unknown"


def _finite_number(v: Any) -> float | None:
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return None
    f = float(v)
    return f if f == f and f != float("inf") and f != float("-inf") else None


def build_fleet(
    *,
    pool: RunnerPool,
    slots: SlotManager | None,
    started_at: datetime,
    database_url: str,
    server_slug: dict[Any, str] | None = None,
    site_health: list[dict[str, Any]] | None = None,
) -> dict[str, Any]:
    now_mono = time.monotonic()
    now_wall = datetime.now(timezone.utc)
    gw_fps = gateway_fingerprints()
    child_counts: dict[str, int] = {}
    children: list[dict[str, Any]] = []
    if slots is not None:
        for child_id, slot in slots.slots.items():
            site = slot.site_id or "local"
            child_counts[site] = child_counts.get(site, 0) + 1
            sid = slot.server_id
            slug = None
            if sid is not None and server_slug:
                slug = server_slug.get(sid)
            children.append(
                {
                    "child_id": child_id,
                    "server": {
                        "id": str(sid) if sid is not None else None,
                        "slug": slug,
                    },
                    "key_id": slot.key_id,
                    "site_id": site,
                    "state": slot.state.value,
                    "preferred_miss": bool(slot.preferred_miss),
                    "pending_stop": bool(slot.pending_stop),
                }
            )

    entries = list(pool._entries)  # noqa: SLF001 — fleet needs every configured site
    # Fingerprints survive disconnects; only live runners say what code is running now.
    runner_majority = _peer_majority(
        [getattr(e.client, "fingerprints", None) for e in entries if e.connected],
        _PEER_DRIFT_PACKAGE,
    )
    runners: list[dict[str, Any]] = []
    for entry in entries:
        client = entry.client
        fps = getattr(client, "fingerprints", None)
        drift = None
        if isinstance(fps, dict):
            drift = [
                name
                for name in _DRIFT_PACKAGES
                if name in gw_fps and name in fps and fps[name] != gw_fps[name]
            ]
            mine = fps.get(_PEER_DRIFT_PACKAGE)
            if runner_majority is not None and mine is not None and mine != runner_majority:
                drift.insert(0, _PEER_DRIFT_PACKAGE)
        health = getattr(client, "health", None)
        if not isinstance(health, dict) or not entry.connected:
            health = None
        hb_mono = _finite_number(getattr(client, "last_heartbeat_at", None))
        hb_age_s = round(max(0.0, now_mono - hb_mono), 1) if hb_mono is not None else None
        hb_s = _finite_number(getattr(client, "heartbeat_s", None))
        hb_interval_s = hb_s if hb_s is not None and hb_s > 0 else None
        rtt_raw = _finite_number(getattr(client, "last_heartbeat_rtt_ms", None))
        hb_rtt_ms = (
            round(rtt_raw, 1)
            if entry.connected and rtt_raw is not None and rtt_raw >= 0
            else None
        )
        site = entry.site_id
        runners.append(
            {
                "site_id": site,
                "regions": list(entry.regions),
                "egress_class": getattr(client, "egress_class", None),
                "capacity": getattr(client, "capacity", None),
                "connected": bool(entry.connected),
                "connected_since": _iso_from_mono(
                    getattr(client, "connected_since", None),
                    now_mono=now_mono,
                    now_wall=now_wall,
                )
                if entry.connected
                else None,
                "last_heartbeat_at": _iso_from_mono(
                    hb_mono,
                    now_mono=now_mono,
                    now_wall=now_wall,
                ),
                "last_heartbeat_age_s": hb_age_s,
                "last_heartbeat_rtt_ms": hb_rtt_ms,
                "heartbeat_s": hb_interval_s,
                "last_disconnected_at": _iso_from_mono(
                    getattr(client, "last_disconnected_at", None),
                    now_mono=now_mono,
                    now_wall=now_wall,
                ),
                "reconnects": int(getattr(client, "reconnects", 0) or 0),
                "children": child_counts.get(site, 0),
                "fingerprints": fps,
                "drift": drift,
                "health": health,
                "warnings": runner_warnings(health),
            }
        )

    trace_tmpl = (os.environ.get("PORTUNUS_TRACE_URL_TEMPLATE") or "").strip() or None
    return {
        "gateway": {
            "version": gateway_version,
            "started_at": started_at.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "db_backend": db_backend_label(database_url),
            "otel_export": bool(os.environ.get("OTEL_EXPORTER_OTLP_ENDPOINT")),
            "fingerprints": gw_fps,
            "trace_url_template": trace_tmpl,
        },
        "runners": runners,
        "children": children,
        # Per-(server, site) EWMA + sticky flags for ops visibility (why a site was chosen).
        "site_health": list(site_health or []),
    }
