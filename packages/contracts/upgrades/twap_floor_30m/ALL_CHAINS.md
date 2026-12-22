# 30-minute TWAP floor: every remaining transaction (22 Dec 2026)

Three groups, in this order: **A** observation slots (buffers), **B** pool caps, **C** the upgrade per chain.
Every file is a Safe Transaction Builder batch (Safe app > Transaction Builder > drag the JSON in).
Each folder also has a `calls.csv` with the raw `to` + `data` for sending from a plain wallet.

## A. Buffers still to send

Source: the sentinel's TWAP readiness check, 18:53 UTC run. Base, Arbitrum, BSC, HyperEVM, Katana and Polygon
already show the earlier raise (`next 100` / `next 50`); those slots fill as trades happen, so nothing more is needed there.
`increaseObservationCardinalityNext` only adds storage, so **anyone** can send these: any wallet or Safe, gas only.

| # | Chain | File | What | Why |
|---|---|---|---|---|
| 1 | Ethereum | `observation-slots/mainnet-observation-slots-1-of-6.json` … `6-of-6.json` (29 pools) | 1 → 100 slots (0xc7bb 51 → 150, 0x7645 10 → 100) | **Not sent:** every Ethereum route still reads `next 1`. Must land before the Ethereum upgrade. About 2.2M gas per pool |
| 2 | XDC | `observation-slots/xdc-observation-slots-1-of-1.json` | 0x29f8: 1 → 100 | Not sent; flagged `TWAP-not-ready` |
| 3 | Base | `buffers-round2/base-dc8f-to-100.json` | 0xdc8f: 20 → 100 | New: 20 slots cover 57 min now, only 1 slot of spare |
| 4 | Polygon | `buffers-round2/polygon-a4d8-step1-to-1500.json`, then `step2-to-2000` | 1000 → 1500 → 2000 | Spare room on the main route (the Debit link from this morning expired unsigned) |
| 5 | Katana | `buffers-round2/katana-42c0-to-1500.json` | 1000 → 1500 | Flagged `TWAP-not-ready` at 12:54; clear at 18:53. Cheap insurance |

Not needed now: TIBBIR 0xb08a (600 slots, not flagged), the large WETH/USDC routes (an older run flagged them
with `history 0s`; the latest run is clear, so that was a failed read).

## B. Pool-owner calls (caps)

`setMaxPrincipalPerCollateralAmount(uint256)` (selector `0x80bde5ac`) is **pool-owner only** and changes only how much a
**new** borrow can take; open loans, repay, withdraw and liquidate are untouched. New caps = the pool's current
30-minute price (cap at or below market, never above) (read from the pool itself via `calculateCollateralRequiredToBorrowPrincipal(1 USDC)`).

| File | Pool | Owner that signs | Cap now → new |
|---|---|---|---|
| `pool-caps/ethereum-DMT-cap.json` | ETH USDC/DMT 0xe934c98f… | Safe 0x6ED9…5ff0 (1 signer) | 2,176,600 (4.6x price) → **471,000** |
| `pool-caps/base-DRB-cap.json` | Base USDC/DRB 0x67867f39… | Safe 0x6ED9…5ff0 | 237 (2.7x) → **87** |
| `pool-caps/arbitrum-APE-borrow-off.json` | Arb USDC/APE 0x84868a18… | Safe 0x6ED9…5ff0 | 72,350 → **1** = borrowing off (its price route has zero liquidity). Not 0: 0 means *no cap* |
| `pool-caps/base-CLANKER-cap.json` | Base USDC/CLANKER 0x6f83bbe5… | 0x495f…5ada (not a Safe: send from that wallet) | 27,460,000 (3.3x) → **8,277,000** |

Same rule not yet applied to the other pools still above market: AAVE, ONDO (1.15x), PAXG (1.34x), WETH (1.57x), APU (1.48x), KTA (1.36x), WQUIL (~2.1x).

## C. The upgrade, per chain

Same three steps as Polygon, but these helpers are not proxies, so each chain gets a new helper **and** a new pool
implementation (the live code byte for byte, only the helper constructor argument changed), then a timelocked
`beacon.upgradeTo`.

1. **Deploy the helper.** Send `helper-v1/UniswapPricingHelper-floor-initcode.txt` as a contract-creation tx (no args).
   Same file on every chain below. Check: `keccak(runtime code)` = `0xdf52e2e0…a97421`.
2. **Deploy the pool implementation.** `python3 chains/make_upgrade_txs.py <chain> pool-deploy <NEW_HELPER>` writes
   `chains/<chain>/pool-impl-deploy-data.txt`; send it as a contract-creation tx. For bsc/hyperevm/apechain add `--rpc <URL>`.
   Then lock it as on Base (`base/README.md` step 3).
3. **Schedule, wait, execute.** `python3 chains/make_upgrade_txs.py <chain> safe <NEW_IMPL>` writes
   `chains/<chain>/1-schedule-safe-tx.json` + `2-execute-safe-tx.json`. The proposer Safe signs 1, waits the delay, signs 2.
4. **Check:** `beacon.implementation()` = new; any pool's `UNISWAP_PRICING_HELPER()` (0xedd0ef0d) = new helper.
   Rollback = step 3 with the old implementation.

| Chain | Beacon | Live impl (rollback) | Timelock, delay | Proposer Safe | Pool code |
|---|---|---|---|---|---|
| Base | 0x7848…dc83 | 0xf5d3…239a | 0x6bbf…73b8, 2 h | 0x2f74…f66a | own kit: `base/` |
| Ethereum | 0x4b07…497c | 0x477e…2eca | 0xe677…72c4, 3 min | 0x9E3b…2Db6 (3 signers, role checked) | offline, `3dc10eaf` |
| Arbitrum | 0xcdc3…9a2d | 0xb963…ae0c | 0x6bbf…73b8, 2 h | 0xd914…051b (2 signers, role checked) | offline, `3dc10eaf` |
| Optimism | 0xb080…9226 | 0x6a35…721c | 0x6b1e…f1d8, 3 min | not read (0x9E3b is *not* a proposer): pass `--safe` | offline, `3dc10eaf` |
| Katana | 0x8AAd…Bff0 | 0x7848…dc83 | 0xfa87…c2b5, 3 min | not read: pass `--safe` | offline, `3dc10eaf` |
| BSC | 0x645b…7Cd6 | 0xf6e9…c4a3 | 0xbf4e…d534, 3 min | not read: pass `--safe` | older build, read over `--rpc` |
| HyperEVM | 0x0EfD…61aa | 0x437b…935c | 0xbf4e…d534, 3 min | not read: pass `--safe` | older build, read over `--rpc` |
| ApeChain | 0x645b…7Cd6 | not readable via Etherscan | 0x6b1e…f1d8 (recorded) | not read | `--rpc` + `--creation-tx` + `--delay` |
| Robinhood, XDC, Arc | — | — | — | — | **not ready**: different helper version, needs its own patched build |

To check a proposer before signing: `timelock.hasRole(0xb09aa5ae…82b6819cc1, <safe>)` (selector `0x91d14854`) must be true.

Tested: the generator rebuilds each live implementation's exact creation data (code + old args) for ethereum, arbitrum,
optimism and katana; the schedule/execute encoder reproduced Polygon's executed calldata and operation id.
Suggested order: Ethereum (after A1 fills) and Base first (most money), Arbitrum, then the 3-minute chains.
