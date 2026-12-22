#!/usr/bin/env python3
"""Base: build every transaction for the 30-minute TWAP floor.

  python3 make_base_txs.py pool-deploy  <NEW_HELPER>
      -> pool-impl-deploy-data.txt: creation data for the new LenderCommitmentGroup_Pool_V2
         implementation. Same creation code as the live 0xf5d3... (../../base_pool_v2_max_withdraw_delay_30d),
         same constructor args, except _uniswapPricingHelper = NEW_HELPER.

  python3 make_base_txs.py safe <NEW_IMPL>
      -> 1-schedule-safe-tx.json, 2-execute-safe-tx.json, params.json:
         TimelockController(0x6BBf...).schedule / execute of beacon.upgradeTo(NEW_IMPL).
      Rollback: the same command with the old implementation 0xf5d3E8aCf964d4b95ec87B2E849A5Cee3e62239a.

Needs pycryptodome (Crypto.Hash.keccak) for the operation id.
"""
import json, os, sys
from Crypto.Hash import keccak

HERE = os.path.dirname(os.path.abspath(__file__))
PRECEDENT = os.path.join(HERE, '..', '..', 'base_pool_v2_max_withdraw_delay_30d')

CHAIN_ID = 8453
BEACON = '0x7848585b707f54ccf7044f8c82cf53f43100dc83'
TIMELOCK = '0x6bbf498c429c51d05bca3fc67d2c720b15fc73b8'   # TimelockController, min delay 7200 s
SAFE = '0x2f74c448cf6d613bee183fe35db0c9ac5084f66a'       # protocol owner Safe (proposer/executor)
OLD_IMPL = '0xf5d3e8acf964d4b95ec87b2e849a5cee3e62239a'
OLD_HELPER = 'ad0fd5947877382e493e17fb37303d94c4a1deef'
DELAY = 7200
SALT = '0x' + keccak.new(digest_bits=256, data=b'teller twap floor 30m base').hexdigest()


def k(b):
    return keccak.new(digest_bits=256, data=b).digest()


def word(x):
    if isinstance(x, int):
        return x.to_bytes(32, 'big')
    x = x.lower().replace('0x', '')
    return bytes.fromhex(x.rjust(64, '0'))


def addr(a):
    a = a.lower()
    assert a.startswith('0x') and len(a) == 42, a
    return a


def pool_deploy(helper):
    helper = addr(helper)
    art = json.load(open(os.path.join(PRECEDENT, 'LenderCommitmentGroup_Pool_V2.json')))
    args = open(os.path.join(PRECEDENT, 'constructor-args.txt')).read().strip().lower()
    old_tx = open(os.path.join(PRECEDENT, 'deploy-tx-data.txt')).read().strip().lower()
    assert old_tx == art['bytecode'].lower() + args, 'precedent artifact and deploy data disagree'
    words = [args[i:i + 64] for i in range(0, len(args), 64)]
    assert len(words) == 4 and words[3].endswith(OLD_HELPER), 'unexpected constructor args'
    words[3] = helper[2:].rjust(64, '0')
    new_args = ''.join(words)
    data = art['bytecode'].lower() + new_args
    open(os.path.join(HERE, 'pool-impl-deploy-data.txt'), 'w').write(data + '\n')
    open(os.path.join(HERE, 'pool-impl-constructor-args.txt'), 'w').write(new_args + '\n')
    print('pool-impl-deploy-data.txt written:', len(data) // 2 - 1, 'bytes; helper arg', helper)


def safe(new_impl):
    new_impl = addr(new_impl)
    inner = bytes.fromhex('3659cfe6') + word(new_impl)                      # upgradeTo(address)
    pred = b'\x00' * 32
    salt = word(SALT)

    def dyn(b):
        pad = (-len(b)) % 32
        return word(len(b)) + b + b'\x00' * pad

    # schedule(address,uint256,bytes,bytes32,bytes32,uint256)
    sched = bytes.fromhex('01d5062a') + word(BEACON) + word(0) + word(0xc0) + pred + salt + word(DELAY) + dyn(inner)
    # execute(address,uint256,bytes,bytes32,bytes32)
    exe = bytes.fromhex('134008d3') + word(BEACON) + word(0) + word(0xa0) + pred + salt + dyn(inner)
    # hashOperation = keccak256(abi.encode(target, value, data, predecessor, salt))
    op = '0x' + k(word(BEACON) + word(0) + word(0xa0) + pred + salt + dyn(inner)).hex()

    def batch(n, desc, data):
        return {
            'version': '1.0', 'chainId': str(CHAIN_ID), 'createdAt': 0,
            'meta': {'name': n, 'description': desc, 'txBuilderVersion': '1.16.5', 'createdFromSafeAddress': SAFE},
            'transactions': [{'to': TIMELOCK, 'value': '0', 'data': '0x' + data.hex(),
                              'contractMethod': None, 'contractInputsValues': None}],
        }

    short = new_impl[:6] + '...'
    json.dump(batch('1/2 Schedule: Base pool beacon -> 30-min TWAP floor implementation',
                    f'TimelockController.schedule(beacon 0x7848..., 0, upgradeTo({short}), 0, salt, 7200). Execute with the 2/2 file after 2 hours.',
                    sched), open(os.path.join(HERE, '1-schedule-safe-tx.json'), 'w'), indent=2)
    json.dump(batch('2/2 Execute: Base pool beacon -> 30-min TWAP floor implementation',
                    f'TimelockController.execute(beacon 0x7848..., 0, upgradeTo({short}), 0, salt). Only after the 2-hour delay.',
                    exe), open(os.path.join(HERE, '2-execute-safe-tx.json'), 'w'), indent=2)
    json.dump({'chainId': CHAIN_ID, 'timelock': TIMELOCK, 'beacon': BEACON, 'safe': SAFE,
               'oldImplementation': OLD_IMPL, 'newImplementation': new_impl, 'salt': SALT,
               'predecessor': '0x' + pred.hex(), 'delaySeconds': DELAY, 'innerCalldata': '0x' + inner.hex(),
               'scheduleCalldata': '0x' + sched.hex(), 'executeCalldata': '0x' + exe.hex(), 'operationId': op},
              open(os.path.join(HERE, 'params.json'), 'w'), indent=2)
    print('Safe batches written; operation id', op)


if __name__ == '__main__':
    if len(sys.argv) != 3 or sys.argv[1] not in ('pool-deploy', 'safe'):
        sys.exit(__doc__)
    (pool_deploy if sys.argv[1] == 'pool-deploy' else safe)(sys.argv[2])
