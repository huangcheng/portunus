function pad2(n: number): string {
  return n < 10 ? `0${n}` : String(n);
}

/**
 * Format an ISO / parseable timestamp for operator tables.
 * Always local timezone as ``YYYY-MM-DD HH:mm:ss`` (browser zone).
 */
export function fmtTimestamp(ts: string | null | undefined): string {
  if (!ts) return "—";
  const d = new Date(ts);
  if (Number.isNaN(d.getTime())) return "—";
  return (
    `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ` +
    `${pad2(d.getHours())}:${pad2(d.getMinutes())}:${pad2(d.getSeconds())}`
  );
}

export function fmtBytes(n: number): string {
  if (n >= 1024 ** 3) return `${(n / 1024 ** 3).toFixed(1)} GiB`;
  if (n >= 1024 ** 2) return `${Math.floor(n / 1024 ** 2)} MiB`;
  if (n >= 1024) return `${Math.floor(n / 1024)} KiB`;
  return `${Math.max(0, Math.floor(n))} B`;
}

export function fmtUptime(s: number): string {
  if (s >= 86400) return `${Math.floor(s / 86400)}d ${Math.floor((s % 86400) / 3600)}h`;
  if (s >= 3600) return `${Math.floor(s / 3600)}h ${Math.floor((s % 3600) / 60)}m`;
  if (s >= 60) return `${Math.floor(s / 60)}m`;
  return `${Math.max(0, Math.floor(s))}s`;
}

export function fmtAge(seconds: number): string {
  const s = Math.max(0, Math.floor(seconds));
  if (s < 60) return `${s}s ago`;
  if (s < 3600) {
    const m = Math.floor(s / 60);
    const rem = s % 60;
    return rem ? `${m}m ${rem}s ago` : `${m}m ago`;
  }
  if (s < 86400) {
    const h = Math.floor(s / 3600);
    const m = Math.floor((s % 3600) / 60);
    return m ? `${h}h ${m}m ago` : `${h}h ago`;
  }
  const d = Math.floor(s / 86400);
  const h = Math.floor((s % 86400) / 3600);
  return h ? `${d}d ${h}h ago` : `${d}d ago`;
}

export function fmtDurationMs(ms: number): string {
  const v = Math.max(0, ms);
  const rounded = Math.round(v);
  if (rounded >= 1000) return `${(v / 1000).toFixed(2)}s`;
  if (rounded >= 10) return `${rounded} ms`;
  return `${v.toFixed(1)} ms`;
}

/** Only allow http(s) trace deep-links from the gateway template. */
export function traceHref(template: string, traceId: string): string | null {
  if (!/^https?:\/\//i.test(template)) return null;
  return template.replace("{trace_id}", encodeURIComponent(traceId));
}
