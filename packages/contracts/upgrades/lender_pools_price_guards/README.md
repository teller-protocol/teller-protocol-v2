# Lender pools V2 / V3: 30-minute TWAP floor, setPriceRoute, borrow caps, price-deviation check

New implementations of `LenderCommitmentGroup_Pool_V2` and `LenderCommitmentGroup_Pool_V3`. Nothing
here has been deployed. Everything new is off by default except the TWAP floor, which only applies when
a route is set (`initialize` or `setPriceRoute`), so existing pools keep pricing exactly as they do
today until the protocol owner changes their route.

## What changed

| | V2 (`poolOracleRoutes` + `UniswapPricingHelper`) | V3 (`priceAdapter` + `priceRouteHash`) |
|---|---|---|
| TWAP floor | `MIN_TWAP_INTERVAL` = 1800 (was 3 and unused). Every hop must have `twapInterval >= 1800` in `initialize` and `setPriceRoute`, else `TwapIntervalTooShort(twapInterval, 1800)`. 1 or 2 hops, else `"PRL"`. | Same. The route bytes are decoded as the adapter's `PoolRoute[]`. |
| Replace a route | `setPriceRoute(PoolRouteConfig[] routes)` | `setPriceRoute(address priceAdapter, bytes route)`: the adapter may stay the same or change. It also registers a 60s copy of the route (`shortWindowPriceRouteHash`). |
| Event | `PriceRouteUpdated(bytes32 oldRouteHash, bytes32 newRouteHash)`, hashes = `keccak256(abi.encode(routes))` | `PriceRouteUpdated(address indexed priceAdapter, bytes32 oldRouteHash, bytes32 newRouteHash)`, hashes = the adapter's route hashes |
| Borrow cap | `setBorrowLimits(uint256 maxBorrowPerWindow, uint32 borrowWindowSeconds)`, event `BorrowLimitsSet`. A loan that would push the window's total over the cap reverts with `BorrowCapExceeded(borrowedInWindow, amount, maxBorrowPerWindow)`. 0 in either value disables it. | Same |
| Price deviation | `setMaxPriceDeviationBps(uint16 bps)`, event `MaxPriceDeviationSet`. At loan acceptance the route's price at its TWAP is compared with the same route at a 60s TWAP; more than `bps` apart reverts with `PriceDeviationTooHigh(twapPrice, shortWindowPrice, bps)`. 0 disables it. | Same, but enabling needs `shortWindowPriceRouteHash`, so a pool created before this upgrade must call `setPriceRoute` first (`"SRH"`). |
| Read state | `borrowLimits()` returns `(maxBorrowPerWindow, borrowedInWindow, borrowWindowSeconds, windowStartedAt, maxPriceDeviationBps)` | Same, plus `shortWindowPriceRouteHash()` |
| Withdraw delay | Adds `setWithdrawDelayTime(uint256)` (`< MAX_WITHDRAW_DELAY_TIME` = 30 days) and the `DEFAULT_WITHDRAW_DELAY_TIME_SECONDS` / `MAX_WITHDRAW_DELAY_TIME` getters, so this one build has both the Base V2 function (`upgrades/base_pool_v2_max_withdraw_delay_30d`) and the `setWithdrawDelayBypassForAccount` of the repo V2 source. | unchanged |

All setters are `onlyProtocolOwner`, meaning `TellerV2.owner()` (the protocol Safe). That is the role that
already governs pools at the protocol level (`setWithdrawDelayTime`, `setWithdrawDelayBypassForAccount`).
The pool's own `owner()` can't change a route: pricing is only weakened by the protocol, and the existing
pool-owner control, `setMaxPrincipalPerCollateralAmount` (V2), can only lower the price.

The 60s short window is a TWAP, not spot: `twapInterval == 0` reads `slot0()`, and PancakeSwap V3's
`slot0` returns `feeProtocol` as `uint32`. Decoded against the Uniswap interface (`uint8`), a value such as
216272100 reverts. `PriceAdapter_PancakeSpot_Test` in the guards test file shows this.

The borrow cap uses fixed windows. The first loan at or after `windowStartedAt + borrowWindowSeconds`
starts a new window, so up to 2x the cap can go out across a window boundary. Changing the cap does not
reset what has already been lent in the current window.

### Why there is a library

The V2 pool was 8 bytes under the 24,576-byte limit, and the Base V2 build in
`upgrades/base_pool_v2_max_withdraw_delay_30d` was 2 bytes under. So the new logic is in
`LenderCommitmentGroupGuards` (`contracts/LenderCommitmentForwarder/extensions/LenderCommitmentGroup/`).
It is an external library: deploy it once per chain, link it into both pool implementations, and it runs
by DELEGATECALL against the pool's own storage. The `onlyProtocolOwner` / `onlyProtocolPauser` modifier
bodies also moved into internal functions (same checks), so they are no longer copied into every function
that uses them.

