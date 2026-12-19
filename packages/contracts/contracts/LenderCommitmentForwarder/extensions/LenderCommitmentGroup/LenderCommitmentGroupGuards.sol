// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import { IUniswapPricingLibrary } from "../../../interfaces/IUniswapPricingLibrary.sol";
import { IPriceAdapter } from "../../../interfaces/IPriceAdapter.sol";
import { MathUpgradeable } from "@openzeppelin/contracts-upgradeable/utils/math/MathUpgradeable.sol";

/**
 * @title LenderCommitmentGroupGuards
 * @notice Price and borrow-rate protections shared by LenderCommitmentGroup_Pool_V2 and _V3.
 *
 * @dev The functions are `external`, so the library is deployed once and linked into the
 *      pool implementations (DELEGATECALL). This keeps the pools under the 24,576-byte
 *      contract size limit. Storage pointers passed in point at the pool's own storage, and
 *      events emitted here are logged by the pool. The pools re-declare the events so they
 *      are part of the pool ABI.
 *
 *      TWAP floor: every hop of a price route must use a TWAP of at least MIN_TWAP_INTERVAL
 *      seconds. A Uniswap V3 style pool (Uniswap, Pancake, Sushi, Algebra) can only serve that
 *      TWAP if its observation buffer covers the window. Otherwise `observe` reverts with "OLD"
 *      and so does every borrow. Before setting a route, call
 *      `increaseObservationCardinalityNext` on each venue pool (at most one observation is
 *      written per block, so up to window / block time slots, e.g. 1800 / 2s = 900 on Base),
 *      wait at least MIN_TWAP_INTERVAL seconds, and check that `observe([1801, 1])` (and
 *      `observe([61, 1])`) no longer revert. Nothing here calls into the venue to check that.
 *
 *      The floor is in seconds, which is what the UniswapV3 / Algebra adapters and
 *      UniswapPricingHelper use. PriceAdapterAerodrome reads twapInterval as a number of
 *      observations, and the UniswapV2 / UniswapV4 adapters ignore it or only serve spot.
 */
