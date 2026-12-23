#!/usr/bin/env python3
"""Every chain except Polygon (done) and Base (../base/): build the 30-minute TWAP floor upgrade.

  python3 make_upgrade_txs.py <chain> pool-deploy <NEW_HELPER> [--rpc URL] [--creation-tx HASH]
      -> <chain>/pool-impl-deploy-data.txt
         The live pool implementation's own creation code and constructor args, with ONLY the
         4th constructor arg (_uniswapPricingHelper) replaced by NEW_HELPER.
         ethereum / arbitrum / optimism / katana: code comes from pool-v2-code-3dc10eaf.hex (offline).
         bsc / hyperevm / apechain: code is read from the live implementation's creation tx over --rpc.
         Either way the code hash and the old constructor args are checked before anything is written.

  python3 make_upgrade_txs.py <chain> safe <NEW_IMPL> [--safe 0xPROPOSER]
      -> <chain>/1-schedule-safe-tx.json, <chain>/2-execute-safe-tx.json, <chain>/params.json
         TimelockController.schedule / execute of beacon.upgradeTo(NEW_IMPL).
         Rollback = the same command with the chain's OLD_IMPL.

The helper creation code is identical on every one of these chains: ../helper-v1/UniswapPricingHelper-floor-initcode.txt
(no constructor args). Needs pycryptodome.
"""
import hashlib, json, os, sys, urllib.request
from Crypto.Hash import keccak

HERE = os.path.dirname(os.path.abspath(__file__))

