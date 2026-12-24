# Ethereum: DMT/USDC pools (checked 24 Dec 2026, on-chain)

| Pool | Lends | Idle | Pricing |
|---|---|---|---|
| `0xe934c98fe4bb38a5aff1bdf7f1460b84815d27b4` | USDC against DMT | 7,912.91 USDC | 30-min floor helper `0x1d0b2bd5...` |
| `0xa7a253efc7e631f42e1a66d497f178c033afaa81` | DMT against USDC | ~0 | same |

Both are on beacon `0x4b07570d...` (impl `0x85f3dd18...`) and the 30-minute floor is live. The risk is that
DMT moves faster than a 30-minute average: Sentinel saw the average up to 28.8% above spot on 24 Dec
(collateral overvalued, so a borrower could take too much).

`pause-dmt-borrowing-safe-tx.json`: Safe `0x9E3bfee4...2Db6` (a protocol pauser, checked with `isPauser`)
calls `pauseBorrowing()` on both. Simulated from the Safe: no revert. Repay, withdraw and liquidate keep
working. Undo: `unpauseBorrowing()` (`0x167c6314`).
