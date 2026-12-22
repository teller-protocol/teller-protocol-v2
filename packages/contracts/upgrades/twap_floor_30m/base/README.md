# Base: 30-minute TWAP floor (new helper + new pool implementation behind the V2 beacon)

On Base the pools read prices through `UNISWAP_PRICING_HELPER` `0xAd0fD594…deEF`, an immutable constructor argument
of the pool implementation, and that helper is not a proxy. So the floor needs a new helper **and** a new pool
implementation pointed at it.

| Role | Address |
|---|---|
| V2 pool beacon | `0x7848585b707F54CcF7044F8C82CF53F43100dc83` |
| Live implementation (30-day withdraw-delay build) | `0xf5d3E8aCf964d4b95ec87B2E849A5Cee3e62239a` |
| Beacon owner: TimelockController (min delay 7200 s) | `0x6BBf498C429C51d05bcA3fC67D2C720B15FC73B8` |
| Proposer / executor Safe | `0x2f74c448CF6d613bEE183fE35dB0c9AC5084F66A` |
| Live helper | `0xAd0fD5947877382E493e17Fb37303D94c4A1deEF` |

The new implementation is the **same creation code** as `0xf5d3…` (`../../base_pool_v2_max_withdraw_delay_30d/`), with
the same constructor args, except `_uniswapPricingHelper`. Nothing in the pool's code or storage layout changes;
`make_base_txs.py pool-deploy` asserts the other three args are untouched.

## Steps

0. **Observation slots first.** Raise the Base route pools that cannot cover 30 minutes, including TIBBIR's
   `0xb08a32FB67F910fCFE5Dc9561a6EA4A159BD9908` (600 slots now) to 1500, plus the Base batches in
   `../observation-slots/` if not yet sent.
1. **Deploy the helper**: `../helper-v1/UniswapPricingHelper-floor-initcode.txt` → `NEW_HELPER`. Check its runtime
   keccak is `0xdf52e2e0…7421`.
2. `python3 make_base_txs.py pool-deploy NEW_HELPER`, then deploy `pool-impl-deploy-data.txt` → `NEW_IMPL`.
3. **Lock `NEW_IMPL`**: the deployer calls `initialize` on it right away, then `transferOwnership` to the Safe, with the
   same calldata as step 1b of `../../base_pool_v2_max_withdraw_delay_30d/README.md`. If `initialize` reverts
   "already initialized", deploy again.
4. Check before scheduling: `NEW_IMPL.UNISWAP_PRICING_HELPER() == NEW_HELPER`,
   `NEW_IMPL.MAX_WITHDRAW_DELAY_TIME() == 2592000`, and `NEW_HELPER.getUniswapPriceRatioForPoolRoutes` on the TIBBIR
   route with `twapInterval` 5 returns the same as the old helper with 1800.
5. `python3 make_base_txs.py safe NEW_IMPL` → `1-schedule-safe-tx.json`; the Safe loads it in Transaction Builder.
6. After 2 hours: `2-execute-safe-tx.json`. This upgrades **every** Base V2 pool on the beacon.
7. Verify: beacon `implementation() == NEW_IMPL`, timelock `isOperationDone(opId)`, and
   `calculateCollateralRequiredToBorrowPrincipal(1e6)` on a few pools (TIBBIR, WETH, cbBTC) is sane.

Rollback: `python3 make_base_txs.py safe 0xf5d3E8aCf964d4b95ec87B2E849A5Cee3e62239a`, same two-step flow.

`make_base_txs.py`'s schedule/execute encoding and operation id reproduce the executed Polygon operation byte for byte
(tested with Polygon's params).
