"""Write Safe Transaction Builder files that raise Uniswap V3 observation slots.

Pools come from the sentinel's TWAP readiness check (Railway logs, 2026-12-21
11:24 UTC): TWAP-not-ready and TWAP-fragile lines. Nothing here sends anything.
"""
import json, os, sys, time

OUT = sys.argv[1]
SELECTOR = '0x32148f67'  # increaseObservationCardinalityNext(uint16)
DEFAULT = 100
GAS_PER_SLOT = 22_300     # one cold SSTORE per new slot, plus loop overhead
MAX_BATCH_GAS = 12_000_000  # stay well under the 16,777,216 per-transaction cap
# HyperEVM's small blocks hold ~2M gas: fewer slots, one call per transaction.
CHAIN_DEFAULT = {'hyperevm': 50}
CHAIN_MAX_GAS = {'hyperevm': 1_800_000}

# chain name -> (chainId, protocol Safe from hardhat.config.ts, [(pool, current slots, target)])
POOLS = {
    'mainnet': (1, '0x9E3bfee4C6b4D28b5113E4786A1D9812eB3D2Db6', [
        ('0x1e1dfff79d95725aaafd6b47af4fbc28d859ce28', 1, None),  # fails now
        ('0xfe45750a137d769dd3d633694925927bdb5ef899', 1, None),
        ('0x6ff220053145bf8717ff49b502e3ca823cdc5422', 1, None),
        ('0x6b12d00dbdfc765d57aba9e6e37560ce2ba3d829', 1, None),
        ('0xb18185a673165da566886533ccd9691c0aebbcdf', 1, None),
        ('0xa7fd774e0ad54a6d2ceafb4103615f473e589cc6', 1, None),
        ('0x764510ab1d39cf300e7abe8f5b8977d18f290628', 10, None),
        ('0x86bc870520acf4e9c255270d7f51c814ad184960', 1, None),
        ('0xa27151ed0b89b282867b2661a1a4bb717426af80', 1, None),
        ('0xdad8bccfc4b5fd68e26da0ac34cee693f2b442b9', 1, None),
        ('0xb5d957d6e4129c739a0b87ffb7ff33c7cea8816f', 1, None),
        ('0xcfe41687742cf4926ed857410fea9d799a85d85f', 1, None),
        ('0xdfce55c1cc365d3cb2fb475a4762d34ef0bf6c0d', 1, None),
        ('0x7b42bea4583e845dbb31f63b392455e5922917a6', 1, None),
        ('0xc7bbec68d12a0d1830360f8ec58fa599ba1b0e9b', 51, 150),  # busy: 51 slots cover ~33 min
        ('0xb7dd85fe94686a9b5ca04fbc49e0ccc2746d50a2', 1, None),
        ('0xe780df05ed3d1d29b35edaf9c8f3131e9f4c799e', 1, None),
        ('0xcdfc3d54c8452b12285abb8c102df09ce83b8334', 1, None),
        ('0x8bb9cd887dd51c5aa8d7da9e244c94bec035e47c', 1, None),
        ('0x4e665157291dbcb25152ebb01061e4012f58add2', 1, None),
        ('0x4e0f19d310c31be732bae1a53b465087fdbdeab8', 1, None),
        ('0xe9f1e2ef814f5686c30ce6fb7103d0f780836c67', 1, None),
        ('0x5c95d4b1c3321cf898d25949f41d50be2db5bc1d', 1, None),
        ('0x9c0df79f119be0fc4107c6c49d8ca45e587b1a1b', 1, None),
        ('0x05391bd57d8c6fb30d9c39f6618f2207893922dc', 1, None),
        ('0xf7fd0860922bd3352e2dbaf725a182b74bf7a2e1', 1, None),
        ('0x7c5ef83d49652fde2929878a1c20f4e672444ccd', 1, None),
        ('0x13dab34047ec793d4628bd4c5c0ea47e6d433841', 1, None),
        ('0x31c0ba10e4e12be6cdceb612e5e829d977532bfc', 1, None),
    ]),
    'base': (8453, '0x2f74c448CF6d613bEE183fE35dB0c9AC5084F66A', [
        ('0x1c9fcd793f44bd69d6c941b2ea53af502338b20a', 1, None),
        ('0xc2a6057b770bbc98ac73c01ac1d44fd5a0bc1346', 1, None),
        ('0x04aea384f36f98097a8ab59dbea17e34583c637f', 1, None),
        ('0x875ad54731876c195bbd8535bc0ed3074befadde', 1, None),
        ('0x227da4f037ab0ea141fcfd37bea1aa6f488cabf1', 1, None),
        ('0x9ff99d31e1599abf51710a88f1ec6eab22aa816e', 1, None),
        ('0xd31d3bfd88205f8d396fd371e7059c5e07c7de99', 1, None),
        ('0xcd6f94f93ac64f29bc218673832e324128f16536', 1, None),
        ('0x568ff4b2fda706e814ec04da50310fac17d97bff', 1, None),
        ('0x3873cbed67b31ba3edc2a0241b2bb458ff811f7e', 1, None),
        ('0xb3c9df9625297c99b60858c6dc3a2263078b4dc9', 1, None),
        ('0xe648aec0c77b59a8711818c922ea41b67bb02909', 1, None),
        ('0x6edd93b0aa2c91d8803e96ea7856cb399b1a2c8a', 1, None),
        ('0xf51572e21799040dd467c79a85f225998d32103b', 1, None),
        ('0xe6c60c41e82b828489a24f2471b02158fa8d27bb', 1, None),
    ]),
    'arbitrum': (42161, '0xD9149bfBfB29cC175041937eF8161600b464051B', [
        ('0x285b461b3d233ab24c665e9fbaf5b96352e3ed07', 1, None),
        ('0x11a5e3e63988878ee027711fdffb5c3e4022d5b1', 1, None),
        ('0x309d446193dbf22f7c491ea2fc8c56cb2d1fb1a5', 1, None),
    ]),
    'katana': (747474, '0x7b0f8d1cff60cd479b5f4a69815ab90073f5e363', [
        ('0xa9d2dcc7581dd96c4851afb04463ddb65a4b0d87', 1, None),
        ('0x58243ffd2cac1cd8c9559c97f4d792009d188d8c', 1, None),
        ('0xdd2435231198309357e5b3658a59ba9649a4a55e', 1, None),
        ('0x108def469e3cebba02da8534c0f1ca1d5c00ad74', 1, None),
        ('0xa99ff98d7529a82062a88108baf36fcfcc702075', 1, None),
        ('0xb060cbd3f638e6901aef332a5698addd2478c2bc', 1, None),
    ]),
    'bsc': (56, '0x058057c8A9Eb3B93d9F3638d047C98034F45f95E', [
        ('0xc84c8a7a25ceb962403775fa5a8c38fbce0d4162', 1, None),  # fails now
        ('0x3ad6b9eb016830abbefaa495b6a5d0e296f484cf', 1, None),
        ('0x499a1843b4f48973b685b53f0681d5df152cfae6', 1, None),
        ('0x3a75a626323dad8a5929ae855f8beb4399685cce', 1, None),
    ]),
    'hyperevm': (999, '0x004573E17574634A48CA808CF1df75f01e906E43', [
        ('0xc8257742c0fb75ef6a6b7f31cbb10a3c313d9df0', 1, None),  # fails now
        ('0x57a39276da55040800eff10e4bcaaa0dafbb9a06', 1, None),
        ('0x6a76bd79bd97ffe55eb87c701f9ae8a1e3d7254e', 1, None),
        ('0xfbae5c7c1edaee089e2c3867f6dfb9cecff0f0a3', 1, None),
    ]),
    'polygon': (137, '0xFea0FB908E31567CaB641865212cF76BE824D848', [
        ('0xd8bd45afc16c2b483826c26ca47e2439880c6beb', 1, None),
    ]),
    'xdc': (50, '0x55c12dF12e8D1094f387D77F445a8F1bE61C17BE', [
        ('0x29f804974da123e8e48acb107be76b9f2ce1b408', 1, None),  # fails now
    ]),
}


