import fs from 'fs'
import path from 'path'

import { AbiCoder, Interface, getAddress, isAddress } from 'ethers'
import { task, types } from 'hardhat/config'
import { HardhatRuntimeEnvironment } from 'hardhat/types'

/**
 * Writes a Safe Transaction Builder file that moves existing lender pools onto
 * new price routes with `setPriceRoute`, and optionally sets their borrow caps
 * and price-deviation limit. It never sends a transaction: the only calls it
 * makes are reads (eth_call), and those only without --offline.
 *
 * The setters are `onlyProtocolOwner` (TellerV2.owner(), the protocol Safe),
 * so the file is for that Safe to import and execute. They only exist on pools
 * whose beacon already runs the implementation with LenderCommitmentGroupGuards;
 * see upgrades/lender_pools_price_guards/README.md for the order.
 *
 * Every hop must use twapInterval >= 1800 (MIN_TWAP_INTERVAL). A Uniswap V3
 * style venue can only answer that window once its observation buffer covers
 * it, otherwise every borrow against the pool reverts with "OLD". So, unless
 * --offline, each venue pool in a route is asked for observe([t + 1, 1]) at
 * the route's TWAP and at 60s (the deviation check's short window), and the
 * task refuses to write the file if one does not answer. Grow the buffer first
 * with `grow-oracle-cardinality` and wait at least 30 minutes.
 *
 *   yarn hh pool-price-route-safe-batch --network base \
 *     --input upgrades/lender_pools_price_guards/example-routes.json
 *
 * Input (JSON):
 *   {
 *     "pools": [
 *       {
 *         "label": "USDC / TOKEN",
 *         "pool": "0x...",            // the lender pool
 *         "version": "v2",            // v2: setPriceRoute(PoolRouteConfig[])
 *         "routes": [
 *           { "pool": "0x...", "zeroForOne": false, "twapInterval": 1800,
 *             "token0Decimals": 6, "token1Decimals": 18 }
 *         ],
 *         "borrowLimits": { "maxBorrowPerWindow": "50000000000", "borrowWindowSeconds": 3600 },
 *         "maxPriceDeviationBps": 300
 *       },
 *       {
 *         "pool": "0x...",
 *         "version": "v3",            // v3: setPriceRoute(address adapter, bytes route)
 *         "priceAdapter": "0x...",    // optional: defaults to the pool's current adapter
 *         "routes": [ ... ]           // encoded as the adapter's PoolRoute[]
 *       }
 *     ]
 *   }
 * borrowLimits and maxPriceDeviationBps are optional; leave them out to keep
 * both disabled.
 */

const MIN_TWAP_INTERVAL = 1800
const SHORT_TWAP_INTERVAL = 60

interface RouteInput {
  pool: string
  zeroForOne: boolean
  twapInterval: number
  token0Decimals: number | string
  token1Decimals: number | string
}

interface PoolInput {
  label?: string
  pool: string
  version: 'v2' | 'v3'
  priceAdapter?: string
  routes: RouteInput[]
  borrowLimits?: { maxBorrowPerWindow: string | number; borrowWindowSeconds: number }
  maxPriceDeviationBps?: number
}

interface SafeTx {
  to: string
  value: string
  data: string
  contractMethod: null
  contractInputsValues: null
}

const ROUTE_TUPLE = '(address pool, bool zeroForOne, uint32 twapInterval, uint256 token0Decimals, uint256 token1Decimals)'

const POOL_V2 = new Interface([
  `function setPriceRoute(${ROUTE_TUPLE}[] _poolOracleRoutes)`,
  'function setBorrowLimits(uint256 _maxBorrowPerWindow, uint32 _borrowWindowSeconds)',
  'function setMaxPriceDeviationBps(uint16 _maxPriceDeviationBps)',
  'function poolOracleRoutes(uint256) view returns (address pool, bool zeroForOne, uint32 twapInterval, uint256 token0Decimals, uint256 token1Decimals)',
  'function MIN_TWAP_INTERVAL() view returns (uint256)',
])

const POOL_V3 = new Interface([
  'function setPriceRoute(address _priceAdapter, bytes _priceAdapterRoute)',
  'function setBorrowLimits(uint256 _maxBorrowPerWindow, uint32 _borrowWindowSeconds)',
  'function setMaxPriceDeviationBps(uint16 _maxPriceDeviationBps)',
  'function priceAdapter() view returns (address)',
  'function priceRouteHash() view returns (bytes32)',
  'function MIN_TWAP_INTERVAL() view returns (uint256)',
])

const VENUE = new Interface([
  'function observe(uint32[] secondsAgos) view returns (int56[] tickCumulatives, uint160[] secondsPerLiquidityCumulativeX128s)',
])