Runtime size (optimizer 200 runs, forge `--sizes`):

| | solc 0.8.11 | solc 0.8.24 (paris) |
|---|---|---|
| Pool V2 before / after | 24,568 / 24,516 | 24,465 / 24,451 |
| Pool V3 before / after | 23,240 / 23,321 | 23,179 / 23,260 |
| LenderCommitmentGroupGuards | 4,700 | |

The library is stateless and has no owner. Hardhat links it with
`getContractFactory('LenderCommitmentGroup_Pool_V2', { libraries: { LenderCommitmentGroupGuards: addr } })`.
The beacon deploy scripts for new chains do this, using `deploy/lender_commitment_forwarder/extensions/lender_groups_guards/`.
The beacon upgrade's `unsafeAllow` must include `external-library-linking`, which the existing upgrade scripts already have.

## Storage layout

`forge inspect <Pool> storageLayout`, before and after, is in `storage-layout/`. Every existing slot is
unchanged and the new state is appended after the last existing variable:

- V2: `borrowLimits` (struct, 2 slots) at slot 272, after `withdrawDelayBypassForAccount` (271).
  Compared with the Base V2 build (`*.base-live.txt`, last variable `liquidationAuctionPaused` at 270),
  the new build appends `withdrawDelayBypassForAccount` (271) and `borrowLimits` (272).
- V3: `shortWindowPriceRouteHash` at 272, `borrowLimits` at 273, after `liquidationAuctionPaused` (271).

The pools have no `__gap` of their own. The only gap is the `uint256[50]` in
`LenderCommitmentGroupSharesIntegrated`, a base contract laid out before the pool's variables. It is left
alone, because using it would shift nothing, but would take slots that belong to that base contract.

## Upgrade order (per chain)

1. **Deploy the library** `LenderCommitmentGroupGuards` (any EOA).
2. **Deploy the new implementation(s)** linked to it, with the same constructor args as the live
   implementation of each beacon. Lock each one as the Base V2 upgrade did (`initialize` + `transferOwnership`
   from the deployer). V2's `initialize` now needs a route of at least 1800s.
3. **Upgrade the beacon through the existing path.** The beacon is owned by the protocol TimelockController:
   the protocol Safe schedules `upgradeTo(NEW_IMPL)` and executes it after the delay, as in
   `upgrades/base_pool_v2_max_withdraw_delay_30d/README.md`. This upgrades every pool on that beacon at once.
   Behaviour does not change: caps and deviation are 0, and existing routes are not re-checked.
4. **Grow each venue pool's observation buffer** that a new route will read:
   `yarn hh grow-oracle-cardinality --network <chain> --pool <venue> --target <slots>`.
   A V3-style pool writes at most one observation per block, so 1800s needs up to 1800 / block time slots
   (900 on Base, 150 on mainnet). Then **wait at least 30 minutes** and check with `--probe` that 1800s and 60s answer.
   If you set a route the venue can't serve yet, `observe` reverts ("OLD") and so does every borrow from that pool.
5. **Set the routes**: write the Safe batch, then import it in the protocol Safe:
   ```
   yarn hh pool-price-route-safe-batch --network <chain> --input <routes.json>
   ```
   The task sends nothing. It reads the chain to check that each pool is on the new implementation and that
   every venue answers `observe([t + 1, 1])` at the route's TWAP and at 60s. If anything fails, it writes no
   file. The input format is in the task's header, and `example-routes.json` is a template.
6. **Optionally set limits.** Add `borrowLimits` / `maxPriceDeviationBps` per pool in the same input file.
   They go in the same batch, after the routes, because a V3 pool's deviation check needs the short-window
   route that `setPriceRoute` registers.

## Caveats

- **Adapters other than Uniswap V3 / Algebra.** The floor is in seconds, which is what
  `PriceAdapterUniswapV3`, `PriceAdapterAlgebra` and `UniswapPricingHelper` (V2) use.
  - `PriceAdapterAerodrome` reads `twapInterval` as a number of observations (30 min each), so 1800 means
    1800 observations, about 37 days, and its 60s copy means 60 observations.
  - `PriceAdapterUniswapV2` ignores `twapInterval`: it is always spot.
  - `PriceAdapterUniswapV4` reverts for anything but 0.

  So a V3 pool can no longer be created or re-routed on those adapters with a meaningful route.
  Pools already on them keep their current route.
- `UniswapPricingHelper` and the adapters divide the tick sum by `twapInterval` and round toward zero. At
  1800s that is still at most one tick (1 bp).
- The deviation check compares two TWAPs of the same venue. It catches a move inside the last 30 minutes,
  but not a price held for longer than the window.
