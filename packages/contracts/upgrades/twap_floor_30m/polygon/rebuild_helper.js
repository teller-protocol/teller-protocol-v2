// Rebuild the live Polygon UniswapPricingHelper implementation (0xb37d...1c8d) from the
// verified sources, then build the same thing with the one-line 30-minute TWAP floor.
const fs = require('fs');
const path = require('path');
const { execSync } = require('child_process');
const solc = require(process.env.SOLC_0_8_11 || 'solc');

const REPO = require('path').resolve(__dirname, '../../../../..');
const NM = REPO + '/packages/contracts/node_modules';
const git = (rev, p) => execSync(`git -C ${REPO} show ${rev}:packages/contracts/${p}`, { maxBuffer: 1 << 26 }).toString();

const repoFiles = {
  'contracts/interfaces/ILenderCommitmentGroup_V2.sol': ['a14a6a76'],
  'contracts/price_oracles/UniswapPricingHelper.sol': ['a14a6a76'],
  'contracts/libraries/uniswap/FullMath.sol': ['05c30335'],
};
const headFiles = [
  'contracts/interfaces/IUniswapPricingLibrary.sol',
  'contracts/interfaces/uniswap/IUniswapV3Pool.sol',
  'contracts/interfaces/uniswap/pool/IUniswapV3PoolActions.sol',
  'contracts/interfaces/uniswap/pool/IUniswapV3PoolDerivedState.sol',
  'contracts/interfaces/uniswap/pool/IUniswapV3PoolEvents.sol',
  'contracts/interfaces/uniswap/pool/IUniswapV3PoolImmutables.sol',
  'contracts/interfaces/uniswap/pool/IUniswapV3PoolOwnerActions.sol',
  'contracts/interfaces/uniswap/pool/IUniswapV3PoolState.sol',
  'contracts/libraries/uniswap/FixedPoint96.sol',
  'contracts/libraries/uniswap/TickMath.sol',
];
const ozFiles = [
  '@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol',
  '@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol',
  '@openzeppelin/contracts-upgradeable/token/ERC20/extensions/IERC20MetadataUpgradeable.sol',
  '@openzeppelin/contracts-upgradeable/token/ERC20/IERC20Upgradeable.sol',
  '@openzeppelin/contracts-upgradeable/utils/AddressUpgradeable.sol',
  '@openzeppelin/contracts-upgradeable/utils/ContextUpgradeable.sol',
  '@openzeppelin/contracts-upgradeable/utils/cryptography/MerkleProofUpgradeable.sol',
  '@openzeppelin/contracts/token/ERC20/IERC20.sol',
  '@openzeppelin/contracts/utils/math/Math.sol',
];

function sources(patch) {
  const s = {};
  for (const [p, [rev]] of Object.entries(repoFiles)) s[p] = { content: git(rev, p) };
  for (const p of headFiles) s[p] = { content: git('6397471', p) };
  for (const p of ozFiles) s[p] = { content: fs.readFileSync(path.join(NM, p), 'utf8') };
  if (patch) {
    const p = 'contracts/price_oracles/UniswapPricingHelper.sol';
    const anchor = '        if (twapInterval == 0) {\n            // return the current price if twapInterval == 0';
    const c = s[p].content;
    if (c.split(anchor).length !== 2) throw new Error('anchor not found exactly once');
    s[p].content = c.replace(anchor,
      '        if (twapInterval < 1800) twapInterval = 1800; // 30-minute TWAP floor; spot (0) and short windows are no longer used\n' + anchor);
  }
  return s;
}

function build(patch) {
  const input = {
    language: 'Solidity',
    sources: sources(patch),
    settings: {
      optimizer: { enabled: true, runs: 200 },
      outputSelection: { '*': { '*': ['evm.bytecode', 'evm.deployedBytecode', 'devdoc', 'userdoc', 'metadata', 'abi'] } },
      metadata: { useLiteralContent: true },
    },
  };
  const out = JSON.parse(solc.compile(JSON.stringify(input)));
  const errs = (out.errors || []).filter((e) => e.severity === 'error');
  if (errs.length) throw new Error(errs.map((e) => e.formattedMessage).join('\n'));
  const c = out.contracts['contracts/price_oracles/UniswapPricingHelper.sol'].UniswapPricingHelper;
  return { input, bytecode: c.evm.bytecode.object, abi: c.abi };
}

// strip the CBOR metadata tail (its length is the last 2 bytes)
const strip = (hex) => hex.slice(0, hex.length - (parseInt(hex.slice(-4), 16) + 2) * 2);

const live = build(false);
const patched = build(true);
const outDir = __dirname;
fs.writeFileSync(outDir + '/live_rebuild.hex', live.bytecode);
fs.writeFileSync(outDir + '/patched.hex', patched.bytecode);
fs.writeFileSync(outDir + '/standard-json-input.json', JSON.stringify(patched.input));
fs.writeFileSync(outDir + '/abi.json', JSON.stringify(patched.abi));
console.log('solc', solc.version());
console.log('live rebuild bytes', live.bytecode.length / 2, 'stripped sha-ish len', strip(live.bytecode).length / 2);
console.log('patched bytes', patched.bytecode.length / 2);
console.log('live rebuild code (no metadata) tail:', strip(live.bytecode).slice(-40));
