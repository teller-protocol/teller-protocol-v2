# Polygon: 30-minute TWAP floor via the pricing-helper proxy

On Polygon the V2 pools (beacon `0x001964E7bAa7b67D4C47E097eaAFD87Dd4Cf3DD8`, live implementation
`0x0a3ac93a701fd26087d3912f002217f1817c9879`) read every price through `UNISWAP_PRICING_HELPER`
= `0x0bed9738bd30790ea90ca16d62c0440313df78fd`, which is a TransparentUpgradeableProxy. So no pool or
beacon change is needed: only the helper proxy's implementation is swapped.

| Role | Address |
|---|---|
| Helper proxy | `0x0bed9738bd30790ea90ca16d62c0440313df78fd` |
| Old helper implementation | `0xb37da61a66b241b44f2f6fe99167b7ada79d1c8d` |
| New helper implementation (deployed, tx `0xc6964ee0…3514`) | `0x9796f3d1e7c71d0db60f51634fa38eef75a4a020` |
| ProxyAdmin (owner = timelock) | `0x663ce382c4d169cea8b1eff7adaa973560054937` |
| TimelockController (min delay 7200 s) | `0x6eb9b34913bd96ca2695519ed0f8b8752d43fd2b` |
| Proposer / executor Safe (2 of 6) | `0xfea0fb908e31567cab641865212cf76be824d848` |

## The code

`rebuild_helper.js` compiles the helper from the sources verified on Polygonscan for `0xb37d…`
(repo commits `a14a6a76` for the helper and `ILenderCommitmentGroup_V2`, `05c30335` for `FullMath`)
with solc 0.8.11, optimizer 200. The unpatched build reproduces the live creation code exactly apart
from the metadata tail. The patched build adds one line at the top of `getSqrtTwapX96`, the helper's
only price read:

```solidity
if (twapInterval < 1800) twapInterval = 1800; // 30-minute TWAP floor; spot (0) and short windows are no longer used
```

Deployed runtime keccak `0x66d9eee3760b9a915db0c5e1c909d54d54c6943e919b8b1e0d551da9d8e594d8` matches the
local patched build. Storage: the helper has no state variables, so the layout cannot change.

## Steps

1. Done: deploy new implementation `0x9796…a020` (CreateX `deployCreate`).
2. Safe: load `1-schedule-safe-tx.json` in Transaction Builder → `TimelockController.schedule(ProxyAdmin,
   0, upgrade(helperProxy, newImpl), 0x0, salt, 7200)`. Simulated from the Safe: succeeds.
3. After 2 hours: Safe loads `2-execute-safe-tx.json` → `TimelockController.execute(...)`.
   Operation id `0xd8b7faed1b98ed4d6273ed653a3cd8964aa0473f72e767e0dba4f4d02ed733d6` (confirmed with
   `hashOperation`). The inner `upgrade` simulated from the timelock: succeeds.

Rollback: the same two-step timelock flow with `upgrade(helperProxy, 0xb37da61a66b241b44f2f6fe99167b7ada79d1c8d)`.

## Executed and verified (22 Dec 2026)

- Helper proxy implementation slot = `0x9796f3d1e7c71d0db60f51634fa38eef75a4a020`; timelock `isOperationDone(0xd8b7…33d6)` = true.
- Floor live: `getUniswapPriceRatioForPoolRoutes` on route `0xa4d8…28d9` returns the same value for `twapInterval` 5 and 1800 (1474889760).
- Both pools still price: `calculateCollateralRequiredToBorrowPrincipal` = 0.001357 WETH per 1 USDC on `0xe25c…ecda`
  (200% at ETH ≈ $1,475) and 4,424.67 USDC per 1 WETH on `0x9fc3…8da3` (300%).

### No breaking changes

- **Bytecode**: old (`0xb37d…`, rebuilt from verified source) vs new creation code differ by one inserted block of
  12 instructions, `PUSH2 0x0708 DUP3 PUSH4 0xffffffff AND LT ISZERO PUSH2 … JUMPI PUSH2 0x0708 SWAP2 POP JUMPDEST`
  (= `if (twapInterval < 1800) twapInterval = 1800`), plus the metadata tail. Nothing else moved.
- **ABI**: same three functions, same selectors (`getUniswapPriceRatioForPool`, `getUniswapPriceRatioForPoolRoutes`,
  `getPrincipalForCollateralForPoolRoutes`). No PUSH4 constant was added or removed.
- **Storage / init**: the helper has no state variables and no initializer; ProxyAdmin and its owner are unchanged.
- **Callers**: the pools use the helper only to size new borrows. Repayment, withdrawal and liquidation
  (`liquidateDefaultedLoanWithIncentive`) do not read the oracle, so they cannot be blocked by it.
- **Behaviour change, by design**: routes with `twapInterval` < 1800 now get a 30-minute TWAP. A route pool whose
  observation buffer is shorter than 30 minutes makes new borrows revert with `OLD` (fail-closed). Route `0xa4d8…28d9`
  has 1000 slots (about 33 minutes at full 2-second block usage); it is being raised to 2000 in two
  `increaseObservationCardinalityNext` transactions (1500, then 2000) for margin.
