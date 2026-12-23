# Remaining chains: who owns what, and which are worth upgrading (read on-chain 23 Dec 2026)

Every beacon is owned by a TimelockController (3-minute delay); each timelock has exactly one proposer,
a 2-of-n Safe (role checked with `hasRole(PROPOSER_ROLE, safe)` = true).

| Chain | Beacon | Timelock | Proposer Safe (2 of n) | Pools | Money in pools (totalAssets) | Weakest route | Upgrade? |
|---|---|---|---|---|---|---|---|
| Katana | 0x8aad…bff0 | 0xfa87…c2b5 | 0x7b0f8d1cff60cd479b5f4a69815ab90073f5e363 (6 owners) | 26 | POL pool 0x7a1f…84bb: 138,972 POL ≈ $11.2k (55.6k POL ≈ $4.5k idle); KITSU pool ≈ $8; rest ≤ $23 | 5 s | **yes** |
| Robinhood | 0xcb40…0b40 | 0x81b0…4106 | 0x654dc22cc48ca029a0ead3bf66e73bf2db71ea28 (5 owners) | 39 | USDG pool 0x09aa…273c: 7,999 USDG (4,103 idle), route 5 s; USDG 0x82db…ca64: 524 (already 1800 s) | 5 s | **yes**, needs own helper build (0.8.24 helper, different pool code) |
| BSC | 0x645b…7cd6 | 0xbf4e…d534 | 0x058057c8a9eb3b93d9f3638d047c98034f45f95e (5 owners) | 32 | USDT pool 0xfb79…f9f4: 1,002 USDT (802 idle); rest ≤ $3 | 5 s | optional (~$800 at risk) |
| HyperEVM | 0x0efd…61aa | 0xbf4e…d534 | 0x004573e17574634a48ca808cf1df75f01e906e43 (6 owners) | 19 | APE 1,000 (400 idle), USD₮0 110, USDC 102 (300 s) | 5 s | no (≈ $400 total) |
| XDC | 0x3d49…c578 | 0xfa87…c2b5 | 0x55c12df12e8d1094f387d77f445a8f1be61c17be (6 owners) | 3 | 420 WXDC, 32 USDC | 5 s | no |
| Optimism | 0xb080…9226 | 0x6b1e…f1d8 | 0xe50a07b402adc5a22e03e58148dec4a18f018b1e (6 owners) | 1 | 7.72 USDC | — | no |
| Arc | 0x81c7…2bca | 0x10b5…ae5c | 0x654dc22cc48ca029a0ead3bf66e73bf2db71ea28 | 3 | 316 ARGUS ≈ $0.76, 2.9 USDC; routes 1800 s | 1800 s | no |
| ApeChain | 0x645b…7cd6 | 0x6b1e…f1d8 | not readable (Etherscan does not index ApeChain) | ? | ? | ? | check on apescan |

Safes 0x654d… (Robinhood, Arc) and every Safe above include the team signer 0xDECE128D…6D7b.

Katana: helper deployed through CreateX (step 1), then `python3 chains/make_upgrade_txs.py katana pool-deploy <HELPER>`,
initialize + transferOwnership to 0x7b0f…e363 as on Ethereum, then `... katana safe <IMPL>` for the schedule/execute batches.

## Done 23 Dec 2026: Katana, BSC, Robinhood

Executed via each chain's Safe -> timelock (180 s). Checked on-chain after execution:
beacon.implementation() = new impl, isOperationDone = true, live pool UNISWAP_PRICING_HELPER = new helper,
and pool reads that go through the helper return without reverting.

| Chain | Beacon | New impl | Helper | Rollback impl |
|---|---|---|---|---|
| Katana | 0x8aadb10450dc7e9814ab77bdad8a96f006aebff0 | 0x1f743ee1dd846d4a7bdeca45201e4461cb8e2d02 | 0xdbf2e66a57fdaceaa3cd3e6ae90d1d39255f3668 | 0x7848585b707f54ccf7044f8c82cf53f43100dc83 |
| BSC | 0x645b73af74d14b488ec296a5c0d00270ddd17cd6 | 0x7ec1bb15c90c7203bf94b2b761b82c8485ff5495 | 0xb086f7b20688f0317bdfdcf8bbb720ab5cd6edf5 | 0xf6e926d7282ba2dc1bd580da36420d2067bec4a3 |
| Robinhood | 0xcb40254df172a0a76160d69efddda9059fe40b40 | 0xa7059e1738ef9f5c8869e94614e862c5fcc44772 | 0xe0ed9029c6f4ee3f08d03b60ad470d5aba05eec8 | 0x629f52b55c21458e5ecad8da9f359a997a2c3992 |

Rollback: `python3 chains/make_upgrade_txs.py <chain> safe <rollback impl>`.
Skipped (too little liquidity): HyperEVM, XDC, Optimism, Arc. ApeChain not read.
