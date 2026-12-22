// Rebuild the UniswapPricingHelper deployed on mainnet/Base/Arbitrum/ApeChain/BSC/HyperEVM/Katana/Optimism
// (deployments solcInput de4391f0...), check it matches the recorded deployedBytecode, then build it
// again with the one-line 30-minute TWAP floor.
const fs = require('fs');
const solc = require(process.env.SOLC_0_8_11 || 'solc');
const D = require('path').resolve(__dirname, '../../../deployments');
const input = JSON.parse(fs.readFileSync(D + '/arbitrum/solcInputs/de4391f04267e9f2a253711ef8081719.json'));
const key = 'contracts/price_oracles/UniswapPricingHelper.sol';
// only compile the helper
const pathLib = require('path');
const keep = new Set(); (function walk(k){ if (keep.has(k)) return; keep.add(k); const c = input.sources[k].content;
  for (const m of c.matchAll(/import\s+(?:[^'"]*from\s+)?['"]([^'"]+)['"]/g)) { let t = m[1]; if (t.startsWith('.')) t = pathLib.posix.normalize(pathLib.posix.join(pathLib.posix.dirname(k), t)); if (!input.sources[t]) throw new Error('missing '+t+' from '+k); walk(t); } })(key);
for (const k of Object.keys(input.sources)) if (!keep.has(k)) delete input.sources[k];
console.log('sources kept', keep.size);
input.settings.outputSelection = { [key]: { UniswapPricingHelper: ['abi', 'evm.bytecode.object', 'evm.deployedBytecode.object'] } };
const strip = h => { const b = Buffer.from(h.replace(/^0x/, ''), 'hex'); const L = b.readUInt16BE(b.length - 2); return b.slice(0, b.length - L - 2).toString('hex'); };
function build(inp) {
  const out = JSON.parse(solc.compile(JSON.stringify(inp)));
  const errs = (out.errors || []).filter(e => e.severity === 'error'); if (errs.length) throw new Error(errs.map(e => e.formattedMessage).join('\n'));
  return out.contracts[key].UniswapPricingHelper;
}
const live = build(input);
const want = JSON.parse(fs.readFileSync(D + '/base/UniswapPricingHelper.json')).deployedBytecode;
console.log('rebuild matches deployed (ex-metadata):', strip(live.evm.deployedBytecode.object) === strip(want));
const src = input.sources[key].content;
const anchor = /(function getSqrtTwapX96\([\s\S]*?\{\s*\n)/;
if (!anchor.test(src)) throw new Error('anchor not found');
const patched = JSON.parse(JSON.stringify(input));
patched.sources[key].content = src.replace(anchor, '$1        if (twapInterval < 1800) twapInterval = 1800; // 30-minute TWAP floor; spot (0) and short windows are no longer used\n');
const p = build(patched);
fs.writeFileSync(require('path').join(__dirname, 'build-out-') + 'patched_creation.hex', '0x' + p.evm.bytecode.object);
fs.writeFileSync(require('path').join(__dirname, 'build-out-') + 'patched_runtime.hex', '0x' + p.evm.deployedBytecode.object);
fs.writeFileSync(require('path').join(__dirname, 'build-out-') + 'live_runtime.hex', '0x' + live.evm.deployedBytecode.object);
fs.writeFileSync(require('path').join(__dirname, 'build-out-') + 'patched_input.json', JSON.stringify(patched));
fs.writeFileSync(require('path').join(__dirname, 'build-out-') + 'abi.json', JSON.stringify(p.abi));
console.log('patched creation bytes', p.evm.bytecode.object.length / 2, 'abi fns', p.abi.filter(x => x.type === 'function').map(x => x.name).join(','));
