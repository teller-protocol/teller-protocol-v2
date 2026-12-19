import { skipUnlessChainSupports } from '../../../../config/chains/features'
 


import { DeployFunction } from 'hardhat-deploy/dist/types'

import { UpgradeableBeacon } from 'types/typechain'

import { get_ecosystem_contract_address } from "../../../../helpers/ecosystem-contracts-lookup"
/*

This deploys a one-off test contract of the lender commitment group contract !

This is not needed for production 

*/


const deployFn: DeployFunction = async (hre) => {
  const tellerV2 = await hre.contracts.get('TellerV2')
  const SmartCommitmentForwarder = await hre.contracts.get(
    'SmartCommitmentForwarder'
  )


  const tellerV2Address = await tellerV2.getAddress()


 // const uniswapPricingLibraryV2 = await hre.contracts.get('UniswapPricingLibraryV2')

  // const priceAdapterAddress = await hre.contracts.get('PriceAdapterAerodrome')
  

  const smartCommitmentForwarderAddress =
    await SmartCommitmentForwarder.getAddress()

  let uniswapV3FactoryAddress  =  get_ecosystem_contract_address( hre.network.name, "uniswapV3Factory" ) ;
   

  // linked into the pool implementation (TWAP floor, setPriceRoute, borrow limits)
  const lenderCommitmentGroupGuards = await hre.deployments.get('LenderCommitmentGroupGuards')

  const commitmentGroupBeacon = await hre.deployBeacon<UpgradeableBeacon>(
    'LenderCommitmentGroup_Pool_V3',
    {
      customName: 'LenderCommitmentGroupBeaconV3',
      libraries: {
        LenderCommitmentGroupGuards: lenderCommitmentGroupGuards.address,
      },
      unsafeAllow: ['constructor', 'state-variable-immutable','external-library-linking'],
      constructorArgs: [
        tellerV2Address,
        smartCommitmentForwarderAddress,
     //   priceAdapterAddress, 
      ],
        redeployImplementation: 'always',

      
    }
  )

 
  //is this necessary ? 
  //isnt this just an implementation?
   // this is necessary so only the protocol timelock can upgrade the beacon proxy 
  
  const { protocolTimelock , protocolOwnerSafe } = await hre.getNamedAccounts()
  hre.log('Transferring ownership of CommitmentGroupBeacon to Gnosis Safe...')
  await commitmentGroupBeacon.transferOwnership(protocolTimelock)
  hre.log('done.')

  return true
}

 

 

// tags and deployment
deployFn.id = 'lender-commitment-group-beacon-v3:deploy'
deployFn.tags = ['lender-commitment-group-beacon-v3']
deployFn.dependencies = [
  'teller-v2:deploy',
  'lender-commitment-group-guards:deploy',
  'smart-commitment-forwarder:deploy' ,
//  'price-adapter-aerodrome:deploy',
   
]

deployFn.skip = skipUnlessChainSupports('lenderGroupsV3')
export default deployFn