library LenderCommitmentGroupGuards {
    /// @notice Minimum TWAP (seconds) accepted for any hop of a pool's price route.
    uint32 internal constant MIN_TWAP_INTERVAL = 1800;

    /// @notice TWAP (seconds) used as the "current" price in the borrow-time deviation check.
    /// @dev Not 0 (spot): PancakeSwap V3's slot0 returns feeProtocol as uint32, which does not
    ///      decode against the Uniswap V3 interface (uint8), so a spot read reverts there.
    uint32 internal constant SHORT_TWAP_INTERVAL = 60;

    uint256 internal constant BPS = 10000;

    struct BorrowLimits {
        // max principal (in principal token units) that may be lent per window. 0 disables.
        uint128 maxBorrowPerWindow;
        // principal lent in the current window
        uint128 borrowedInWindow;
        // window length in seconds. 0 disables.
        uint32 borrowWindowSeconds;
        // start of the current window
        uint64 windowStartedAt;
        // max allowed difference between the route's price at its TWAP and at SHORT_TWAP_INTERVAL. 0 disables.
        uint16 maxPriceDeviationBps;
    }

    /// @dev Same ABI layout as the PoolRoute struct of every price adapter (UniswapV3, Algebra,
    ///      Aerodrome, UniswapV2: `address pool`; UniswapV4: `bytes32 pool`). Both encode to one word.
    struct AdapterRouteHop {
        bytes32 pool;
        bool zeroForOne;
        uint32 twapInterval;
        uint256 token0Decimals;
        uint256 token1Decimals;
    }

    error TwapIntervalTooShort(uint32 twapInterval, uint32 minimum);
    error BorrowCapExceeded(uint256 borrowedInWindow, uint256 amount, uint256 maxBorrowPerWindow);
    error PriceDeviationTooHigh(uint256 twapPrice, uint256 shortWindowPrice, uint256 maxDeviationBps);

    event BorrowLimitsSet(uint256 maxBorrowPerWindow, uint32 borrowWindowSeconds);
    event MaxPriceDeviationSet(uint16 maxPriceDeviationBps);

    /* ---------------- routes ---------------- */

    /**
     * @notice Replaces a V2 pool's oracle routes after checking length and the TWAP floor.
     * @return oldRouteHash keccak256(abi.encode(old routes)), 0 if there were none
     * @return newRouteHash keccak256(abi.encode(new routes))
     */
    function setPoolOracleRoutes(
        IUniswapPricingLibrary.PoolRouteConfig[] storage routes,
        IUniswapPricingLibrary.PoolRouteConfig[] calldata newRoutes
    ) external returns (bytes32 oldRouteHash, bytes32 newRouteHash) {
        require(newRoutes.length >= 1 && newRoutes.length <= 2, "PRL");

        if (routes.length > 0) {
            IUniswapPricingLibrary.PoolRouteConfig[] memory oldRoutes = routes;
            oldRouteHash = keccak256(abi.encode(oldRoutes));
        }

        while (routes.length > 0) {
            routes.pop();
        }
        for (uint256 i = 0; i < newRoutes.length; i++) {
            _requireTwapFloor(newRoutes[i].twapInterval);
            routes.push(newRoutes[i]);
        }

        newRouteHash = keccak256(abi.encode(newRoutes));
    }

    /**
     * @notice Checks a price-adapter route (abi.encode(PoolRoute[])) against length and the
     *         TWAP floor, and returns the same route with every hop at SHORT_TWAP_INTERVAL.
     */
    function checkAdapterRoute(bytes memory route)
        external
        pure
        returns (bytes memory shortWindowRoute)
    {
        AdapterRouteHop[] memory hops = abi.decode(route, (AdapterRouteHop[]));
        require(hops.length >= 1 && hops.length <= 2, "PRL");

        for (uint256 i = 0; i < hops.length; i++) {
            _requireTwapFloor(hops[i].twapInterval);
            hops[i].twapInterval = SHORT_TWAP_INTERVAL;
        }

        shortWindowRoute = abi.encode(hops);
    }

    function _requireTwapFloor(uint32 twapInterval) private pure {
        if (twapInterval < MIN_TWAP_INTERVAL) {
            revert TwapIntervalTooShort(twapInterval, MIN_TWAP_INTERVAL);
        }
    }

    /* ---------------- admin settings ---------------- */

    function setBorrowLimits(
        BorrowLimits storage limits,
        uint256 maxBorrowPerWindow,
        uint32 borrowWindowSeconds
    ) external {
        require(maxBorrowPerWindow <= type(uint128).max, "MBW");

        limits.maxBorrowPerWindow = uint128(maxBorrowPerWindow);
        limits.borrowWindowSeconds = borrowWindowSeconds;

        emit BorrowLimitsSet(maxBorrowPerWindow, borrowWindowSeconds);
    }

    function setMaxPriceDeviationBps(BorrowLimits storage limits, uint16 maxPriceDeviationBps)
        external
    {
        require(maxPriceDeviationBps <= BPS, "MPD");

        limits.maxPriceDeviationBps = maxPriceDeviationBps;

        emit MaxPriceDeviationSet(maxPriceDeviationBps);
    }

    /* ---------------- borrow-time checks ---------------- */

    /**
     * @notice Borrow-time checks for a V2 pool (priced by UniswapPricingHelper over poolOracleRoutes).
     */
    function beforeBorrowPoolRoutes(
        BorrowLimits storage limits,
        IUniswapPricingLibrary.PoolRouteConfig[] storage routes,
        address uniswapPricingHelper,
        uint256 principalAmount
    ) external {
        _consumeBorrowCap(limits, principalAmount);

        uint16 maxDeviationBps = limits.maxPriceDeviationBps;
        if (maxDeviationBps == 0) return;

        IUniswapPricingLibrary.PoolRouteConfig[] memory r = routes;
        uint256 twapPrice = IUniswapPricingLibrary(uniswapPricingHelper)
            .getUniswapPriceRatioForPoolRoutes(r);

        for (uint256 i = 0; i < r.length; i++) {
            r[i].twapInterval = SHORT_TWAP_INTERVAL;
        }
        uint256 shortWindowPrice = IUniswapPricingLibrary(uniswapPricingHelper)
            .getUniswapPriceRatioForPoolRoutes(r);

        _checkDeviation(twapPrice, shortWindowPrice, maxDeviationBps);
    }

    /**
     * @notice Borrow-time checks for a V3 pool (priced by an IPriceAdapter route).
     * @param shortWindowRouteHash the route registered by checkAdapterRoute's output
     */
    function beforeBorrowAdapter(
        BorrowLimits storage limits,
        address priceAdapter,
        bytes32 routeHash,
        bytes32 shortWindowRouteHash,
        uint256 principalAmount
    ) external {
        _consumeBorrowCap(limits, principalAmount);

        uint16 maxDeviationBps = limits.maxPriceDeviationBps;
        if (maxDeviationBps == 0) return;

        _checkDeviation(
            IPriceAdapter(priceAdapter).getPriceRatioQ96(routeHash),
            IPriceAdapter(priceAdapter).getPriceRatioQ96(shortWindowRouteHash),
            maxDeviationBps
        );
    }

    /**
     * @dev Fixed windows: the first loan at or after windowStartedAt + borrowWindowSeconds
     *      starts a new window. Disabled unless both maxBorrowPerWindow and borrowWindowSeconds are set.
     */
    function _consumeBorrowCap(BorrowLimits storage limits, uint256 amount) private {
        uint256 maxPerWindow = limits.maxBorrowPerWindow;
        uint256 windowSeconds = limits.borrowWindowSeconds;
        if (maxPerWindow == 0 || windowSeconds == 0) return;

        uint256 used = limits.borrowedInWindow;
        if (block.timestamp >= uint256(limits.windowStartedAt) + windowSeconds) {
            limits.windowStartedAt = uint64(block.timestamp);
            used = 0;
        }

        if (used + amount > maxPerWindow) {
            revert BorrowCapExceeded(used, amount, maxPerWindow);
        }

        // used + amount <= maxPerWindow <= type(uint128).max
        limits.borrowedInWindow = uint128(used + amount);
    }

    function _checkDeviation(uint256 twapPrice, uint256 shortWindowPrice, uint256 maxDeviationBps)
        private
        pure
    {
        uint256 diff = twapPrice > shortWindowPrice
            ? twapPrice - shortWindowPrice
            : shortWindowPrice - twapPrice;

        if (MathUpgradeable.mulDiv(diff, BPS, twapPrice) > maxDeviationBps) {
            revert PriceDeviationTooHigh(twapPrice, shortWindowPrice, maxDeviationBps);
        }
    }
}
