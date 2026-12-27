/**
 * Solana trading bot drop-in for Truth Bear.
 * Trustless Autonomous AI Circuit-Breaker Node (設定止損點・完全自動化放權 AI 煞停節點).
 *
 * 1. Free SSE: GET https://api.truthbear.co/v2/stream
 *    event "signal" carries seq, window_id, window_hash, alert_level, base_l2_tx_hash.
 * 2. Gate:     GET https://api.truthbear.co/v2/pretrade-gate?domains=C4,C6&veto_on=YELLOW&fail_mode=closed
 *    Fresh signal costs $0.005 via x402 (USDC on Solana / Base / Sui) or a credit / monthly key.
 *    Stale or down signal is a FREE HTTP 200 with fail_safe_cutoff=true, charged=false.
 *
 * Payment: pass an x402-enabled fetch, e.g.
 *   import { wrapFetchWithPayment } from "x402-fetch";
 *   const pay = wrapFetchWithPayment(fetch, solanaSigner);
 * or pass a fetch that adds "Authorization: Bearer <credit key>".
 *
 * Idempotency: seq + window_hash identifies one window; repeats are flagged duplicateWindow.
 * Node 18+ (global fetch, ReadableStream). No other dependencies.
 *
 * Informational structural risk telemetry only. Not investment, trading, or financial advice.
 */

const API = "https://api.truthbear.co";
const seenWindows = new Set<string>();

export interface StreamSignal {
  seq: number;
  window_id: string;
  window_hash: string;
  alert_level: "BLUE" | "YELLOW" | "RED";
  chain_bitmask: number;
  base_l2_tx_hash: string;
  updated_at: string;
  age_sec: number;
  stale: boolean;
  beacon_contract: string;
  agent_vault_factory: string;
}

export interface GateDecision {
  action: "ALLOW" | "REDUCE" | "HALT" | "PAYMENT_REQUIRED";
  httpStatus: number;
  failSafeCutoff: boolean;
  charged: boolean;
  duplicateWindow: boolean;
  seq?: number;
  window_hash?: string;
  raw: Record<string, unknown>;
}

/** Read the first "signal" event from the free public SSE stream, then disconnect. */
export async function latestStreamSignal(timeoutMs = 10000): Promise<StreamSignal> {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), timeoutMs);
  try {
    const res = await fetch(API + "/v2/stream", { headers: { Accept: "text/event-stream" }, signal: ctrl.signal });
    if (!res.ok || !res.body) throw new Error("stream HTTP " + res.status);
    const reader = res.body.getReader();
    const decoder = new TextDecoder();
    let buf = "";
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      buf += decoder.decode(value, { stream: true });
      const blocks = buf.split("\n\n");
      buf = blocks.pop() ?? "";
      for (const block of blocks) {
        const lines = block.split("\n");
        if (!lines.some((l) => l.trim() === "event: signal")) continue;
        const data = lines.find((l) => l.startsWith("data: "));
        if (data) {
          await reader.cancel();
          return JSON.parse(data.slice(6)) as StreamSignal;
        }
      }
    }
    throw new Error("stream ended before a signal event");
  } finally {
    clearTimeout(timer);
  }
}

export interface GateOptions {
  domains?: string; // "ALL" or comma list of C0..C7
  vetoOn?: "RED" | "YELLOW";
  maxStaleSec?: number;
  failMode?: "open" | "closed";
}

/** Call the paid pre-trade gate with an x402-enabled (or credit-key) fetch. */
export async function pretradeGate(payFetch: typeof fetch, opts: GateOptions = {}): Promise<GateDecision> {
  const failMode = opts.failMode ?? "closed";
  const q = new URLSearchParams({
    domains: opts.domains ?? "C4,C6",
    veto_on: opts.vetoOn ?? "YELLOW",
    max_stale_sec: String(opts.maxStaleSec ?? 4500),
    fail_mode: failMode,
  });
  let status = 0;
  let body: Record<string, unknown> = {};
  try {
    const res = await payFetch(API + "/v2/pretrade-gate?" + q.toString());
    status = res.status;
    body = (await res.json().catch(() => ({}))) as Record<string, unknown>;
  } catch {
    status = 0;
  }

  let action: GateDecision["action"];
  let failSafeCutoff = Boolean(body.fail_safe_cutoff);
  if (status === 200 && typeof body.action === "string") {
    action = body.action as GateDecision["action"];
  } else if (status === 429) {
    action = "HALT"; // spend / call-count stop-loss, before billing
  } else if (status === 402) {
    action = "PAYMENT_REQUIRED";
  } else {
    action = failMode === "closed" ? "HALT" : "ALLOW";
    failSafeCutoff = true;
  }

  const seq = typeof body.seq === "number" ? body.seq : undefined;
  const windowHash = typeof body.window_hash === "string" ? body.window_hash : undefined;
  const key = seq !== undefined && windowHash ? seq + ":" + windowHash : undefined;
  const duplicateWindow = key !== undefined && seenWindows.has(key);
  if (key !== undefined) seenWindows.add(key);

  return {
    action,
    httpStatus: status,
    failSafeCutoff,
    charged: status === 200 && !failSafeCutoff && body.charged !== false,
    duplicateWindow,
    seq,
    window_hash: windowHash,
    raw: body,
  };
}

/** Example: check the free stream, then ask the gate before placing a Solana order. */
export async function solanaBotGate(payFetch: typeof fetch, opts: GateOptions = {}) {
  const stream = await latestStreamSignal().catch(() => null);
  const gate = await pretradeGate(payFetch, opts);
  const streamKey = stream ? stream.seq + ":" + stream.window_hash : null;
  return { stream, streamKey, ...gate };
}
