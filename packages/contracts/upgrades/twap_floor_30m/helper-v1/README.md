# Patched UniswapPricingHelper for every chain except Polygon, Robinhood, XDC and Arc

One build, deployable as is on each chain below (no constructor args).

| Chain | Live helper (not a proxy) | Same code? |
|---|---|---|
| Ethereum | `0x6B38aD36f17dd55bE44217d184DB8A01536aa104` | yes |
| Base | `0xAd0fD5947877382E493e17Fb37303D94c4A1deEF` | yes |
| Arbitrum | `0x223C55E957Ce9B30982AF2353199cB48e7b204CA` | yes |
| Optimism | `0x8794503627477dD89F028571e86fc515F642A480` | yes |
| ApeChain, BSC | `0x8AAdB10450dc7E9814AB77bdAD8A96f006AEBff0` | yes |
| HyperEVM | `0x3D495036Dfeb1bBfCCabAC74e90e01cDD5C8E578` | yes |
| Katana | `0x26E2BD4F67136a7929DFE82BD6392633eb5610C2` | yes |
| Robinhood, XDC | `0xD901…dCA3`, `0xf6E9…c4A3` | **no**: a different helper version (3,989 bytes), needs its own build |

"Same code" = the `deployedBytecode` in `deployments/<chain>/UniswapPricingHelper.json` is identical apart from
the metadata tail (all 4,033 bytes). On-chain the Ethereum and Base helpers have empty EIP-1967 slots: they are
plain contracts, so unlike Polygon the floor cannot be swapped in behind a proxy. Each chain needs:

1. deploy this helper;
2. deploy a new pool implementation whose constructor arg `_uniswapPricingHelper` is the new helper (all other
   args and code copied from that chain's **live** beacon implementation);
3. TimelockController `schedule` → `execute` of `beacon.upgradeTo(newImpl)`.

Base is prepared end to end in `../base/`.

## The code

`rebuild_helper.js` compiles `contracts/price_oracles/UniswapPricingHelper.sol` from the recorded deployment input
`deployments/arbitrum/solcInputs/de4391f0….json` (solc 0.8.11, optimizer 200, london), checks the unpatched runtime
equals the recorded deployed bytecode (it does), then adds one line at the top of `getSqrtTwapX96`:

```solidity
if (twapInterval < 1800) twapInterval = 1800; // 30-minute TWAP floor; spot (0) and short windows are no longer used
```

Opcode diff, old → new runtime: a single inserted block of 12 instructions,
`PUSH2 0x0708 DUP3 PUSH4 0xffffffff AND LT ISZERO PUSH2 … JUMPI PUSH2 0x0708 SWAP2 POP JUMPDEST`, i.e. exactly that
`if`. Function selectors are identical (`getUniswapPriceRatioForPool`, `getUniswapPriceRatioForPoolRoutes`). No
storage. Patched runtime keccak `0xdf52e2e04fe0144421736ffe1c78f39b513dd3da96414a623ae729b6fda97421`.

This version has no `getPrincipalForCollateralForPoolRoutes` (Polygon's newer helper does); on these chains the
`maxPrincipalPerCollateralAmount` cap is applied inside the pool, which is unchanged.

```bash
SOLC_0_8_11=/path/to/solc-0.8.11-wrapper node rebuild_helper.js   # writes build-out-*.hex next to this file
```

## Files

- `UniswapPricingHelper-floor-initcode.txt`: creation code. Send as a contract creation (or CreateX `deployCreate`).
- `standard-json-input.json`: for explorer verification ("Standard-Json-Input", v0.8.11+commit.d7f03943).
- `abi.json`.

## Before turning the floor on for a chain

Every route pool must hold 30 minutes of observations or borrowing from pools that use it reverts with `OLD`
(fail-closed, not unsafe). See `../observation-slots/`. Also check pools the batches skipped because they already had
some slots, e.g. Base TIBBIR route `0xb08a32fb…9908` has 600, which can be under 30 min on 2-second blocks.
