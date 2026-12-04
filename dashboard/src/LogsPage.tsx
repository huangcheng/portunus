import {
  Fragment,
  useCallback,
  useEffect,
  useRef,
  useState,
  type FormEvent,
  type ReactNode,
} from "react";
import {
  api,
  type AuditEvent,
  type ToolCallFailingToolStat,
  type ToolCallRow,
  type ToolCallStatsResponse,
} from "./api";
import { fmtDurationMs, fmtTimestamp, traceHref } from "./format";

type Tab = "audit" | "calls";
type OutcomeFilter = "all" | "ok" | "errors";
type WindowHours = 24 | 168 | 720;

type CallFilters = {
  server: string;
  tool: string;
  /** When true, `/tool-calls` uses exact tool equality (failing-tools drill-down). */
  toolExact: boolean;
  /** When set, `/tool-calls` restricts to this rolling window (hours). */
  sinceHours: number | null;
  key_id: string;
  outcome: OutcomeFilter;
};

const EMPTY_FILTERS: CallFilters = {
  server: "",
  tool: "",
  toolExact: false,
  sinceHours: null,
  key_id: "",
  outcome: "all",
};
const WINDOWS: Array<{ hours: WindowHours; label: string }> = [
  { hours: 24, label: "24h" },
  { hours: 168, label: "7d" },
  { hours: 720, label: "30d" },
];

// Hint buckets over gateway ERROR_CODES (portunus_shared.errors).
const AUTH_OUTCOMES = new Set([
  "auth_required",
  "unauthorized",
  "revoked",
  "not_granted",
  "server_disabled",
  "tool_disabled",
]);
const UPSTREAM_OUTCOMES = new Set([
  "upstream_timeout",
  "upstream_crash",
  "runner_unavailable",
  "timeout", // legacy fixture / non-spec alias
]);
const CAPACITY_OUTCOMES = new Set(["rate_limited", "child_cap"]);
const LOCAL_CONFIG_OUTCOMES = new Set(["spawn_rejected", "spawn_failed"]);
const SCHEMA_OUTCOMES = new Set([
  "schema_mismatch",
  "schema_drift",
  "tool_missing",
  "upstream_error",
  "error", // legacy fixture / non-spec alias
]);
// Hint-less on purpose: invalid_tool_arguments (agent payload), cancelled,
// payload_too_large, unsupported, invalid_gateway_arguments, invalid_cursor.

function fmtErrorRate(rate: number): string {
  const pct = rate * 100;
  if (pct === 0) return "0%";
  if (pct < 0.1) return "<0.1%";
  return `${pct.toFixed(1)}%`;
}

function isFailingToolSelected(
  filters: CallFilters,
  serverSlug: string,
  tool: string,
): boolean {
  return (
    filters.server.trim().toLowerCase() === serverSlug.toLowerCase() &&
    filters.tool.trim() === tool &&
    filters.toolExact &&
    filters.outcome === "errors"
  );
}

function reconnectHint(outcome: string | null | undefined): string | null {
  if (!outcome) return null;
  if (AUTH_OUTCOMES.has(outcome)) {
    if (outcome === "server_disabled" || outcome === "tool_disabled") {
      return "Disabled in Portunus — enable the server or tool on Apps, then Probe.";
    }
    if (outcome === "revoked" || outcome === "unauthorized" || outcome === "not_granted") {
      return "Agent key rejected or not granted — fix the key / grant on Agent keys, then retry.";
    }
    return "Needs reconnect — open Apps → Authorize / paste token, then Probe.";
  }
  if (UPSTREAM_OUTCOMES.has(outcome)) {
    return "Upstream flaky or down — Probe from Apps; check Fleet runner health if stdio.";
  }
  if (CAPACITY_OUTCOMES.has(outcome)) {
    return "Gateway capacity hit (per-key rate limit or child cap) — retry later or raise the limit.";
  }
  if (LOCAL_CONFIG_OUTCOMES.has(outcome)) {
    return "Local spawn/exec failed — fix the stdio command, env, or runner policy on Apps/Fleet.";
  }
  if (SCHEMA_OUTCOMES.has(outcome)) {
    return "Vendor/tool errors — open the Apps drawer for Probe or a schema override if the contract drifted.";
  }
  return null;
}

