"""Runner health gauges: never configure OTel early; absent fields / disconnect export 0."""

from __future__ import annotations

from portunus_gateway import telemetry as tel


class _Gauge:
    def __init__(self) -> None:
        self.sets: list[tuple[int, dict]] = []

    def set(self, value: int, attrs: dict) -> None:
        self.sets.append((value, attrs))


def _gauges(monkeypatch, *, configured: bool = True) -> dict[str, _Gauge]:
    g = {field: _Gauge() for field in ("zombies", "processes", "rss_bytes", "open_fds")}
    monkeypatch.setattr(tel, "_runner_health", g)
    monkeypatch.setattr(tel, "_configured", configured)
    return g


def test_sets_reported_fields_and_zeroes_missing(monkeypatch):
    g = _gauges(monkeypatch)
    tel.set_runner_health("vultr", {"zombies": 379, "processes": 400, "runner_pid1": True})
    site = {tel.ATTR_SITE_ID: "vultr"}
    assert g["zombies"].sets == [(379, site)]
    assert g["processes"].sets == [(400, site)]
    assert g["rss_bytes"].sets == [(0, site)]  # reduced payload: no stale value survives


def test_disconnect_zeroes_every_gauge(monkeypatch):
    g = _gauges(monkeypatch)
    tel.set_runner_health("vultr", {})
    assert all(gauge.sets == [(0, {tel.ATTR_SITE_ID: "vultr"})] for gauge in g.values())


def test_noop_before_telemetry_is_configured(monkeypatch):
    g = _gauges(monkeypatch, configured=False)
    tel.set_runner_health("vultr", {"zombies": 5})
    assert all(gauge.sets == [] for gauge in g.values())
