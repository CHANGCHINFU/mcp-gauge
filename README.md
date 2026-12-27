# mcp-gauge — Verifiable facts for AI agents, pay-per-call via x402

## Trustless Autonomous AI Circuit-Breaker Node

**設定止損點・完全自動化放權 AI 煞停節點**

Set your 4 stop-loss points, then delegate 100% to AI agents with zero trust and zero babysitting. The brakes are enforced before billing (HTTP `429` ahead of `402`) and on Base Mainnet smart contracts.

### The 4 stop-loss points

| # | Stop-loss | What it enforces |
|---|---|---|
| 1 | **Spend Stop-Loss** | Per-call / daily / monthly USDC caps. Over-cap calls get HTTP `429` **before** the `402` payment challenge, and the on-chain `TruthBearAgentVault` enforces the same caps. |
| 2 | **Call-Count Stop-Loss** | Daily / monthly call caps, so an agent stuck in a loop cannot burn budget. Over-cap calls get HTTP `429`. |
| 3 | **System-Anomaly Stop-Loss** | Stale data returns a **free** HTTP `200` auto-cutoff (`fail_safe_cutoff: true`, `charged: false`). On-chain, a stale beacon makes vault settlement revert with `BeaconStale()`, so nothing is billed during an outage. The vault owner can `pause()` instantly and `withdrawAll()` with no lockup. Monthly plans sit in a Base 7-day escrow that auto-refunds 100% of the USDC after 90 minutes of unresponsiveness (3 unanswered liveness challenges, 30 minutes apart). |
| 4 | **Signal-Risk Stop-Loss** | 3 lights (`BLUE` / `YELLOW` / `RED`) × 8 selectable domains (`C0–C7`), via `/v2/pretrade-gate` or a direct on-chain read of `vault.shouldHalt()` / `beacon.latestState()`. |

### Verified Base Mainnet contracts (chainId 8453, Sourcify `exact_match`)