# Read on-chain 22 Dec 2026 (beacon.implementation(), beacon.owner(), timelock.getMinDelay(),
# implementation creation tx via Etherscan). code = sha256 prefix of the creation code without args.
CHAINS = {
    'ethereum': dict(id=1, beacon='0x4b07570d370347490a19e34b9add32af0afe497c',
                     timelock='0xe6774daaedf6e95b222cd3de09456ec0a46672c4', delay=180,
                     safe='0x9e3bfee4c6b4d28b5113e4786a1d9812eb3d2db6',   # PROPOSER_ROLE confirmed, 3 signers
                     old_impl='0x477e59a0cb9027e92e8c1e9b9140fa4f89092eca',
                     tx='0xa8dc5976843185c74eae3fee8bf6562dec6ee6ae28ade143087c0b3b1ddcae51', code='3dc10eaf9805af75',
                     args=['00182fdb0b880ee24d428e3cc39383717677c37e', '80314d77e86d70a67126da86ec823f5fc018c010',
                           '1f98431c8ad98523631ae4a59f267346ea31f984', '6b38ad36f17dd55be44217d184db8a01536aa104']),
    'arbitrum': dict(id=42161, beacon='0xcdc318ed513c7ccd908601ec400f4ccc23519a2d',
                     timelock='0x6bbf498c429c51d05bca3fc67d2c720b15fc73b8', delay=7200,
                     safe='0xd9149bfbfb29cc175041937ef8161600b464051b',   # PROPOSER_ROLE confirmed, 2 signers
                     old_impl='0xb9636c8b00a838b8b30502a2dd3bf18aa473ae0c',
                     tx='0x421bc2e9586b539842fa8a3f4c216bc2d66882ed83414c431656f87c8427b380', code='3dc10eaf9805af75',
                     args=['5cfd3aed08a444be32839bd911ebecd688861164', '0848e884b2dbb63727aa3216b921c279f6dc9a91',
                           '1f98431c8ad98523631ae4a59f267346ea31f984', '223c55e957ce9b30982af2353199cb48e7b204ca']),
    'optimism': dict(id=10, beacon='0xb0809780baa3157345aeeb529ae88c81c51b9226',
                     timelock='0x6b1ec259a35005b7562c92f42c490f39131ff1d8', delay=180, safe='0xe50a07b402adc5a22e03e58148dec4a18f018b1e',  # PROPOSER_ROLE confirmed 23 Dec, 2-of-n Safe
                    
                     old_impl='0x6a35d5cc0e89a3bed41d01e40b777d185efc721c',
                     tx='0x49f5d68a3f40791503df60d1ed23582392b4138dc50f4029ddd3fa9755b05977', code='3dc10eaf9805af75',
                     args=['7c9cdf020e476704702a5c82e52c7539d26b0a94', 'e9d02c0e0449a396a09a42fe03ff06300c972db5',
                           '1f98431c8ad98523631ae4a59f267346ea31f984', '8794503627477dd89f028571e86fc515f642a480']),
    'katana':   dict(id=747474, beacon='0x8aadb10450dc7e9814ab77bdad8a96f006aebff0',
                     timelock='0xfa87381128aaf95fb637bba0b760ba2f9970c2b5', delay=180, safe='0x7b0f8d1cff60cd479b5f4a69815ab90073f5e363',  # PROPOSER_ROLE confirmed 23 Dec, 2-of-n Safe
                    
                     old_impl='0x7848585b707f54ccf7044f8c82cf53f43100dc83',
                     tx='0xfc74b332f829b3fa2ce2713add8c983416b2e5a8d6397a8a3a43c82baef4014f', code='3dc10eaf9805af75',
                     args=['f7b14778035feaf44540a0bc1d4ed859bcb28229', '9fa5a22a3c0b8030147d363f68a763deb9f00acb',
                           '203e8740894c8955cb8950759876d7e7e45e04c1', '26e2bd4f67136a7929dfe82bd6392633eb5610c2']),
    'bsc':      dict(id=56, beacon='0x645b73af74d14b488ec296a5c0d00270ddd17cd6',
                     timelock='0xbf4e3fea276057d0b26f52141557c835a7e2d534', delay=180, safe='0x058057c8a9eb3b93d9f3638d047c98034f45f95e',  # PROPOSER_ROLE confirmed 23 Dec, 2-of-n Safe
                    
                     old_impl='0xf6e926d7282ba2dc1bd580da36420d2067bec4a3',
                     tx='0x9c1c9e2bcdd2470d86a58b4ad92885017f5ba4d5ce80232bcaad85d606d386c6', code='ebac0e039c5b304b',
                     args=['90d08f8df66dfde93801783ff7a36876453dae75', 'b7695470e9c8d6e84f4786c240960b7822106b63',
                           '0bfbcf9fa4f9c56b0f40a671ad40e0805a091865', '8aadb10450dc7e9814ab77bdad8a96f006aebff0']),
    'robinhood': dict(id=4663, beacon='0xcb40254df172a0a76160d69efddda9059fe40b40',
                     timelock='0x81b014d0318361d646f7930d27c174d104724106', delay=180, safe='0x654dc22cc48ca029a0ead3bf66e73bf2db71ea28',  # getMinDelay 180 read 23 Dec
                     old_impl='0x629f52b55c21458e5ecad8da9f359a997a2c3992',
                     tx=None, code='38e0cc27c53889ac',  # 0.8.24 build; pool-deploy data made by hand, see robinhood/README.md
                     args=['8ca0de7d034ca7eec2f014985e7afbbd9b541fc9', 'c0adf3fed5ab7318be5eb3ef1d553b0f80d2c98f',
                           '1f7d7550b1b028f7571e69a784071f0205fd2efa', 'd90151ce4603fa18624451ba3b2b0d7d75c5dca3']),
    'hyperevm': dict(id=999, beacon='0x0efd3e33ba2ede028e50a3e7f81e084996d161aa',
                     timelock='0xbf4e3fea276057d0b26f52141557c835a7e2d534', delay=180, safe='0x004573e17574634a48ca808cf1df75f01e906e43',  # PROPOSER_ROLE confirmed 23 Dec, 2-of-n Safe
                    
                     old_impl='0x437b82f48cd7e60742c87f4df45ecf13b6ca935c',
                     tx='0x9c3cc345ce97c66afd2848b16cca55f4c17010e42873122c4d2b83e27403b188', code='8b6505293cd27bc8',
                     args=['90d08f8df66dfde93801783ff7a36876453dae75', '48ee9c344d5c6d202f4b3225a694957a3412008d',
                           'ff7b3e8c00e57ea31477c32a5b52a58eea47b072', '3d495036dfeb1bbfccabac74e90e01cdd5c8e578']),
    # ApeChain could not be read through Etherscan: implementation, creation tx and code hash are
    # unchecked. Pass --creation-tx (from apescan) and --rpc; the script then checks only the old helper arg.
    'apechain': dict(id=33139, beacon='0x645b73af74d14b488ec296a5c0d00270ddd17cd6',
                     timelock='0x6b1ec259a35005b7562c92f42c490f39131ff1d8', delay=None, safe=None,
                     old_impl=None, tx=None, code=None, args=None),
}


def k(b):
    return keccak.new(digest_bits=256, data=b).digest()


def word(x):
    if isinstance(x, int):
        return x.to_bytes(32, 'big')
    return bytes.fromhex(x.lower().replace('0x', '').rjust(64, '0'))


def addr(a):
    a = a.lower()
    assert a.startswith('0x') and len(a) == 42, a
    return a


def opt(name):
    return sys.argv[sys.argv.index(name) + 1] if name in sys.argv else None


def rpc_tx_input(rpc, txh):
    req = urllib.request.Request(rpc, data=json.dumps({'jsonrpc': '2.0', 'id': 1, 'method': 'eth_getTransactionByHash',
                                                      'params': [txh]}).encode(), headers={'content-type': 'application/json'})
    tx = json.load(urllib.request.urlopen(req, timeout=30))['result']
    assert tx and tx['to'] is None, 'not a plain contract-creation tx'
    return tx['input'][2:].lower()