export function LogsPage() {
  const [tab, setTab] = useState<Tab>("audit");
  const [audit, setAudit] = useState<AuditEvent[]>([]);
  const [calls, setCalls] = useState<ToolCallRow[]>([]);
  const [auditNext, setAuditNext] = useState<string | null>(null);
  const [callsNext, setCallsNext] = useState<string | null>(null);
  const [stats, setStats] = useState<ToolCallStatsResponse | null>(null);
  const [statsLoading, setStatsLoading] = useState(true);
  const [statsError, setStatsError] = useState<string | null>(null);
  const [windowHours, setWindowHours] = useState<WindowHours>(24);
  const [draft, setDraft] = useState<CallFilters>(EMPTY_FILTERS);
  const [filters, setFilters] = useState<CallFilters>(EMPTY_FILTERS);
  const [error, setError] = useState<string | null>(null);
  const [expanded, setExpanded] = useState<string | null>(null);
  const [traceTemplate, setTraceTemplate] = useState<string | null>(null);
  const [copiedId, setCopiedId] = useState<string | null>(null);
  const loadSeq = useRef(0);
  const statsSeq = useRef(0);

  useEffect(() => {
    api
      .fleet()
      .then((f) => setTraceTemplate(f.gateway.trace_url_template ?? null))
      .catch(() => setTraceTemplate(null));
  }, []);

  const loadStats = useCallback(async (hours: WindowHours) => {
    const seq = ++statsSeq.current;
    setStatsLoading(true);
    setStatsError(null);
    try {
      const res = await api.toolCallStats(hours);
      if (seq === statsSeq.current) {
        setStats(res);
      }
    } catch (e) {
      if (seq === statsSeq.current) {
        setStats(null);
        setStatsError(e instanceof Error ? e.message : "Failed to load tool call stats");
      }
    } finally {
      if (seq === statsSeq.current) {
        setStatsLoading(false);
      }
    }
  }, []);

  const load = useCallback(
    async (opts?: { append?: boolean }) => {
      const append = Boolean(opts?.append);
      const seq = ++loadSeq.current;
      if (!append) {
        if (tab === "audit") setAuditNext(null);
        else setCallsNext(null);
      }
      try {
        if (tab === "audit") {
          const r = await api.audit({ limit: 50, before: append ? auditNext ?? undefined : undefined });
          if (seq !== loadSeq.current) return;
          setAudit((prev) => (append ? [...prev, ...r.items] : r.items));
          setAuditNext(r.next);
        } else {
          const r = await api.toolCalls({
            limit: 50,
            before: append ? callsNext ?? undefined : undefined,
            server: filters.server.trim() || undefined,
            tool: filters.tool.trim() || undefined,
            tool_exact: filters.toolExact || undefined,
            since_hours: filters.sinceHours ?? undefined,
            key_id: filters.key_id.trim() || undefined,
            outcome: filters.outcome === "ok" ? "ok" : undefined,
            errors_only: filters.outcome === "errors" ? true : undefined,
          });
          if (seq !== loadSeq.current) return;
          setCalls((prev) => (append ? [...prev, ...r.items] : r.items));
          setCallsNext(r.next);
        }
        setError(null);
      } catch (e) {
        if (seq === loadSeq.current) {
          setError(e instanceof Error ? e.message : "Failed to load logs");
        }
      }
    },
    [tab, auditNext, callsNext, filters],
  );

  useEffect(() => {
    void load();
    // eslint-disable-next-line react-hooks/exhaustive-deps -- refresh when tab or applied filters change; not when cursors change
  }, [tab, filters]);

  useEffect(() => {
    if (tab === "calls") {
      setStats(null);
      void loadStats(windowHours);
    }
  }, [tab, windowHours, loadStats]);

  // Keep failing-tools drill-down window in sync with the stats selector.
  useEffect(() => {
    setFilters((prev) =>
      prev.sinceHours != null && prev.sinceHours !== windowHours
        ? { ...prev, sinceHours: windowHours }
        : prev,
    );
    setDraft((prev) =>
      prev.sinceHours != null && prev.sinceHours !== windowHours
        ? { ...prev, sinceHours: windowHours }
        : prev,
    );
  }, [windowHours]);

  const next = tab === "audit" ? auditNext : callsNext;
  const windowLabel = WINDOWS.find((w) => w.hours === windowHours)?.label ?? `${windowHours}h`;
  const failingTools = stats?.tools ?? [];
  const selectedFailingTool = failingTools.find((t) =>
    isFailingToolSelected(filters, t.server_slug, t.tool),
  );
  const failingHint = reconnectHint(selectedFailingTool?.top_outcome);
  const toolsRowLimitNote =
    stats && stats.truncated
      ? ` (from latest ${stats.row_limit ? stats.row_limit.toLocaleString() : "capped"} calls)`
      : "";
  let toolsSampleNote: string | null = null;
  if (stats && (stats.tools_truncated || stats.truncated)) {
    if (!stats.tools_truncated) {
      toolsSampleNote = ` · sample${toolsRowLimitNote}`;
    } else {
      const top = stats.tools_limit ? `top ${stats.tools_limit} shown` : "truncated";
      toolsSampleNote = ` · ${top}${toolsRowLimitNote}`;
    }
  }
  const hasFilters = Boolean(
    filters.server.trim() ||
      filters.tool.trim() ||
      filters.key_id.trim() ||
      filters.outcome !== "all" ||
      filters.toolExact ||
      filters.sinceHours != null,
  );

  function renderFailingToolRows(): ReactNode {
    if (statsLoading && !stats) {
      return (
        <tr>
          <td colSpan={5} className="muted">
            Loading stats…
          </td>
        </tr>
      );
    }
    if (failingTools.length === 0) {
      let emptyMsg: string;
      if (statsError || !stats) {
        emptyMsg = "Stats unavailable";
      } else if (!("tools" in stats)) {
        emptyMsg = "Failing-tools rollup not available on this gateway";
      } else {
        emptyMsg = `No tool errors in the last ${windowLabel}`;
      }
      return (
        <tr>
          <td colSpan={5} className="muted">
            {emptyMsg}
          </td>
        </tr>
      );
    }
    return failingTools.map((t: ToolCallFailingToolStat) => {
      const selected = isFailingToolSelected(filters, t.server_slug, t.tool);
      return (
        <tr
          key={`${t.server_slug}:${t.tool}`}
          className={`logs-row-toggle${selected ? " logs-row-selected" : ""}`}
          tabIndex={0}
          role="button"
          aria-pressed={selected}
          title="Click to filter error calls for this tool"
          onClick={() => selectFailingTool(t.server_slug, t.tool)}
          onKeyDown={(e) => {
            if (e.key === "Enter" || e.key === " ") {
              e.preventDefault();
              selectFailingTool(t.server_slug, t.tool);
            }
          }}
        >
          <td data-label="Server">
            <strong>{t.server_slug}</strong>
          </td>
          <td data-label="Tool">
            <code>{t.tool}</code>
          </td>
          <td data-label="Errors" className="mono">
            <span className="app-pill warn">{t.errors}</span>
          </td>
          <td data-label="Error rate" className="mono">
            {fmtErrorRate(t.error_rate)}
          </td>
          <td data-label="Top outcome" className="mono">
            {t.top_outcome ?? "—"}
          </td>
        </tr>
      );
    });
  }

  function applyFilters(e: FormEvent) {
    e.preventDefault();
    setFilters((prev) =>
      prev.server === draft.server &&
      prev.tool === draft.tool &&
      prev.toolExact === draft.toolExact &&
      prev.sinceHours === draft.sinceHours &&
      prev.key_id === draft.key_id &&
      prev.outcome === draft.outcome
        ? prev
        : { ...draft },
    );
  }

  function clearFilters() {
    setDraft(EMPTY_FILTERS);
    setFilters(EMPTY_FILTERS);
  }

  function selectServerFilter(slug: string) {
    const nextServer = filters.server.trim().toLowerCase() === slug.toLowerCase() ? "" : slug;
    // Keep toolExact while the tool text is unchanged; only the tool input clears it.
    setDraft((prev) => ({ ...prev, server: nextServer }));
    setFilters((prev) => ({ ...prev, server: nextServer }));
  }

  function selectFailingTool(serverSlug: string, tool: string) {
    const same = isFailingToolSelected(filters, serverSlug, tool);
    // Toggle only drill fields — no snapshot restore (avoids stale filter races).
    const patch: Pick<
      CallFilters,
      "server" | "tool" | "toolExact" | "sinceHours" | "outcome" | "key_id"
    > = same
      ? {
          server: "",
          tool: "",
          toolExact: false,
          sinceHours: null,
          outcome: "all",
          key_id: "",
        }
      : {
          server: serverSlug,
          tool,
          toolExact: true,
          sinceHours: windowHours,
          outcome: "errors",
          key_id: "", // stats are all-keys; keep the drilled list aligned
        };
    setDraft((prev) => ({ ...prev, ...patch }));
    setFilters((prev) => ({ ...prev, ...patch }));
  }

  function handleRefresh() {
    void load();
    if (tab === "calls") {
      void loadStats(windowHours);
    }
  }

  async function copyTrace(id: string, traceId: string) {
    try {
      await navigator.clipboard.writeText(traceId);
      setCopiedId(id);
      window.setTimeout(() => setCopiedId(null), 1500);
    } catch {
      /* clipboard may be denied */
    }
  }

  return (
    <div className="logs-page">
      <div className="logs-toolbar">
        <div className="logs-tabs" role="tablist" aria-label="Log views">
          <button
            type="button"
            role="tab"
            id="logs-tab-audit"
            aria-controls="logs-panel-audit"
            aria-selected={tab === "audit"}
            className={tab === "audit" ? "active" : ""}
            onClick={() => setTab("audit")}
          >
            Audit
          </button>
          <button
            type="button"
            role="tab"
            id="logs-tab-calls"
            aria-controls="logs-panel-calls"
            aria-selected={tab === "calls"}
            className={tab === "calls" ? "active" : ""}
            onClick={() => setTab("calls")}
          >
            Tool calls
          </button>
        </div>
        <button type="button" className="outline sm" onClick={handleRefresh}>
          Refresh
        </button>
      </div>
      {error && <div className="notice error">{error}</div>}

      {tab === "audit" ? (
        <div className="card" role="tabpanel" id="logs-panel-audit" aria-labelledby="logs-tab-audit">
          <div className="card-body">
            <div className="table-wrap">
              <table className="flush">
                <thead>
                  <tr>
                    <th>Time</th>
                    <th>Actor</th>
                    <th>Action</th>
                    <th>Target</th>
                    <th>Detail</th>
                  </tr>
                </thead>
                <tbody>
                  {audit.length === 0 ? (
                    <tr>
                      <td colSpan={5} className="muted">
                        No audit events
                      </td>
                    </tr>
                  ) : (
                    audit.map((r) => (
                      <tr key={r.id}>
                        <td data-label="Time" className="mono">
                          {fmtTimestamp(r.created_at)}
                        </td>
                        <td data-label="Actor">{r.actor}</td>
                        <td data-label="Action">
                          <code>{r.action}</code>
                        </td>
                        <td data-label="Target" className="mono">
                          {r.target ?? "—"}
                        </td>
                        <td data-label="Detail" className="mono muted">
                          {r.detail ? JSON.stringify(r.detail).slice(0, 120) : "—"}
                        </td>
                      </tr>
                    ))
                  )}
                </tbody>
              </table>
            </div>
          </div>
        </div>
      ) : (
        <div role="tabpanel" id="logs-panel-calls" aria-labelledby="logs-tab-calls" className="logs-calls-panel">
          <section className="card" aria-label="Per-server tool call stats">
            <div className="card-header logs-stats-header">
              <div>
                <p className="section-kicker">Upstream health</p>
                <h2>
                  Per-server latency &amp; error rate
                  {stats && (
                    <span className="logs-stats-summary muted">
                      {" "}
                      · {stats.total} calls, {stats.errors} errors
                      {stats.truncated
                        ? ` (latest ${stats.row_limit ? stats.row_limit.toLocaleString() : "capped"})`
                        : ""}
                    </span>
                  )}
                </h2>
              </div>
              <div className="logs-tabs" role="group" aria-label="Stats time window">
                {WINDOWS.map((w) => (
                  <button
                    key={w.hours}
                    type="button"
                    aria-pressed={windowHours === w.hours}
                    className={windowHours === w.hours ? "active" : ""}
                    onClick={() => setWindowHours(w.hours)}
                  >
                    {w.label}
                  </button>
                ))}
              </div>
            </div>
            <div className="card-body">
              {statsError && <div className="notice error">{statsError}</div>}
              <div className="table-wrap">
                <table className="flush">
                  <thead>
                    <tr>
                      <th>Server</th>
                      <th>Calls</th>
                      <th>Errors</th>
                      <th>Error rate</th>
                      <th>p50</th>
                      <th>p95</th>
                    </tr>
                  </thead>
                  <tbody>
                    {statsLoading && !stats ? (
                      <tr>
                        <td colSpan={6} className="muted">
                          Loading stats…
                        </td>
                      </tr>
                    ) : !stats || stats.servers.length === 0 ? (
                      <tr>
                        <td colSpan={6} className="muted">
                          {statsError ? "Stats unavailable" : `No calls in the last ${windowLabel}`}
                        </td>
                      </tr>
                    ) : (
                      stats.servers.map((s) => {
                        const selected = filters.server.trim().toLowerCase() === s.server_slug.toLowerCase();
                        return (
                          <tr
                            key={s.server_slug}
                            className={`logs-row-toggle${selected ? " logs-row-selected" : ""}`}
                            tabIndex={0}
                            role="button"
                            aria-pressed={selected}
                            title="Click to filter tool calls by this server"
                            onClick={() => selectServerFilter(s.server_slug)}
                            onKeyDown={(e) => {
                              if (e.key === "Enter" || e.key === " ") {
                                e.preventDefault();
                                selectServerFilter(s.server_slug);
                              }
                            }}
                          >
                            <td data-label="Server">
                              <strong>{s.server_slug}</strong>
                            </td>
                            <td data-label="Calls" className="mono">
                              {s.total}
                            </td>
                            <td data-label="Errors" className="mono">
                              {s.errors > 0 ? (
                                <span className="app-pill warn">{s.errors}</span>
                              ) : (
                                "0"
                              )}
                            </td>
                            <td data-label="Error rate" className="mono">
                              {fmtErrorRate(s.error_rate)}
                            </td>
                            <td data-label="p50" className="mono">
                              {s.p50_ms != null ? fmtDurationMs(s.p50_ms) : "—"}
                            </td>
                            <td data-label="p95" className="mono">
                              {s.p95_ms != null ? fmtDurationMs(s.p95_ms) : "—"}
                            </td>
                          </tr>
                        );
                      })
                    )}
                  </tbody>
                </table>
              </div>
            </div>
          </section>

          <section className="card" aria-label="Failing tools">
            <div className="card-header logs-stats-header">
              <div>
                <p className="section-kicker">Failing tools</p>
                <h2>
                  Top tools by error count
                  {toolsSampleNote ? (
                    <span className="logs-stats-summary muted">{toolsSampleNote}</span>
                  ) : null}
                </h2>
              </div>
            </div>
            <div className="card-body">
              {failingHint ? <div className="notice">{failingHint}</div> : null}
              <div className="table-wrap">
                <table className="flush">
                  <thead>
                    <tr>
                      <th>Server</th>
                      <th>Tool</th>
                      <th>Errors</th>
                      <th>Error rate</th>
                      <th>Top outcome</th>
                    </tr>
                  </thead>
                  <tbody>{renderFailingToolRows()}</tbody>
                </table>
              </div>
            </div>
          </section>

          <form className="logs-filters" onSubmit={applyFilters} aria-label="Filter tool calls">
            <input
              type="search"
              list="logs-server-options"
              placeholder="Server slug…"
              aria-label="Filter by server"
              value={draft.server}
              onChange={(e) => setDraft((prev) => ({ ...prev, server: e.target.value }))}
            />
            <datalist id="logs-server-options">
              {(stats?.servers ?? []).map((s) => (
                <option key={s.server_slug} value={s.server_slug} />
              ))}
            </datalist>
            <input
              type="search"
              placeholder={draft.toolExact ? "Exact tool name…" : "Tool name contains…"}
              aria-label="Filter by tool name"
              value={draft.tool}
              onChange={(e) =>
                setDraft((prev) => ({
                  ...prev,
                  tool: e.target.value,
                  toolExact: false,
                  sinceHours: null,
                }))
              }
            />
            {draft.toolExact ? (
              <span className="app-pill" title="Failing-tools drill-down uses exact tool match">
                Exact tool
              </span>
            ) : null}
            <input
              type="search"
              placeholder="Key ID…"
              aria-label="Filter by key ID"
              value={draft.key_id}
              onChange={(e) => setDraft((prev) => ({ ...prev, key_id: e.target.value }))}
            />
            <select
              aria-label="Filter by outcome"
              value={draft.outcome}
              onChange={(e) => {
                const outcome = e.target.value as OutcomeFilter;
                // Keep toolExact while tool text is unchanged (tool input clears it).
                setDraft((prev) => ({ ...prev, outcome }));
                setFilters((prev) => ({ ...prev, outcome }));
              }}
            >
              <option value="all">All outcomes</option>
              <option value="ok">OK only</option>
              <option value="errors">Errors only</option>
            </select>
            <button type="submit" className="outline sm">
              Apply
            </button>
            {hasFilters && (
              <button type="button" className="ghost sm" onClick={clearFilters}>
                Clear
              </button>
            )}
          </form>

          <div className="card">
            <div className="card-body">
              <div className="table-wrap">
                <table className="flush">
                  <thead>
                    <tr>
                      <th>Time</th>
                      <th>Server</th>
                      <th>Tool</th>
                      <th>Outcome</th>
                      <th>Total</th>
                      <th>Trace</th>
                    </tr>
                  </thead>
                  <tbody>
                    {calls.length === 0 ? (
                      <tr>
                        <td colSpan={6} className="muted">
                          {hasFilters ? "No tool calls match the current filters" : "No tool calls recorded yet"}
                        </td>
                      </tr>
                    ) : (
                      calls.map((r) => {
                        const open = expanded === r.id;
                        const link = traceTemplate ? traceHref(traceTemplate, r.trace_id) : null;
                        return (
                          <Fragment key={r.id}>
                            <tr
                              className="logs-row-toggle"
                              tabIndex={0}
                              role="button"
                              aria-expanded={open}
                              onClick={() => setExpanded(open ? null : r.id)}
                              onKeyDown={(e) => {
                                if (e.key === "Enter" || e.key === " ") {
                                  e.preventDefault();
                                  setExpanded(open ? null : r.id);
                                }
                              }}
                            >
                              <td data-label="Time" className="mono">
                                {fmtTimestamp(r.created_at)}
                              </td>
                              <td data-label="Server">{r.server_slug}</td>
                              <td data-label="Tool">
                                <code>{r.tool}</code>
                              </td>
                              <td data-label="Outcome">
                                <span className={`app-pill ${r.outcome === "ok" ? "ok" : "warn"}`}>{r.outcome}</span>
                              </td>
                              <td data-label="Total" className="mono">
                                {r.gateway_ms != null ? fmtDurationMs(r.gateway_ms) : "—"}
                              </td>
                              <td data-label="Trace" className="mono">
                                {link ? (
                                  <a href={link} target="_blank" rel="noreferrer" onClick={(e) => e.stopPropagation()}>
                                    {r.trace_id.slice(0, 12)}…
                                  </a>
                                ) : (
                                  <button
                                    type="button"
                                    className="ghost sm"
                                    title="Copy trace id"
                                    onClick={(e) => {
                                      e.stopPropagation();
                                      void copyTrace(r.id, r.trace_id);
                                    }}
                                  >
                                    {copiedId === r.id ? "Copied" : `${r.trace_id.slice(0, 12)}…`}
                                  </button>
                                )}
                              </td>
                            </tr>
                            {open && (
                              <tr>
                                <td colSpan={6}>
                                  <div className="logs-timing">
                                    <span>key {r.key_id || "—"}</span>
                                    <span>gateway {r.gateway_ms != null ? fmtDurationMs(r.gateway_ms) : "—"}</span>
                                    <span>start {r.start_ms ?? "—"} ms</span>
                                    <span>queue {r.queue_ms ?? "—"} ms</span>
                                    <span>init {r.init_ms ?? "—"} ms</span>
                                    <span>upstream {r.upstream_ms ?? "—"} ms</span>
                                    <span>site {r.site_id ?? "—"}</span>
                                    <span>cold_start {String(r.cold_start ?? "—")}</span>
                                    <span>preferred_miss {String(r.preferred_miss ?? "—")}</span>
                                    <span>result_bytes {r.result_bytes ?? "—"}</span>
                                  </div>
                                </td>
                              </tr>
                            )}
                          </Fragment>
                        );
                      })
                    )}
                  </tbody>
                </table>
              </div>
            </div>
          </div>
        </div>
      )}
      {next && (
        <button type="button" className="outline sm" onClick={() => void load({ append: true })}>
          Load more
        </button>
      )}
    </div>
  );
}
