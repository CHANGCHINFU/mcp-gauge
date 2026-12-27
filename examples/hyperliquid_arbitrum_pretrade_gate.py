#!/usr/bin/env python3
"""Hyperliquid / Arbitrum pre-trade gate drop-in for Truth Bear.

Trustless Autonomous AI Circuit-Breaker Node (設定止損點・完全自動化放權 AI 煞停節點).

Ask the brake before every order:
  GET https://api.truthbear.co/v2/pretrade-gate?domains=C3,C4&veto_on=RED&max_stale_sec=4500&fail_mode=open

- Fresh signal: $0.005 per call via x402 (USDC), or a $1 credit-pack / $99-$299 monthly key
  sent as "Authorization: Bearer <key>" or "X-TruthBear-Credit-Key: <key>".
- Stale or down signal: FREE HTTP 200 with fail_safe_cutoff=true and charged=false.
  Live server enforces strict fail-safe action=HALT on stale/down signals (charged=false).
  Try free deterministic replay first: GET https://api.truthbear.co/v2/sandbox
- Spend / call-count caps: HTTP 429 before any 402 payment challenge (never charged).
- Idempotency: the same (seq, window_hash) is the same hourly window; a repeat is flagged
  so the bot does not act on one window twice.

Standard library only. Set TRUTHBEAR_KEY to a credit/monthly key, or replace
auth_headers() with your own x402 client (the 402 -> sign USDC -> retry flow).

Informational structural risk telemetry only. Not investment, trading, or financial advice.
"""
import json
import os
import urllib.error
import urllib.parse
import urllib.request

GATE = "https://api.truthbear.co/v2/pretrade-gate"
_seen_windows = set()


def auth_headers():
    key = os.environ.get("TRUTHBEAR_KEY", "").strip()
    return {"Authorization": "Bearer " + key} if key else {}


def pretrade_gate(domains="C3,C4", veto_on="RED", max_stale_sec=4200, fail_mode="closed", timeout=5):
    """Return a dict: action in ALLOW / REDUCE / HALT, plus duplicate_window and http_status."""
    query = urllib.parse.urlencode({
        "domains": domains, "veto_on": veto_on,
        "max_stale_sec": max_stale_sec, "fail_mode": fail_mode,
    })
    req = urllib.request.Request(GATE + "?" + query, headers={"Accept": "application/json", "User-Agent": "truthbear-example/1.0", **auth_headers()})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            status, body = resp.status, json.loads(resp.read() or b"{}")
    except urllib.error.HTTPError as err:
        status = err.code
        try:
            body = json.loads(err.read() or b"{}")
        except ValueError:
            body = {}
    except (urllib.error.URLError, TimeoutError, OSError):
        # Truth Bear unreachable: treat as a free fail-safe cutoff, follow fail_mode.
        return {"action": "HALT" if fail_mode == "closed" else "ALLOW", "fail_safe_cutoff": True,
                "charged": False, "http_status": 0, "duplicate_window": False, "reason": "GATE_UNREACHABLE"}

    body["http_status"] = status
    if status == 429:  # spend or call-count stop-loss hit before billing
        body.update(action="HALT", charged=False, reason=body.get("reason", "SPEND_OR_CALL_CAP"))
    elif status == 402:  # payment required: plug in your x402 client, then retry
        body.update(action="PAYMENT_REQUIRED", charged=False)
    elif status != 200:
        body.update(action="HALT" if fail_mode == "closed" else "ALLOW", fail_safe_cutoff=True, charged=False)

    window = (body.get("seq"), body.get("window_hash"))
    body["duplicate_window"] = window[0] is not None and window in _seen_windows
    if window[0] is not None:
        _seen_windows.add(window)
    return body


if __name__ == "__main__":
    g = pretrade_gate()
    print(json.dumps(g, indent=2))
    if g.get("fail_safe_cutoff"):
        print("DECISION: Truth Bear stale/unreachable -> use your own risk rules (not charged)")
    elif g.get("duplicate_window"):
        print("DECISION: same seq + window_hash already handled -> no new action")
    elif g.get("action") == "HALT":
        print("DECISION: cancel open orders and stop")
    elif g.get("action") == "REDUCE":
        print("DECISION: cut order size (e.g. size *= 0.5)")
    elif g.get("action") == "PAYMENT_REQUIRED":
        print("DECISION: pay the x402 challenge or send a credit key, then retry")
    else:
        print("DECISION: proceed")
