# Lender pools V2: 30-minute TWAP floor

## The change

One line in `contracts/price_oracles/UniswapPricingHelper.sol`:

```diff
     function getSqrtTwapX96(address uniswapV3Pool, uint32 twapInterval)
         internal
         view
         returns (uint160 sqrtPriceX96)
     {
+        if (twapInterval < 1800) twapInterval = 1800; // 30-minute TWAP floor; spot (0) and short windows are no longer used
         if (twapInterval == 0) {
```

Every V2 pool price read goes through this function, so any route window under
1800s, including 0 (the spot price), is read as 1800s. Longer windows are kept.
Tests: `tests/price_oracles/UniswapPricingHelper_TwapFloor_Test.sol`. They fail without the line.

The pool contracts do not change. A V2 pool holds the helper's address as the
immutable `UNISWAP_PRICING_HELPER`, set in its constructor. So per chain:

1. Deploy the new `UniswapPricingHelper` (a plain contract, no owner).
2. Deploy that chain's **currently live** V2 implementation build again, unchanged,
   with only the fourth constructor argument (`_uniswapPricingHelper`) set to the new helper.
   Do not compile the repo's current V2 source for this: the live builds come from older
   commits (Base's is pinned in `../base_pool_v2_max_withdraw_delay_30d/`).
3. Point the V2 beacon at it through the protocol timelock (as in PR #359).

V3 pools are not covered (their price adapters are separate, non-upgradeable
contracts). V1 ("Smart") pools compile the pricing library in; they would need the same
line in `UniswapPricingLibraryV2.sol` only if one still holds funds.

## Before the upgrade: observation slots

A 30-minute TWAP needs each Uniswap pool to have stored a price snapshot at least
30 minutes old. 63 pools in Teller routes keep one slot (or too few), so a single
swap would make borrows revert for 30 minutes. `observation-slots/` raises them with
`increaseObservationCardinalityNext(n)`: open to anyone, it only adds storage slots and
cannot lower them, and it changes no price or balance.

- 100 slots per pool (150 for mainnet `0xc7bbec68…0e9b`, which is busy; 50 on HyperEVM).
- Batches stay under ~12M gas because of the 16,777,216 per-transaction cap. HyperEVM's
  small blocks hold ~2M gas, so its four calls are one per file.
- Pool list from the sentinel's TWAP readiness check (Railway logs, 2026-12-21 11:24 UTC,
  `TWAP-not-ready` and `TWAP-fragile`); all 63 addresses were matched back to those lines.
- `calls.csv` has the same calls as raw calldata, for sending from any wallet.

Send them at least a day before step 3. The sentinel repeats the check on every start,
so after a redeploy every chain should report all pools ready and none fragile.
