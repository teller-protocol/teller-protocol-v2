# Price-cap review of the V2 pools, ranked by money at risk (22 Dec 2026)

**Money at risk** = principal a borrower could take today (`getPrincipalAmountAvailableToBorrow`) plus principal
lent and not repaid. Sources: on-chain reads (Etherscan via Composio) for the pools below, the Teller Pro index
(`list_pools`, `all_loan_snapshots`) for the other ~270 pools, and `token_prices` for market prices. Some price rows
are days old; DRB's is from 7 Dec.

**How the cap protects a pool.** A borrower can only profit from a pushed-up oracle if the collateral's *market*
value is below the loan. The loan per collateral token is at most `cap / CR`. So the "drop before loss" column
says how far the market price must fall below today's, with the oracle held at the cap, before a loan is worth more
than its collateral. Bigger is safer. Deep oracle pools (WETH, PAXG) are too expensive to hold at the cap for
30 minutes, so their small numbers matter less than they look.

| # | Chain | Pool | At risk (USDC) | Cap ÷ market | CR | Drop before loss | Oracle route | Verdict |
|---|---|---|---|---|---|---|---|---|
| 1 | Base | USDC/TIBBIR `0x13cd7cf4…097b` | 31,990 free + 36,551 lent | 1.30 | 500% | 74% | `0xb08a32fb…9908`, 600 slots, liquid | OK. Raise route slots to 1500 before the Base floor |
| 2 | Arbitrum | USDC/APE `0x84868a18…ff95` | 40,566 | 1.49 | 350% | 57% | `0xbfe1646f…a401`: **zero liquidity, 10 slots** | **Fix now.** The oracle can be moved for free and goes stale; only the cap holds it |
| 3 | Ethereum | USDC/PAXG `0xb2e9832a…f7ee2` | 16,080 | 1.34 | 200% | 33% | `0x5ae13baa…4082`, 2500 slots | OK (gold, deep pool) |
| 4 | Ethereum | USDC/WETH `0x63276613…a422` | 15,872 | 1.57 | 200% | 22% | `0x88e6a0c2…5640` (5 bp, deepest pool) | OK, unmovable for 30 min; tighten to 1.3× if you want headroom |
| 5 | ApeChain | USDC/WAPE `0x142e0ec1…5b5b` | 10,274 | - | 300% | - | - | Paused earlier; recheck it is still paused |
| 6 | Base | USDC/DRB `0x67867f39…40e3` | 8,219 | **3.41** | 500% | 32% | - | **Tighten cap** |
| 7 | Ethereum | USDC/DMT `0xe934c98f…27b4` | 6,330 | **3.40** | 400% | **15%** | - | **Tighten cap** (worst headroom) |
| 8 | Ethereum | USDC/APU `0xf03bdf72…85f7` | 5,499 + 299 lent | 1.48 | - | - | - | OK |
| 9 | Base | USDC/KTA `0xecd32cac…f4ea` | 5,305 | 1.36 | - | - | - | OK |
| 10 | Ethereum | USDC/AAVE `0xb70e4bab…d50e` | 4,402 | 1.15 | - | - | - | OK |
| 11 | Ethereum | USDC/ONDO `0x69e03fdf…6205` | 4,095 | 1.15 | - | - | - | OK |
| 12 | Base | USDC/CLANKER `0x6f83bbe5…4ffd` | 4,052 | **3.28** | - | - | - | **Tighten cap** |
| - | Ethereum | USDC/WQUIL `0x914f6c8e…ffb1` | 5,149 | ~2.1 if 8 decimals (check) | - | - | - | Check decimals; likely tighten |
| - | Katana | POL/vbUSDC `0x7a1f27a6…84bb` | ~3,100 (55,589 POL) | not read | 300% | - | - | Read cap and route |
| - | Robinhood | USDG/TIBBIR `0x09aa483a…549c` | 2,445 lent | not read | - | - | - | Read cap and route |

All of the remaining ~270 pools have under about 1,000 USDC available (most hold 0.40–0.80 USDC of seed liquidity).
The large overdue balances in the loan index (MASA, BITCOIN, xFT… loans of up to 490k USDC on Ethereum, Arbitrum,
Polygon) are V1/LCF commitments, not V2 pools, and are not exposed to this oracle.

## Proposed actions (pool owner, `setMaxPrincipalPerCollateralAmount`, raw USDC per whole collateral token)

Targets are 1.5× today's market price, so the loan can be at most 1.5/CR of collateral value:

| Pool | Now | Proposed | Raw value |
|---|---|---|---|
| Ethereum USDC/DMT `0xe934…27b4` | 2.1766 | 0.96 | `960000` |
| Base USDC/CLANKER `0x6f83…4ffd` | 27.46 | 12.57 | `12570000` |
| Base USDC/DRB `0x6786…40e3` | 0.000237 | 0.000104 (confirm price first; the row is 15 days old) | `104` |

**Arbitrum USDC/APE**: pause borrowing on `0x84868a18…ff95` (owner `0x6ED96705…5ff0`) until its route points at an
APE/USDC or APE/WETH pool with real liquidity. Lenders' 40,566 USDC currently relies on the cap alone.

These caps assume the same raw encoding as the existing ones (they read 1.15–1.6× market on the other pools, which
fits). Read the pool owner and simulate each call before signing.
