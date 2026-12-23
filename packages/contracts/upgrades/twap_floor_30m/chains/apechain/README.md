# ApeChain: not covered by the 30-minute floor

Checked 23 Dec 2026, on-chain.

- Every indexed ApeChain pool is a **V3** pool on beacon `0xa4a8c60ac9e0c38f8b46316c6b3b508b3ba04415`
  (impl `0x920f45c59334b3676976f0473c37c5e2368a148b`). The V2 beacon `0x645b73af...` has no pool with funds.
- V3 pools price through `PriceAdapterAlgebra` `0x5896b1168c2558886fa590a5f57667b88a012874`
  (not upgradeable). Every route on it uses **twapInterval = 5 seconds** on Algebra pool
  `0xd54dbbbfaadca6a4d985cd08c27e24c8a06433a0` (WAPE/USDC.e), plus `0xc82b8907...` (USDT) and
  `0x95978c06...` (PNutz).
- The V3 pool has no setter for `priceAdapter` or `priceRouteHash`.

| Pool | Holds | Borrowing |
|---|---|---|
| USDC.e/WAPE `0x142e0ec1...` | 12,842.92 USDC.e | paused (Safe, Dec 21) |
| USDT/WAPE `0xc0cc8545...` | 1,002.60 USDT | open |
| PNutz/USDC.e `0x4fe77517...` | 3,895 PNutz | open |
| WAPE/USDC.e `0x4011aee0...` | 13.94 WAPE | open |

## Now: `pause-borrowing-safe-tx.json`

Safe `0x2bbd69c72b6689f31dd12b93ff59e62632e0ef41` (2 of 6) is a protocol pauser on ApeChain.
The batch calls `pauseBorrowing()` (0x475d9694) on the three open pools. Repay, withdraw and
liquidate keep working. `unpauseBorrowing()` undoes it.

## Later: a real fix

Because a route's hash is `keccak256(route bytes)`, the same routes registered on a new adapter
get the same hashes. So: deploy a `PriceAdapterAlgebra` with the same 1800-second floor as the
helper, register the existing route bytes on it, and point a new V3 pool implementation at it
(one change: read the adapter from an immutable instead of the `priceAdapter` slot). That needs
the live V3 build reproduced exactly first, as was done for V2.
