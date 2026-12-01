import { useEffect, useState } from "react";
import { api, type FleetResponse, type FleetRunner, type RunnerHealth, type RunnerWarning, type RunnerWarningCode } from "./api";
import { fmtAge, fmtBytes, fmtDurationMs, fmtTimestamp, fmtUptime } from "./format";
import { Icon } from "./icons/ui";

type WarningText = { label: (h?: RunnerHealth | null) => string; title: string };

// Keyed by string: the gateway may send warnings this build does not know yet.
const WARNING_TEXT: Partial<Record<string, WarningText>> = {
  zombies: {
    label: (h) => (h?.zombies ? `${h.zombies} zombies` : "zombies"),
    title: "Defunct children are not being reaped. Run the runner container with an init (compose `init: true`).",
  },
  no_init: {
    label: () => "no init",
    title: "The runner is PID 1 in its container, so orphaned grandchildren of stdio servers are never reaped.",
  },
} satisfies Record<RunnerWarning, WarningText>;

function RunnerProcess({ health, warnings }: { health?: RunnerHealth | null; warnings?: RunnerWarningCode[] }) {
  const facts = health
    ? [
        health.processes != null ? `${health.processes} procs` : null,
        health.rss_bytes != null ? fmtBytes(health.rss_bytes) : null,
        health.open_fds != null ? `${health.open_fds} fds` : null,
        health.uptime_s != null ? `up ${fmtUptime(health.uptime_s)}` : null,
      ].filter(Boolean)
    : [];
  return (
    <span className="fleet-process">
      <span className={facts.length ? "mono" : "muted"}>{facts.join(" · ") || "—"}</span>
      {(warnings ?? []).map((w) => (
        <span key={w} className="app-pill warn" title={WARNING_TEXT[w]?.title}>
          <Icon name="shield" size={12} />
          {WARNING_TEXT[w]?.label(health) ?? w}
        </span>
      ))}
    </span>
  );
}

function heartbeatAgeText(runner: FleetRunner, elapsedS: number): string | null {
  if (runner.last_heartbeat_age_s != null) return fmtAge(runner.last_heartbeat_age_s + elapsedS);
  if (runner.last_heartbeat_at) {
    const t = Date.parse(runner.last_heartbeat_at);
    if (!Number.isNaN(t)) return fmtAge((Date.now() - t) / 1000);
  }
  return null;
}

function RunnerHeartbeat({
  runner,
  fetchedAt,
}: {
  runner: FleetRunner;
  fetchedAt: number;
}) {
  // Keyed on fetchedAt so a fresh poll resets elapsedS synchronously during render.
  const [tick, setTick] = useState({ at: fetchedAt, elapsedS: 0 });
  const elapsedS = tick.at === fetchedAt ? tick.elapsedS : 0;
  const hasHeartbeat = runner.last_heartbeat_age_s != null || runner.last_heartbeat_at != null;

  useEffect(() => {
    if (!fetchedAt || !hasHeartbeat) return;
    const id = window.setInterval(() => {
      setTick({ at: fetchedAt, elapsedS: Math.max(0, (performance.now() - fetchedAt) / 1000) });
    }, 1000);
    return () => window.clearInterval(id);
  }, [fetchedAt, hasHeartbeat]);

  const ageText = heartbeatAgeText(runner, elapsedS);
  const rttText =
    runner.connected && runner.last_heartbeat_rtt_ms != null
      ? fmtDurationMs(runner.last_heartbeat_rtt_ms)
      : null;
  const intervalValue = runner.heartbeat_s != null ? `${runner.heartbeat_s}s` : null;

  const primary = [ageText, rttText].filter(Boolean).join(" · ");
  const titleParts = [
    runner.last_heartbeat_at ? `Last heartbeat: ${fmtTimestamp(runner.last_heartbeat_at)}` : null,
    intervalValue ? `Interval: ${intervalValue}` : null,
  ].filter(Boolean);

  return (
    <span className="fleet-process" title={titleParts.join(" · ") || undefined}>
      <span className={primary ? "mono" : "muted"}>{primary || "—"}</span>
      {intervalValue && <span className="muted">(every {intervalValue})</span>}
    </span>
  );
}

