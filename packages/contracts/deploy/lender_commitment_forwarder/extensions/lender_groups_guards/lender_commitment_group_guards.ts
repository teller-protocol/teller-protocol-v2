import { DeployFunction } from 'hardhat-deploy/dist/types'

/*
  LenderCommitmentGroupGuards is an external library linked into
  LenderCommitmentGroup_Pool_V2 and _V3 (TWAP floor, setPriceRoute,
  borrow cap per window, price-deviation check). It holds no state and has no
  owner, so one deployment per chain serves every pool implementation.
*/
const deployFn: DeployFunction = async (hre) => {
  const { deployer } = await hre.getNamedAccounts()
  await hre.deployments.deploy('LenderCommitmentGroupGuards', {
    from: deployer,
    skipIfAlreadyDeployed: true,
  })
}

// tags and deployment
deployFn.id = 'lender-commitment-group-guards:deploy'
deployFn.tags = ['lender-commitment-group-guards', 'lender-commitment-group-guards:deploy']
deployFn.dependencies = []
export default deployFn