def calldata(n: int) -> str:
    return SELECTOR + format(n, '064x')


os.makedirs(OUT, exist_ok=True)
summary = []
total_pools = 0
for chain, (chain_id, safe, pools) in POOLS.items():
    assert len({p for p, _, _ in pools}) == len(pools), f'duplicate pool on {chain}'
    for p, _, _ in pools:
        assert p.startswith('0x') and len(p) == 42 and int(p, 16) >= 0, p
    batches, cur, cur_gas = [], [], 0
    for pool, slots, target in pools:
        target = target or CHAIN_DEFAULT.get(chain, DEFAULT)
        gas = (target - slots) * GAS_PER_SLOT + 30_000
        if cur and cur_gas + gas > CHAIN_MAX_GAS.get(chain, MAX_BATCH_GAS):
            batches.append(cur)
            cur, cur_gas = [], 0
        cur.append((pool, slots, target, gas))
        cur_gas += gas
    if cur:
        batches.append(cur)
    for i, batch in enumerate(batches, 1):
        name = f'{chain}-observation-slots-{i}-of-{len(batches)}'
        doc = {
            'version': '1.0',
            'chainId': str(chain_id),
            'createdAt': int(time.time() * 1000),
            'meta': {
                'name': name,
                'description': 'Raise Uniswap V3 observation slots so these pools can answer a 30-minute TWAP. '
                               'increaseObservationCardinalityNext only adds storage slots; it changes no price or balance, '
                               'and anyone may call it.',
                'txBuilderVersion': '1.16.5',
                'createdFromSafeAddress': safe,
            },
            'transactions': [
                {
                    'to': pool,
                    'value': '0',
                    'data': calldata(target),
                    'contractMethod': {
                        'inputs': [{'internalType': 'uint16', 'name': 'observationCardinalityNext', 'type': 'uint16'}],
                        'name': 'increaseObservationCardinalityNext',
                        'payable': False,
                    },
                    'contractInputsValues': {'observationCardinalityNext': str(target)},
                }
                for pool, _, target, _ in batch
            ],
        }
        with open(os.path.join(OUT, f'{name}.json'), 'w') as f:
            json.dump(doc, f, indent=2)
        gas = sum(g for *_, g in batch)
        summary.append((chain, name, len(batch), gas))
    total_pools += len(pools)

with open(os.path.join(OUT, 'calls.csv'), 'w') as f:
    f.write('chain,chain_id,pool,current_slots,new_slots,calldata\n')
    for chain, (chain_id, _, pools) in POOLS.items():
        for pool, slots, target in pools:
            t = target or CHAIN_DEFAULT.get(chain, DEFAULT)
            f.write(f'{chain},{chain_id},{pool},{slots},{t},{calldata(t)}\n')

for row in summary:
    print('%-9s %-40s %2d calls  ~%5.1fM gas' % (row[0], row[1], row[2], row[3] / 1e6))
print('pools:', total_pools)
