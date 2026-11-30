"""proc_health.collect: counts only this runner's zombies; tolerates missing /proc."""

from __future__ import annotations

from pathlib import Path

from portunus_runner import proc_health


def _proc(root: Path, pid: int, *, comm: str, state: str, ppid: int, rss_kb: int | None = None) -> None:
    d = root / str(pid)
    (d / "fd").mkdir(parents=True)
    (d / "stat").write_text(f"{pid} ({comm}) {state} {ppid} 1 1 0 -1 4194560\n")
    if rss_kb is not None:
        (d / "status").write_text(f"Name:\t{comm}\nVmRSS:\t {rss_kb} kB\n")


def test_counts_zombies_parented_to_runner_only(tmp_path):
    _proc(tmp_path, 1, comm="portunus-runner", state="S", ppid=0, rss_kb=2048)
    (tmp_path / "1" / "fd" / "0").write_text("")
    (tmp_path / "1" / "fd" / "1").write_text("")
    _proc(tmp_path, 40, comm="rclone", state="Z", ppid=1)
    _proc(tmp_path, 41, comm="node (webdav) x", state="Z", ppid=1)  # parens/spaces in comm
    _proc(tmp_path, 50, comm="sh", state="Z", ppid=7)  # someone else's zombie
    _proc(tmp_path, 60, comm="node", state="S", ppid=1)
    (tmp_path / "self").mkdir()  # non-numeric entries are ignored

    h = proc_health.collect(tmp_path, pid=1)

    assert h["processes"] == 5
    assert h["zombies"] == 2
    assert h["runner_pid1"] is True
    assert h["rss_bytes"] == 2048 * 1024
    assert h["open_fds"] == 2
    assert h["uptime_s"] >= 0


def test_runner_under_init_is_not_pid1(tmp_path):
    _proc(tmp_path, 1, comm="docker-init", state="S", ppid=0)
    _proc(tmp_path, 7, comm="portunus-runner", state="S", ppid=1)
    _proc(tmp_path, 9, comm="rclone", state="Z", ppid=1)  # init's to reap, not ours

    h = proc_health.collect(tmp_path, pid=7)

    assert h["runner_pid1"] is False
    assert h["zombies"] == 0


def test_missing_proc_reports_uptime_only(tmp_path):
    h = proc_health.collect(tmp_path / "absent", pid=1)
    assert set(h) == {"uptime_s"}


def test_own_fd_listing_is_not_counted(tmp_path):
    import os

    me = os.getpid()
    _proc(tmp_path, me, comm="portunus-runner", state="S", ppid=1)
    for n in range(4):  # 3 real fds + the one opened to list the dir
        (tmp_path / str(me) / "fd" / str(n)).write_text("")
    assert proc_health.collect(tmp_path, pid=me)["open_fds"] == 3


def test_snapshot_rescans_at_most_every_max_age(monkeypatch):
    calls: list[int] = []

    def fake_collect() -> dict:
        calls.append(1)
        return {"uptime_s": 0, "zombies": len(calls)}

    monkeypatch.setattr(proc_health, "collect", fake_collect)
    monkeypatch.setattr(proc_health, "_cache", None)
    assert proc_health.snapshot(max_age_s=60)["zombies"] == 1
    assert proc_health.snapshot(max_age_s=60)["zombies"] == 1  # cached
    assert len(calls) == 1
    assert proc_health.snapshot(max_age_s=0)["zombies"] == 2  # stale: rescans


def test_garbled_stat_is_skipped(tmp_path):
    _proc(tmp_path, 1, comm="portunus-runner", state="S", ppid=0)
    (tmp_path / "2").mkdir()
    (tmp_path / "2" / "stat").write_text("garbage without parens")
    assert proc_health.collect(tmp_path, pid=1)["processes"] == 1
