# Security Policy

## Reporting a Vulnerability

Please report security vulnerabilities responsibly to **security@truthbear.co** (see also `https://truthbear.co/.well-known/security.txt` and `https://truthbear.co/security`).

Do not test against live customer wallets or run volumetric denial-of-service traffic against production endpoints (`api.truthbear.co` / `truthbear.co`).

## Verified Base Mainnet Smart Contracts (Sourcify `exact_match`)

| Contract | Address (`eip155:8453`) | Sourcify |
| --- | --- | --- |
| **TruthBearEscrowFactory V2.2** | `0xb1C12F794b76A1135963D749459db7c2E06878e1` | https://repo.sourcify.dev/contracts/full_match/8453/0xb1C12F794b76A1135963D749459db7c2E06878e1/ |
| **TruthBearBeaconV2** | `0x0cCf506E0d8782979Ad041765Df0cD20F22B7Ecb` | https://repo.sourcify.dev/contracts/full_match/8453/0x0cCf506E0d8782979Ad041765Df0cD20F22B7Ecb/ |
| **TruthBearAgentVaultFactory** | `0xAD2e371B2a01EACfaea1fA595C61f9F32c38fB6E` | https://repo.sourcify.dev/contracts/full_match/8453/0xAD2e371B2a01EACfaea1fA595C61f9F32c38fB6E/ |

## Architecture Guarantees

- **7-Day On-Chain Escrow Self-Refund:** Monthly plans lock USDC in per-order non-upgradeable CREATE2 escrow contracts for 7 days with pro-rata refund and automated 3-strike 30-minute liveness self-refund (`>= 90 min` unanswered -> 100% USDC self-refund, 6-hour anti-griefing cooldown, buyer-callable `cancelDispute()`).
- **Strict Fail-Safe Cutoff:** Stale or unavailable signals return free HTTP 200 `action=HALT` (`fail_safe_cutoff: true`, `charged: false`).
- **Pre-Billing Spend Caps:** Per-tx, rolling 24h, and rolling 30d spend/call caps return HTTP 429 before x402 billing.
- **Read-Only Vault & Strict Allowlist:** This public repository contains client SDKs, MCP server, documentation, and reference contract examples only. No server secrets or internal model weights are stored here.