def pool_deploy(name, c, helper):
    helper = addr(helper)
    txh = opt('--creation-tx') or c['tx']
    if c['code'] == '3dc10eaf9805af75' and not opt('--rpc'):
        code = open(os.path.join(HERE, 'pool-v2-code-3dc10eaf.hex')).read().strip().lower()
        old_args = ''.join(a.rjust(64, '0') for a in c['args'])
    else:
        assert opt('--rpc') and txh, f'{name}: pass --rpc URL' + ('' if txh else ' and --creation-tx HASH')
        data = rpc_tx_input(opt('--rpc'), txh)
        code, old_args = data[:-256], data[-256:]
    got = hashlib.sha256(bytes.fromhex(code)).hexdigest()
    words = [old_args[i:i + 64] for i in range(0, 256, 64)]
    if c['code']:
        assert got.startswith(c['code']), f'code hash {got[:16]} != expected {c["code"]}'
        assert [w[24:] for w in words] == c['args'], 'constructor args differ from the live implementation'
    else:
        print('WARNING: no recorded code hash for', name, '- got', got[:16], 'args', [w[24:] for w in words])
    words[3] = helper[2:].rjust(64, '0')
    out = os.path.join(HERE, name)
    os.makedirs(out, exist_ok=True)
    open(os.path.join(out, 'pool-impl-deploy-data.txt'), 'w').write('0x' + code + ''.join(words) + '\n')
    open(os.path.join(out, 'pool-impl-constructor-args.txt'), 'w').write(''.join(words) + '\n')
    print(f'{name}: pool-impl-deploy-data.txt written ({len(code) // 2} code bytes, code sha256 {got[:16]}), helper arg {helper}')


def safe(name, c, new_impl):
    new_impl = addr(new_impl)
    proposer = (opt('--safe') or c['safe'])
    delay = int(opt('--delay') or c['delay'])
    salt = k(f'teller twap floor 30m {name}'.encode())
    inner = bytes.fromhex('3659cfe6') + word(new_impl)
    pred = b'\x00' * 32

    def dyn(b):
        return word(len(b)) + b + b'\x00' * ((-len(b)) % 32)

    sched = bytes.fromhex('01d5062a') + word(c['beacon']) + word(0) + word(0xc0) + pred + salt + word(delay) + dyn(inner)
    exe = bytes.fromhex('134008d3') + word(c['beacon']) + word(0) + word(0xa0) + pred + salt + dyn(inner)
    op = '0x' + k(word(c['beacon']) + word(0) + word(0xa0) + pred + salt + dyn(inner)).hex()

    def batch(n, desc, data):
        meta = {'name': n, 'description': desc, 'txBuilderVersion': '1.16.5'}
        if proposer:
            meta['createdFromSafeAddress'] = proposer
        return {'version': '1.0', 'chainId': str(c['id']), 'createdAt': 0, 'meta': meta,
                'transactions': [{'to': c['timelock'], 'value': '0', 'data': '0x' + data.hex(),
                                  'contractMethod': None, 'contractInputsValues': None}]}

    out = os.path.join(HERE, name)
    os.makedirs(out, exist_ok=True)
    s = new_impl[:6] + '...'
    json.dump(batch(f'1/2 Schedule: {name} pool beacon -> 30-min TWAP floor implementation',
                    f'TimelockController.schedule(beacon, 0, upgradeTo({s}), 0, salt, {delay}). Execute after {delay} s.', sched),
              open(os.path.join(out, '1-schedule-safe-tx.json'), 'w'), indent=2)
    json.dump(batch(f'2/2 Execute: {name} pool beacon -> 30-min TWAP floor implementation',
                    f'TimelockController.execute(beacon, 0, upgradeTo({s}), 0, salt). Only after the {delay} s delay.', exe),
              open(os.path.join(out, '2-execute-safe-tx.json'), 'w'), indent=2)
    json.dump({'chain': name, 'chainId': c['id'], 'timelock': c['timelock'], 'beacon': c['beacon'], 'proposerSafe': proposer,
               'oldImplementation': c['old_impl'], 'newImplementation': new_impl, 'salt': '0x' + salt.hex(),
               'delaySeconds': delay, 'innerCalldata': '0x' + inner.hex(), 'scheduleCalldata': '0x' + sched.hex(),
               'executeCalldata': '0x' + exe.hex(), 'operationId': op}, open(os.path.join(out, 'params.json'), 'w'), indent=2)
    print(f'{name}: Safe batches written; operation id {op}' + ('' if proposer else ' (no proposer Safe recorded: pass --safe)'))


if __name__ == '__main__':
    if len(sys.argv) < 4 or sys.argv[1] not in CHAINS or sys.argv[2] not in ('pool-deploy', 'safe'):
        sys.exit(__doc__)
    name, c = sys.argv[1], CHAINS[sys.argv[1]]
    if sys.argv[2] == 'safe' and c['delay'] is None and not opt('--delay'):
        sys.exit(f'{name}: min delay not read yet - pass --delay SECONDS (timelock.getMinDelay())')
    (pool_deploy if sys.argv[2] == 'pool-deploy' else safe)(name, c, sys.argv[3])