const safeBatch = (
  chainId: number,
  name: string,
  description: string,
  transactions: SafeTx[]
): string =>
  `${JSON.stringify(
    {
      version: '1.0',
      chainId: String(chainId),
      createdAt: Date.now(),
      meta: { name, description, txBuilderVersion: '1.16.5' },
      transactions,
    },
    null,
    2
  )}\n`

const tx = (to: string, data: string): SafeTx => ({
  to: getAddress(to),
  value: '0',
  data,
  contractMethod: null,
  contractInputsValues: null,
})

const routeTuple = (r: RouteInput): [string, boolean, number, bigint, bigint] => [
  getAddress(r.pool),
  Boolean(r.zeroForOne),
  Number(r.twapInterval),
  BigInt(r.token0Decimals),
  BigInt(r.token1Decimals),
]

const validate = (p: PoolInput, i: number): string => {
  const name = p.label ?? p.pool ?? `pools[${i}]`
  if (!isAddress(p.pool)) throw new Error(`${name}: "pool" is not an address`)
  if (p.version !== 'v2' && p.version !== 'v3') {
    throw new Error(`${name}: "version" must be "v2" or "v3"`)
  }
  if (!Array.isArray(p.routes) || p.routes.length < 1 || p.routes.length > 2) {
    throw new Error(`${name}: a route has 1 or 2 hops`)
  }
  p.routes.forEach((r, h) => {
    if (!isAddress(r.pool)) throw new Error(`${name}: hop ${h} "pool" is not an address`)
    if (!Number.isInteger(r.twapInterval) || r.twapInterval < MIN_TWAP_INTERVAL) {
      throw new Error(
        `${name}: hop ${h} twapInterval ${r.twapInterval} is below MIN_TWAP_INTERVAL (${MIN_TWAP_INTERVAL}); setPriceRoute would revert`
      )
    }
  })
  if (p.priceAdapter !== undefined && !isAddress(p.priceAdapter)) {
    throw new Error(`${name}: "priceAdapter" is not an address`)
  }
  if (p.version === 'v2' && p.priceAdapter !== undefined) {
    throw new Error(`${name}: v2 pools price through UniswapPricingHelper; drop "priceAdapter"`)
  }
  if (p.maxPriceDeviationBps !== undefined) {
    const b = p.maxPriceDeviationBps
    if (!Number.isInteger(b) || b < 0 || b > 10000) {
      throw new Error(`${name}: maxPriceDeviationBps must be an integer 0..10000`)
    }
  }
  if (p.borrowLimits !== undefined) {
    const w = p.borrowLimits.borrowWindowSeconds
    if (!Number.isInteger(w) || w < 0 || w > 0xffffffff) {
      throw new Error(`${name}: borrowWindowSeconds must fit a uint32`)
    }
    if (BigInt(p.borrowLimits.maxBorrowPerWindow) >= 2n ** 128n) {
      throw new Error(`${name}: maxBorrowPerWindow must fit a uint128`)
    }
  }
  return name
}