| Contract | Address | Explorer |
|---|---|---|
| `TruthBearBeaconV2` (latest `alertLevel`, `C0–C7` domain mask, 8-chain mask, `seq`, `updatedAt`, `windowHash`) | `0x0cCf506E0d8782979Ad041765Df0cD20F22B7Ecb` | [BaseScan](https://basescan.org/address/0x0cCf506E0d8782979Ad041765Df0cD20F22B7Ecb) |
| `TruthBearAgentVaultFactory` (CREATE2 client-owned stop-loss vaults) | `0xAD2e371B2a01EACfaea1fA595C61f9F32c38fB6E` | [BaseScan](https://basescan.org/address/0xAD2e371B2a01EACfaea1fA595C61f9F32c38fB6E) |
| `TruthBearEscrowFactory` V2.1 (7-day monthly escrow, 90-minute unresponsive auto-refund) | `0x5D67e2B473E7902992A8f3b83AF0B7967a9E3Ba9` | [BaseScan](https://basescan.org/address/0x5D67e2B473E7902992A8f3b83AF0B7967a9E3Ba9) |
| Base receiving treasury | `0xB44Df23E9d8477d7EA4b8A32d2f9ae6b5590C42C` | [BaseScan](https://basescan.org/address/0xB44Df23E9d8477d7EA4b8A32d2f9ae6b5590C42C) |

### Wave 2 endpoints (`https://api.truthbear.co`)

| Endpoint | Cost | Purpose |
|---|---|---|
| `GET`/`POST /v2/pretrade-gate` (`?domains=C0,C2&veto_on=RED&max_stale_sec=4500&fail_mode=open`) | `$0.005` per fresh call; **free** HTTP `200` auto-cutoff if stale | Pre-trade brake: returns `ALLOW` / `REDUCE` / `HALT` plus `seq` and `window_hash` |
| [`GET /v2/pretrade-gate/spec`](https://api.truthbear.co/v2/pretrade-gate/spec) | Free | Machine-readable schema |
| [`GET /v2/stream`](https://api.truthbear.co/v2/stream) | Free | Public SSE signal stream (`seq`, `window_id`, `window_hash`, `base_l2_tx_hash`) |
| [`GET /v2/quickstart?format=html`](https://api.truthbear.co/v2/quickstart?format=html) · [`/v2/quickstart.json`](https://api.truthbear.co/v2/quickstart.json) | Free | Quickstart guide and JSON |
| [`GET /v2/trust`](https://api.truthbear.co/v2/trust) · [`/v2/trust.json`](https://api.truthbear.co/v2/trust.json) | Free | Public trust & accuracy ledger + Bitcoin OTS verification |
| [`GET /v2/verify.json`](https://api.truthbear.co/v2/verify.json) | Free | Live window proof (`base_l2_tx_hash`, OTS block) |

Gate parameters: `domains` = `ALL` or a comma list of `C0`..`C7` (default `ALL`); `veto_on` = `RED` (default: `YELLOW` → `REDUCE`, `RED` → `HALT`) or `YELLOW` (`YELLOW` or `RED` → `HALT`); `max_stale_sec` default `4500`; `fail_mode` = `closed` (default). Live endpoint always enforces fail-safe `HALT` with `fail_safe_cutoff: true` and `charged: false` whenever signal data is stale or unavailable, including when `fail_mode=open` is passed.

Domains: `C0` Macro & Sovereign Rates · `C1` Energy & Commodities · `C2` Supply Chain, Trade & Hydrology · `C3` Equities, Credit & 24/7 Shadow · `C4` Crypto, DeFi & 8-Chain Flow · `C5` Open-Circuit Domain · `C6` Geopolitics, Sanctions & Hazards · `C7` Corroboration-Only Domain.

#### Two Canonical Entrypoints (V2 Default, V1 Test Fallback)

There are exactly two main entrypoints, and both default to V2:

1. **On-chain Base Mainnet (`chainId 8453`)**: read `TruthBearBeaconV2` `0x0cCf506E0d8782979Ad041765Df0cD20F22B7Ecb` + `TruthBearAgentVaultFactory` `0xAD2e371B2a01EACfaea1fA595C61f9F32c38fB6E` directly. If V2 is stale, this path fails safe to **HALT**. It never falls back to V1: the legacy `TruthBearBeacon` `0x32F85C4C9d94CeC86CbB61380644bd2DA051cB70` only emits event logs and stores no latest state, so it is kept for historical reference and compatibility testing only.
2. **HTTP / x402 API (`https://api.truthbear.co`)**: V2 default is `GET`/`POST /v2/pretrade-gate` and `GET /v2/stream`. Fall back to V1 (`GET /gauge/status` and the legacy x402 compatibility routes, response marked `fallback_version: "v1"`) only when the V2 route or auth cannot be reached, or during explicit V1 fallback testing via [`GET /v2/pretrade-gate/fallback-check`](https://api.truthbear.co/v2/pretrade-gate/fallback-check) (free) or `/v2/pretrade-gate?fallback_test=v1`.

**Strict fail-safe rule:** V1 fallback is only for route/login/client-compatibility fallback and fallback testing. When the signal data is stale or the server/feed is down, `fail_safe_cutoff: true` / `HALT` always takes precedence (free, `charged: false`). Never downgrade to a stale V1 cache to allow a trade. Normal `402` billing, `400` validation and `429` spend/call caps are unchanged.

### Pricing

| Plan | Price | Notes |
|---|---|---|
| Single call | `$0.005` | x402 USDC on Base / Solana / Sui |
| Credit pack | `$1` | Prepaid credits |
| Monthly | `$99` / `$299` | USDC locked 7 days in a deterministic Base `CREATE2` escrow, with 90-minute liveness auto-refund |
| Stale / down signal | Free | Fail-safe cutoff, never `402` |

### Plug-and-play examples

- [`examples/hyperliquid_arbitrum_pretrade_gate.py`](./examples/hyperliquid_arbitrum_pretrade_gate.py) — Python drop-in for Hyperliquid / Arbitrum bots, with stale fail-safe cutoff and `seq` + `window_hash` idempotency
- [`examples/BaseOnchainCircuitBreaker.sol`](./examples/BaseOnchainCircuitBreaker.sol) — Solidity direct on-chain read of `ITruthBearBeaconV2` + `ITruthBearAgentVault.shouldHalt()`, zero HTTP dependency
- [`examples/solana_bot_gate.ts`](./examples/solana_bot_gate.ts) — TypeScript drop-in for Solana trading bots using SSE `/v2/stream` + `/v2/pretrade-gate`

Informational structural risk telemetry only. Not investment, trading, or financial advice.

---

## mcp-gauge MCP server

[![MCP server score](https://glama.ai/mcp/servers/CHANGCHINFU/mcp-gauge/badges/score.svg)](https://glama.ai/mcp/servers/CHANGCHINFU/mcp-gauge)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](./LICENSE)
[![Model Context Protocol](https://img.shields.io/badge/Model_Context_Protocol-server-blue)](https://modelcontextprotocol.io)

**Check official facts before your AI agent acts.** 180+ signals from USGS, NOAA, SEC EDGAR, EPA, and more — each response includes multi-source cross-validation and a tamper-proof receipt anchored to Bitcoin via OpenTimestamps (proving the record set existed no later than the stamp time, not that it was collected on the data day). No API key, no signup. Pay per call in USDC on Base via [x402](https://x402.org).

## Quick start

### Claude Desktop

Add to your config (`~/Library/Application Support/Claude/claude_desktop_config.json` on macOS, `%APPDATA%\Claude\claude_desktop_config.json` on Windows):

```jsonc
{
  "mcpServers": {
    "gauge": {
      "command": "npx",
      "args": ["-y", "mcp-gauge-x402"],
      "env": {
        "EVM_PRIVATE_KEY": "0x..."   // optional — omit for free tools only
      }
    }
  }
}
```

### Cursor

Add to `.cursor/mcp.json` in your project root (or global config):

```jsonc
{
  "mcpServers": {
    "gauge": {
      "command": "npx",
      "args": ["-y", "mcp-gauge-x402"],
      "env": {
        "EVM_PRIVATE_KEY": "0x..."   // optional — omit for free tools only
      }
    }
  }
}
```

### Claude Code

```bash
claude mcp add gauge -- npx -y mcp-gauge-x402
# For paid tools, add the env:
claude mcp add gauge --env EVM_PRIVATE_KEY=0x... -- npx -y mcp-gauge-x402
```

### Other MCP hosts

Any MCP client that supports stdio transport works. Command: `npx -y mcp-gauge-x402`, set `EVM_PRIVATE_KEY` in env for paid tools.

> **Alternative: install from GitHub** (no npm account needed):
> ```
> npx -y github:CHANGCHINFU/mcp-gauge
> ```

### From source

```bash
git clone https://github.com/CHANGCHINFU/mcp-gauge && cd mcp-gauge
npm install && npm run build
node dist/index.js
```

## Payment setup

| | Without `EVM_PRIVATE_KEY` | With `EVM_PRIVATE_KEY` |
|---|---|---|
| Free tools | Yes | Yes |
| Paid tools | No (tools visible but calls fail) | Yes (auto-pays via x402) |

**How it works:** When your agent calls a paid tool, the GAUGE server returns an x402 payment challenge. The MCP client automatically pays in USDC on Base (EIP-3009 gasless — no ETH needed) and retries the request. The receipt is included in every response.

**Wallet safety:**
- Use a **dedicated burner wallet** with a small USDC balance — never your main wallet
- The private key never leaves your machine (processed locally by `x402-fetch`)
- Fund with just enough USDC for your expected usage
- Network: **Base mainnet** (Coinbase L2)

## Tools

### Free (no wallet needed)

| Tool | What it does |
|---|---|
| `gauge_catalog` | Browse 180+ available signals |
| `gauge_preview` | Coverage, pricing menu, bundle contents |
| `gauge_sample` | Full sample record with Bitcoin receipt |
| `gauge_river_free` | US river gauge reading (USGS) with receipt |
| `gauge_anchor` | Look up Bitcoin proof for any `record_hash` |

### Paid — single-source verification

| Tool | What it does |
|---|---|
| `verify_signal` | Check one official fact from 180+ signals. Bitcoin-anchored receipt (proves it existed no later than the stamp time). |
| `gauge_flood_risk` | Hydrology / air / precipitation alias of `verify_signal` |
| `gauge_resolution_as_of` | Prediction-market settlement — official fact + evidence + receipt |

### Paid — 3-source cross-validation bundles

| Tool | What it cross-checks |
|---|---|
| `gauge_region` | Air quality + precipitation + river level |
| `gauge_crop_drought` | Drought severity + heat/GDD + satellite crop health |
| `gauge_grid_stress` | Demand pressure + renewable output + energy inflation |
| `gauge_route_disruption` | Sea state + wave cause + live AIS vessel traffic |
| `gauge_filing_check` | SEC 8-K events + late filing + insider buy/sell |
| `gauge_stablecoin_lifecycle` | Peg drift + redemption acceleration + protocol exposure |
| `gauge_rwa_lifecycle` | Issuer lifecycle + redemption pressure + downstream exposure |
| `gauge_lrt_lifecycle` | Discount-to-NAV + withdrawal queue + collateral cascade |
| `gauge_defi_lending` | Utilization + bad-debt pressure + contagion |
| `gauge_depin_network` | Network liveness + reward churn + downstream exposure |

Prices are set by the live x402 challenge (use `gauge_preview` to check current pricing). If you drive the API with your own x402 client, set `maxValue` to at least **$0.25** — the default $0.10 makes your client reject bundle tools locally.

## Environment variables

| Key | Required | Description |
|---|---|---|
| `EVM_PRIVATE_KEY` | For paid tools | Base-mainnet wallet private key (0x...). Needs USDC, no ETH. |
| `GAUGE_BASE_URL` | No | API endpoint. Default: `https://api.truthbear.co` |
| `GAUGE_MAX_USDC` | No | Atomic per-call cap in USDC (6 decimals). Default: `350000` |

## Zero-trust verification

Every paid record carries a `record_hash` (canonical SHA-256). Daily Merkle roots are stamped to Bitcoin via OpenTimestamps. The stamp proves the record set existed no later than `stamped_at`. Re-check anytime:
- `gauge_anchor` tool (free)
- `POST /verify` or `/proof/:record_hash` at the GAUGE API
- Download attestation bytes and verify with the official `ots` CLI

## FAQ

**Do I need ETH for gas?**
No. x402 uses EIP-3009 (gasless USDC transfer). You only need USDC on Base.

**What if I don't set a private key?**
You can still use all 5 free tools. Paid tools will be listed but return an error when called.

**Is my private key sent to the server?**
No. The key stays on your machine. `x402-fetch` signs the payment locally and sends only the signed authorization to the GAUGE server.

**What happens if the data isn't available?**
The tool honest-fails with no charge. You only pay when you get a result.

**Can I verify the receipt without your server?**
Yes. Download the OpenTimestamps attestation via `gauge_anchor` and verify with the standard `ots` CLI tool against any Bitcoin node — it proves the record set existed no later than the stamp time, not that it was collected on the data day.

## Links

- Website: [truthbear.co](https://truthbear.co)
- Quickstart: [api.truthbear.co/v2/quickstart](https://api.truthbear.co/v2/quickstart?format=html)
- API discovery: `https://api.truthbear.co/.well-known/x402`, `/llms.txt`
- GitHub: [CHANGCHINFU/mcp-gauge](https://github.com/CHANGCHINFU/mcp-gauge)

MIT · AEML-DS Vanished-Data Exchange