export function FleetPage() {
  const [fleet, setFleet] = useState<FleetResponse | null>(null);
  const [fetchedAt, setFetchedAt] = useState<number>(0);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    let inFlight = false;
    const tick = async () => {
      if (inFlight) return;
      inFlight = true;
      try {
        const f = await api.fleet();
        if (!cancelled) {
          setFleet(f);
          setFetchedAt(performance.now());
          setError(null);
        }
      } catch (e) {
        if (!cancelled) setError(e instanceof Error ? e.message : "Failed to load fleet");
      } finally {
        inFlight = false;
      }
    };
    void tick();
    const id = window.setInterval(tick, 10000);
    return () => {
      cancelled = true;
      window.clearInterval(id);
    };
  }, []);

  if (!fleet) {
    return error ? <div className="notice error">{error}</div> : <div className="muted">Loading fleet…</div>;
  }

  const { gateway, runners, children } = fleet;

  return (
    <div className="fleet-page">
      {error && <div className="notice error">{error}</div>}
      <section className="fleet-strip" aria-label="Gateway">
        <div>
          <span className="fleet-label">Gateway</span>
          <strong>{gateway.version}</strong>
        </div>
        <div>
          <span className="fleet-label">Started</span>
          <span>{fmtTimestamp(gateway.started_at)}</span>
        </div>
        <div>
          <span className="fleet-label">Database</span>
          <span>{gateway.db_backend}</span>
        </div>
        <div>
          <span className="fleet-label">OTLP export</span>
          <span>{gateway.otel_export ? "on" : "off"}</span>
        </div>
      </section>

      <section className="card fleet-section">
        <div className="card-header">
          <div>
            <p className="section-kicker">Runners</p>
            <h2>Sites linked to this gateway</h2>
          </div>
        </div>
        <div className="card-body">
          <div className="table-wrap">
            <table className="flush">
              <thead>
                <tr>
                  <th>Site</th>
                  <th>Regions</th>
                  <th>Status</th>
                  <th>Heartbeat</th>
                  <th>Reconnects</th>
                  <th>Children</th>
                  <th>Process</th>
                  <th>Drift</th>
                </tr>
              </thead>
              <tbody>
                {runners.length === 0 ? (
                  <tr>
                    <td colSpan={8} className="muted">
                      No runners configured
                    </td>
                  </tr>
                ) : (
                  runners.map((r) => (
                    <tr key={r.site_id}>
                      <td data-label="Site">
                        <strong>{r.site_id}</strong>
                      </td>
                      <td data-label="Regions" className="mono">
                        {r.regions.join(", ") || "—"}
                      </td>
                      <td data-label="Status">
                        <span className={`health on-card ${r.connected ? "ok" : ""}`}>
                          <span className="dot" aria-hidden />
                          {r.connected
                            ? `Connected since ${fmtTimestamp(r.connected_since)}`
                            : `Disconnected ${fmtTimestamp(r.last_disconnected_at)}`}
                        </span>
                      </td>
                      <td data-label="Heartbeat">
                        <RunnerHeartbeat runner={r} fetchedAt={fetchedAt} />
                      </td>
                      <td data-label="Reconnects" className="mono">
                        {r.reconnects}
                      </td>
                      <td data-label="Children" className="mono">
                        {r.children}
                      </td>
                      <td data-label="Process">
                        <RunnerProcess health={r.health} warnings={r.warnings} />
                      </td>
                      <td data-label="Drift">
                        {r.drift && r.drift.length > 0 ? (
                          <span className="app-pill warn" title={r.drift.join(", ")}>
                            <Icon name="shield" size={12} />
                            {r.drift.join(", ")}
                          </span>
                        ) : (
                          "—"
                        )}
                      </td>
                    </tr>
                  ))
                )}
              </tbody>
            </table>
          </div>
        </div>
      </section>

      <section className="card fleet-section">
        <div className="card-header">
          <div>
            <p className="section-kicker">Children</p>
            <h2>Live stdio slots</h2>
          </div>
        </div>
        <div className="card-body">
          <div className="table-wrap">
            <table className="flush">
              <thead>
                <tr>
                  <th>Server</th>
                  <th>Key</th>
                  <th>Site</th>
                  <th>State</th>
                  <th>Flags</th>
                </tr>
              </thead>
              <tbody>
                {children.length === 0 ? (
                  <tr>
                    <td colSpan={5} className="muted">
                      No live children
                    </td>
                  </tr>
                ) : (
                  children.map((c) => (
                    <tr key={c.child_id}>
                      <td data-label="Server">{c.server.slug ?? c.server.id ?? "—"}</td>
                      <td data-label="Key" className="mono">
                        {c.key_id ?? "—"}
                      </td>
                      <td data-label="Site">{c.site_id}</td>
                      <td data-label="State">
                        <code>{c.state}</code>
                      </td>
                      <td data-label="Flags">
                        {[c.preferred_miss ? "preferred_miss" : null, c.pending_stop ? "pending_stop" : null]
                          .filter(Boolean)
                          .join(", ") || "—"}
                      </td>
                    </tr>
                  ))
                )}
              </tbody>
            </table>
          </div>
        </div>
      </section>
    </div>
  );
}