task(
  'pool-price-route-safe-batch',
  'Write a Safe Transaction Builder file calling setPriceRoute (and optional borrow limits) on lender pools. Sends nothing.'
)
  .addParam('input', 'JSON file with the pools and their new routes', undefined, types.string)
  .addOptionalParam(
    'out',
    'Where to write the Safe batch (default: deployments/<network>/upgrades/lender_pools_price_guards/set-price-routes-safe-batch.json)',
    '',
    types.string
  )
  .addOptionalParam(
    'chainId',
    'Chain id for the batch; defaults to the network config, then the node',
    0,
    types.int
  )
  .addOptionalParam(
    'offline',
    'Skip every chain read (venue TWAP and pool checks). Use only when the venues were checked another way.',
    false,
    types.boolean
  )
  .setAction(async (args, hre: HardhatRuntimeEnvironment): Promise<void> => {
    const { network, ethers } = hre

    const input = JSON.parse(fs.readFileSync(path.resolve(args.input as string), 'utf8')) as {
      pools: PoolInput[]
    }
    if (!Array.isArray(input.pools) || input.pools.length === 0) {
      throw new Error(`${args.input}: no "pools"`)
    }

    let chainId = Number(args.chainId) || Number(network.config.chainId ?? 0)
    if (!chainId && !args.offline) {
      chainId = Number((await ethers.provider.getNetwork()).chainId)
    }
    if (!chainId) throw new Error('No chain id: pass --chain-id')

    console.log(`network   ${network.name} (${chainId})`)
    console.log(`pools     ${input.pools.length}`)
    console.log(`checks    ${args.offline ? 'OFF (--offline)' : 'venue observe() at each TWAP and at 60s'}`)

    const call = async (to: string, iface: Interface, fn: string, params: unknown[]) => {
      const data = iface.encodeFunctionData(fn, params)
      const ret = await ethers.provider.call({ to, data })
      return iface.decodeFunctionResult(fn, ret)
    }

    const routeTxs: SafeTx[] = []
    const limitTxs: SafeTx[] = []
    const problems: string[] = []

    for (const [i, p] of input.pools.entries()) {
      const name = validate(p, i)
      const routes = p.routes.map(routeTuple)
      console.log(`\n  ${name} (${p.version}, ${getAddress(p.pool)})`)
      routes.forEach((r, h) => console.log(`    hop ${h}: venue ${r[0]} zeroForOne=${r[1]} twap=${r[2]}s`))

      if (!args.offline) {
        try {
          const iface = p.version === 'v2' ? POOL_V2 : POOL_V3
          const min = Number((await call(p.pool, iface, 'MIN_TWAP_INTERVAL', []))[0])
          if (min !== MIN_TWAP_INTERVAL) {
            problems.push(`${name}: pool reports MIN_TWAP_INTERVAL ${min}; its beacon is not on the guarded implementation yet`)
          }
        } catch {
          problems.push(`${name}: could not read MIN_TWAP_INTERVAL from the pool`)
        }

        for (const [h, r] of routes.entries()) {
          for (const window of [r[2], SHORT_TWAP_INTERVAL]) {
            try {
              await call(r[0], VENUE, 'observe', [[window + 1, 1]])
            } catch {
              problems.push(
                `${name}: hop ${h} venue ${r[0]} cannot answer a ${window}s TWAP yet (observe reverts). Grow its cardinality and wait.`
              )
            }
          }
        }
      }

      if (p.version === 'v2') {
        routeTxs.push(tx(p.pool, POOL_V2.encodeFunctionData('setPriceRoute', [routes])))
      } else {
        let adapter = p.priceAdapter
        if (!adapter) {
          if (args.offline) throw new Error(`${name}: give "priceAdapter" when --offline`)
          adapter = String((await call(p.pool, POOL_V3, 'priceAdapter', []))[0])
        }
        const encodedRoute = AbiCoder.defaultAbiCoder().encode([`${ROUTE_TUPLE}[]`], [routes])
        console.log(`    adapter ${getAddress(adapter)}`)
        routeTxs.push(
          tx(p.pool, POOL_V3.encodeFunctionData('setPriceRoute', [getAddress(adapter), encodedRoute]))
        )
      }

      const iface = p.version === 'v2' ? POOL_V2 : POOL_V3
      if (p.borrowLimits) {
        const { maxBorrowPerWindow, borrowWindowSeconds } = p.borrowLimits
        console.log(`    borrow cap ${maxBorrowPerWindow} per ${borrowWindowSeconds}s`)
        limitTxs.push(
          tx(p.pool, iface.encodeFunctionData('setBorrowLimits', [BigInt(maxBorrowPerWindow), borrowWindowSeconds]))
        )
      }
      if (p.maxPriceDeviationBps !== undefined) {
        console.log(`    max price deviation ${p.maxPriceDeviationBps} bps`)
        limitTxs.push(tx(p.pool, iface.encodeFunctionData('setMaxPriceDeviationBps', [p.maxPriceDeviationBps])))
      }
    }

    if (problems.length) {
      console.log('\nnot written:')
      problems.forEach((m) => console.log(`  - ${m}`))
      throw new Error(`${problems.length} check(s) failed; nothing written`)
    }

    const out =
      (args.out as string) ||
      path.join(
        hre.config.paths.deployments ?? 'deployments',
        network.name,
        'upgrades',
        'lender_pools_price_guards',
        'set-price-routes-safe-batch.json'
      )
    fs.mkdirSync(path.dirname(out), { recursive: true })

    // Routes and limits go in one batch, routes first: setMaxPriceDeviationBps on a
    // V3 pool needs the short-window route that setPriceRoute registers.
    fs.writeFileSync(
      out,
      safeBatch(
        chainId,
        `Lender pools: ${routeTxs.length} price route(s)${limitTxs.length ? ` + ${limitTxs.length} limit(s)` : ''}`,
        `setPriceRoute with every hop at a TWAP of at least ${MIN_TWAP_INTERVAL}s` +
          (limitTxs.length ? ', then setBorrowLimits / setMaxPriceDeviationBps' : ''),
        [...routeTxs, ...limitTxs]
      )
    )

    console.log(`\nwrote ${out} (${routeTxs.length + limitTxs.length} transactions). Nothing was sent.`)
    console.log('Import it in the protocol Safe (TellerV2 owner) with Transaction Builder and review each call.')
  })
