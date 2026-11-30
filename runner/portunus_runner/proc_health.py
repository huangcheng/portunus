"""Runner process health for heartbeat replies (Fleet visibility).

Read from ``/proc`` on every heartbeat; must never raise. On hosts without ``/proc``
(macOS dev) only ``uptime_s`` is reported.

``zombies`` counts defunct processes whose parent is this runner: orphans reparented
to a runner running as PID 1 without an init are never reaped and pile up here.
"""

from __future__ import annotations

import os
import time
from pathlib import Path
from typing import Any

_STARTED = time.monotonic()


def _stat_fields(raw: str) -> tuple[str, int] | None:
    """``(state, ppid)`` from a ``/proc/<pid>/stat`` line; comm may contain spaces/parens."""
    end = raw.rfind(")")
    if end < 0:
        return None
    rest = raw[end + 1 :].split()
    if len(rest) < 2:
        return None
    try:
        return rest[0], int(rest[1])
    except ValueError:
        return None


def _rss_bytes(status: str) -> int | None:
    for line in status.splitlines():
        if line.startswith("VmRSS:"):
            parts = line.split()
            if len(parts) >= 2 and parts[1].isdigit():
                return int(parts[1]) * 1024
    return None


def collect(proc_root: Path = Path("/proc"), pid: int | None = None) -> dict[str, Any]:
    me = os.getpid() if pid is None else pid
    out: dict[str, Any] = {"uptime_s": int(time.monotonic() - _STARTED)}
    try:
        entries = [e for e in os.listdir(proc_root) if e.isdigit()]
    except OSError:
        return out
    processes = zombies = 0
    for name in entries:
        try:
            raw = (proc_root / name / "stat").read_text(errors="replace")
        except OSError:
            continue  # exited between listdir and read
        fields = _stat_fields(raw)
        if fields is None:
            continue
        processes += 1
        state, ppid = fields
        if state == "Z" and ppid == me:
            zombies += 1
    out["processes"] = processes
    out["zombies"] = zombies
    out["runner_pid1"] = me == 1
    try:
        rss = _rss_bytes((proc_root / str(me) / "status").read_text(errors="replace"))
        if rss is not None:
            out["rss_bytes"] = rss
    except OSError:
        pass
    try:
        fds = len(os.listdir(proc_root / str(me) / "fd"))
        # Listing our own fd dir opens one more fd, which shows up in the listing.
        out["open_fds"] = max(0, fds - 1) if me == os.getpid() else fds
    except OSError:
        pass
    return out


_cache: tuple[float, dict[str, Any]] | None = None


def snapshot(max_age_s: float = 30.0) -> dict[str, Any]:
    """``collect()`` at most every ``max_age_s``; heartbeats come every 10s."""
    global _cache
    now = time.monotonic()
    if _cache is None or now - _cache[0] >= max_age_s:
        _cache = (now, collect())
    return {**_cache[1], "uptime_s": int(now - _STARTED)}
