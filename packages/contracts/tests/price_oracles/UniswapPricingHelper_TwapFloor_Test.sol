// SPDX-License-Identifier: MIT
pragma solidity ^0.8.11;

import "forge-std/Test.sol";
import {UniswapPricingHelper} from "../../contracts/price_oracles/UniswapPricingHelper.sol";
import {IUniswapPricingLibrary} from "../../contracts/interfaces/IUniswapPricingLibrary.sol";

/// A pool that only answers a 30-minute read: observe([1801, 1]). slot0 reverts.
contract FloorOnlyPool {
    int24 public constant TICK = 1000;
    uint32 public lastFrom;

    function observe(uint32[] calldata secondsAgos) external pure returns (int56[] memory cums, uint160[] memory spl) {
        require(secondsAgos.length == 2 && secondsAgos[0] == 1801 && secondsAgos[1] == 1, "not a 30-min read");
        cums = new int56[](2);
        spl = new uint160[](2);
        cums[0] = 0;
        cums[1] = int56(TICK) * 1800;
    }

    function slot0() external pure returns (uint160, int24, uint16, uint16, uint16, uint8, bool) {
        revert("spot price must not be read");
    }
}

/// A pool that keeps a longer history and answers any window the same way.
contract AnyWindowPool {
    function observe(uint32[] calldata secondsAgos) external pure returns (int56[] memory cums, uint160[] memory spl) {
        cums = new int56[](2);
        spl = new uint160[](2);
        cums[1] = int56(int24(1000)) * int56(uint56(secondsAgos[0] - secondsAgos[1]));
    }
}

contract TwapFloorTest is Test {
    UniswapPricingHelper helper = new UniswapPricingHelper();

    function route(address pool, uint32 twap) internal pure returns (IUniswapPricingLibrary.PoolRouteConfig memory r) {
        r = IUniswapPricingLibrary.PoolRouteConfig({pool: pool, zeroForOne: true, twapInterval: twap, token0Decimals: 18, token1Decimals: 18});
    }

    function test_spotRouteNowReadsThe30MinuteAverage() public {
        address pool = address(new FloorOnlyPool());
        uint256 p = helper.getUniswapPriceRatioForPool(route(pool, 0));
        // tick 1000 -> price ~1.1052
        assertApproxEqRel(p, 1.1052e18, 1e15);
    }

    function test_shortWindowsAreRaisedTo30Minutes() public {
        address pool = address(new FloorOnlyPool());
        uint32[4] memory windows = [uint32(1), 5, 60, 1799];
        for (uint256 i; i < windows.length; i++) helper.getUniswapPriceRatioForPool(route(pool, windows[i]));
    }

    function test_longerWindowsAreKept() public {
        address pool = address(new FloorOnlyPool());
        // a 1-hour route must not be shortened: the floor-only pool rejects it
        vm.expectRevert(bytes("not a 30-min read"));
        helper.getUniswapPriceRatioForPool(route(pool, 3600));
        // and on a pool with enough history it prices normally
        uint256 p = helper.getUniswapPriceRatioForPool(route(address(new AnyWindowPool()), 3600));
        assertApproxEqRel(p, 1.1052e18, 1e15);
    }

    function test_twoHopRoutesGetTheFloorOnBothHops() public {
        IUniswapPricingLibrary.PoolRouteConfig[] memory r = new IUniswapPricingLibrary.PoolRouteConfig[](2);
        r[0] = route(address(new FloorOnlyPool()), 5);
        r[1] = route(address(new FloorOnlyPool()), 0);
        uint256 p = helper.getUniswapPriceRatioForPoolRoutes(r);
        assertApproxEqRel(p, 1.2214e18, 1e15); // 1.1052^2
    }
}
