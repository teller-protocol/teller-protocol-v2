// SPDX-License-Identifier: MIT
pragma solidity ^0.8.4;

import { Testable } from "../Testable.sol";

import { LenderCommitmentGroup_Pool_V2_Override } from "./LenderCommitmentGroup_Pool_V2_Override.sol";
import { LenderCommitmentGroup_Pool_V3_Override } from "./LenderCommitmentGroup_Pool_V3_Override.sol";

import { TestERC20Token } from "../tokens/TestERC20Token.sol";

import { MarketRegistry } from "../../contracts/MarketRegistry.sol";
import { SmartCommitmentForwarder } from "../../contracts/LenderCommitmentForwarder/SmartCommitmentForwarder.sol";
import { TellerV2SolMock } from "../../contracts/mock/TellerV2SolMock.sol";
import { UniswapV3FactoryMock } from "../../contracts/mock/uniswap/UniswapV3FactoryMock.sol";
import { PriceAdapterUniswapV3 } from "../../contracts/price_adapters/PriceAdapterUniswapV3.sol";
import { UniswapPricingHelper } from "../../contracts/price_oracles/UniswapPricingHelper.sol";
import { ProtocolPausingManager } from "../../contracts/pausing/ProtocolPausingManager.sol";

import { ILenderCommitmentGroup_V2 } from "../../contracts/interfaces/ILenderCommitmentGroup_V2.sol";
import { ILenderCommitmentGroup_V3 } from "../../contracts/interfaces/ILenderCommitmentGroup_V3.sol";
import { IUniswapPricingLibrary } from "../../contracts/interfaces/IUniswapPricingLibrary.sol";

import { LenderCommitmentGroupGuards } from "../../contracts/LenderCommitmentForwarder/extensions/LenderCommitmentGroup/LenderCommitmentGroupGuards.sol";

/**
 * Uniswap V3 style venue whose TWAP is set per window: observe([w + 1, 1]) returns tick
 * cumulatives whose average over w seconds is avgTick[w] (0 unless set).
 */
contract TwapObserveMock {
    mapping(uint32 => int24) public avgTick;

    function setAvgTick(uint32 _window, int24 _tick) external {
        avgTick[_window] = _tick;
    }

    function observe(uint32[] calldata secondsAgos)
        external
        view
        returns (int56[] memory tickCumulatives, uint160[] memory secondsPerLiquidityCumulativeX128s)
    {
        require(secondsAgos.length == 2 && secondsAgos[1] == 1, "mock: expects [w + 1, 1]");
        uint32 window = secondsAgos[0] - 1;

        tickCumulatives = new int56[](2);
        secondsPerLiquidityCumulativeX128s = new uint160[](2);
        tickCumulatives[0] = -int56(avgTick[window]) * int56(uint56(window));
        tickCumulatives[1] = 0;
    }
}

contract TwapVenueMock is TwapObserveMock {
    function slot0()
        external
        pure
        returns (uint160, int24, uint16, uint16, uint16, uint8, bool)
    {
        return (2**96, 0, 0, 1, 1, 0, true);
    }
}

/**
 * PancakeSwap V3 slot0: feeProtocol is a uint32 (e.g. 216272100 = 3300 | 3300 << 16), which
 * does not fit the uint8 the Uniswap V3 interface decodes it as.
 */
contract PancakeV3VenueMock is TwapObserveMock {
    function slot0()
        external
        pure
        returns (uint160, int24, uint16, uint16, uint16, uint32, bool)
    {
        return (2**96, 0, 0, 1, 1, 216272100, true);
    }
}

abstract contract GuardsTestBase is Testable {
    TestERC20Token principalToken;
    TestERC20Token collateralToken;

    TellerV2SolMock _tellerV2;
    MarketRegistry _marketRegistry;
    SmartCommitmentForwarder _smartCommitmentForwarder;
    ProtocolPausingManager _protocolPausingManager;

    TwapVenueMock venue;
    TwapVenueMock venue2;

    address protocolOwner = address(0xA11CE);
    address borrower = address(0xB0B);

    uint256 nextBidId;

    // tick 100 = price 1.0001^100, ~1.005 (≈100 bps)
    int24 constant TICK_100_BPS = 100;
    int24 constant TICK_500_BPS = 500;

    function _baseSetUp() internal {
        vm.warp(1_750_000_000); // a realistic timestamp, so the first loan starts a fresh window
        _tellerV2 = new TellerV2SolMock();
        _tellerV2.setMockOwner(protocolOwner);
        _marketRegistry = new MarketRegistry();
        _smartCommitmentForwarder = new SmartCommitmentForwarder(address(_tellerV2), address(_marketRegistry));

        _protocolPausingManager = new ProtocolPausingManager();
        _protocolPausingManager.initialize();
        _tellerV2.setProtocolPausingManager(address(_protocolPausingManager));

        principalToken = new TestERC20Token("wrappedETH", "WETH", 1e24, 18);
        collateralToken = new TestERC20Token("PEPE", "pepe", 1e24, 18);

        venue = new TwapVenueMock();
        venue2 = new TwapVenueMock();
    }

    function _pool() internal view virtual returns (address);

    function _setBorrowLimits(uint256 _max, uint32 _window) internal {
        vm.prank(protocolOwner);
        (bool ok, bytes memory ret) = _pool().call(
            abi.encodeWithSignature("setBorrowLimits(uint256,uint32)", _max, _window)
        );
        _bubble(ok, ret);
    }

    function _setMaxPriceDeviationBps(uint16 _bps) internal {
        vm.prank(protocolOwner);
        (bool ok, bytes memory ret) = _pool().call(
            abi.encodeWithSignature("setMaxPriceDeviationBps(uint16)", _bps)
        );
        _bubble(ok, ret);
    }

    function _bubble(bool ok, bytes memory ret) internal pure {
        if (!ok) {
            assembly {
                revert(add(ret, 32), mload(ret))
            }
        }
    }

    function _borrow(uint256 _principalAmount) internal {
        uint256 bidId = nextBidId++;
        _tellerV2.submitBid(address(principalToken), 0, _principalAmount, 5000000, 800, "", borrower);

        vm.prank(address(_smartCommitmentForwarder));
        ILenderPool(_pool()).acceptFundsForAcceptBid(
            borrower,
            bidId,
            _principalAmount,
            _principalAmount * 10, // collateral is mocked by the override
            address(collateralToken),
            0,
            5000000,
            800
        );
    }

    /* ---------------- borrow cap (shared by V2 and V3) ---------------- */

    function test_cap_disabled_by_default() public {
        _borrow(1e17);
        _borrow(1e17);
        _borrow(1e17);
    }

    function test_cap_disabled_when_max_is_zero() public {
        _setBorrowLimits(0, 3600);
        _borrow(5e17);
    }

    function test_cap_disabled_when_window_is_zero() public {
        _setBorrowLimits(1, 0);
        _borrow(5e17);
    }

    function test_cap_under_and_at_limit() public {
        _setBorrowLimits(1000, 3600);

        _borrow(400);
        _borrow(600); // exactly at the cap

        (, uint128 borrowedInWindow, uint32 window, uint64 startedAt, ) = ILenderPool(_pool()).borrowLimits();
        assertEq(borrowedInWindow, 1000);
        assertEq(window, 3600);
        assertEq(startedAt, block.timestamp);
    }

    function test_cap_over_limit_reverts() public {
        _setBorrowLimits(1000, 3600);
        _borrow(600);

        uint256 bidId = nextBidId++;
        _tellerV2.submitBid(address(principalToken), 0, 401, 5000000, 800, "", borrower);

        vm.expectRevert(
            abi.encodeWithSelector(LenderCommitmentGroupGuards.BorrowCapExceeded.selector, 600, 401, 1000)
        );
        vm.prank(address(_smartCommitmentForwarder));
        ILenderPool(_pool()).acceptFundsForAcceptBid(
            borrower, bidId, 401, 4010, address(collateralToken), 0, 5000000, 800
        );
    }

    function test_cap_single_loan_over_limit_reverts() public {
        _setBorrowLimits(1000, 3600);

        uint256 bidId = nextBidId++;
        _tellerV2.submitBid(address(principalToken), 0, 1001, 5000000, 800, "", borrower);

        vm.expectRevert(
            abi.encodeWithSelector(LenderCommitmentGroupGuards.BorrowCapExceeded.selector, 0, 1001, 1000)
        );
        vm.prank(address(_smartCommitmentForwarder));
        ILenderPool(_pool()).acceptFundsForAcceptBid(
            borrower, bidId, 1001, 10010, address(collateralToken), 0, 5000000, 800
        );
    }

    function test_cap_window_rollover() public {
        _setBorrowLimits(1000, 3600);
        uint256 start = block.timestamp;

        _borrow(1000);

        // still inside the window
        vm.warp(start + 3599);
        uint256 bidId = nextBidId++;
        _tellerV2.submitBid(address(principalToken), 0, 1, 5000000, 800, "", borrower);
        vm.expectRevert(
            abi.encodeWithSelector(LenderCommitmentGroupGuards.BorrowCapExceeded.selector, 1000, 1, 1000)
        );
        vm.prank(address(_smartCommitmentForwarder));
        ILenderPool(_pool()).acceptFundsForAcceptBid(
            borrower, bidId, 1, 10, address(collateralToken), 0, 5000000, 800
        );

        // the window ends: the cap is available again
        vm.warp(start + 3600);
        _borrow(1000);

        (, uint128 borrowedInWindow, , uint64 startedAt, ) = ILenderPool(_pool()).borrowLimits();
        assertEq(borrowedInWindow, 1000);
        assertEq(startedAt, start + 3600);
    }

    function test_setBorrowLimits_access_and_event() public {
        vm.expectRevert(bytes("OO"));
        ILenderPool(_pool()).setBorrowLimits(1000, 3600);

        vm.expectEmit(true, true, true, true, _pool());
        emit BorrowLimitsSet(1000, 3600);
        _setBorrowLimits(1000, 3600);

        (uint128 maxPerWindow, , uint32 window, , ) = ILenderPool(_pool()).borrowLimits();
        assertEq(maxPerWindow, 1000);
        assertEq(window, 3600);
    }

    function test_setBorrowLimits_rejects_over_uint128() public {
        vm.expectRevert(bytes("MBW"));
        _setBorrowLimits(uint256(type(uint128).max) + 1, 3600);
    }

    /* ---------------- price deviation (shared by V2 and V3) ---------------- */

    function test_deviation_disabled_by_default() public {
        venue.setAvgTick(60, TICK_500_BPS);
        _borrow(1e17);
    }

    function test_deviation_passes_when_close() public {
        _setMaxPriceDeviationBps(200);
        venue.setAvgTick(60, TICK_100_BPS); // ~1% away from the 30 min TWAP
        _borrow(1e17);
    }

    function test_deviation_reverts_when_far() public {
        _setMaxPriceDeviationBps(200);
        venue.setAvgTick(60, TICK_500_BPS); // ~5% away from the 30 min TWAP

        uint256 bidId = nextBidId++;
        _tellerV2.submitBid(address(principalToken), 0, 1e17, 5000000, 800, "", borrower);

        vm.expectRevert(); // PriceDeviationTooHigh(twapPrice, shortWindowPrice, 200)
        vm.prank(address(_smartCommitmentForwarder));
        ILenderPool(_pool()).acceptFundsForAcceptBid(
            borrower, bidId, 1e17, 1e18, address(collateralToken), 0, 5000000, 800
        );
    }

    function test_deviation_reverts_when_far_below() public {
        _setMaxPriceDeviationBps(200);
        venue.setAvgTick(60, -TICK_500_BPS);

        uint256 bidId = nextBidId++;
        _tellerV2.submitBid(address(principalToken), 0, 1e17, 5000000, 800, "", borrower);

        vm.expectRevert();
        vm.prank(address(_smartCommitmentForwarder));
        ILenderPool(_pool()).acceptFundsForAcceptBid(
            borrower, bidId, 1e17, 1e18, address(collateralToken), 0, 5000000, 800
        );
    }

    function test_deviation_disabled_when_zero() public {
        _setMaxPriceDeviationBps(200);
        _setMaxPriceDeviationBps(0);
        venue.setAvgTick(60, TICK_500_BPS);
        _borrow(1e17);
    }

    function test_setMaxPriceDeviationBps_access_and_event() public {
        vm.expectRevert(bytes("OO"));
        ILenderPool(_pool()).setMaxPriceDeviationBps(100);

        vm.expectEmit(true, true, true, true, _pool());
        emit MaxPriceDeviationSet(100);
        _setMaxPriceDeviationBps(100);

        (, , , , uint16 bps) = ILenderPool(_pool()).borrowLimits();
        assertEq(bps, 100);
    }

    function test_setMaxPriceDeviationBps_rejects_over_100_percent() public {
        vm.expectRevert(bytes("MPD"));
        _setMaxPriceDeviationBps(10001);
    }

    function test_MIN_TWAP_INTERVAL_is_30_minutes() public {
        assertEq(ILenderPool(_pool()).MIN_TWAP_INTERVAL(), 1800);
    }

    event BorrowLimitsSet(uint256 maxBorrowPerWindow, uint32 borrowWindowSeconds);
    event MaxPriceDeviationSet(uint16 maxPriceDeviationBps);
}

interface ILenderPool {
    function acceptFundsForAcceptBid(
        address _borrower,
        uint256 _bidId,
        uint256 _principalAmount,
        uint256 _collateralAmount,
        address _collateralTokenAddress,
        uint256 _collateralTokenId,
        uint32 _loanDuration,
        uint16 _interestRate
    ) external;

    function borrowLimits()
        external
        view
        returns (uint128, uint128, uint32, uint64, uint16);

    function setBorrowLimits(uint256, uint32) external;

    function setMaxPriceDeviationBps(uint16) external;

    function MIN_TWAP_INTERVAL() external view returns (uint256);
}

contract LenderCommitmentGroup_Guards_V2_Test is GuardsTestBase {
    LenderCommitmentGroup_Pool_V2_Override pool;
    UniswapPricingHelper helper;

    event PriceRouteUpdated(bytes32 oldRouteHash, bytes32 newRouteHash);

    function setUp() public {
        _baseSetUp();
        helper = new UniswapPricingHelper();
        UniswapV3FactoryMock factory = new UniswapV3FactoryMock();

        pool = new LenderCommitmentGroup_Pool_V2_Override(
            address(_tellerV2),
            address(_smartCommitmentForwarder),
            address(factory),
            address(helper)
        );

        pool.initialize(_config(), _routes(address(venue), 1800));

        pool.set_mock_requiredCollateralAmount(1);
        pool.set_totalPrincipalTokensCommitted(1e24);
        principalToken.transfer(address(pool), 1e21);
    }

    function _pool() internal view override returns (address) {
        return address(pool);
    }

    function _config() internal view returns (ILenderCommitmentGroup_V2.CommitmentGroupConfig memory) {
        return ILenderCommitmentGroup_V2.CommitmentGroupConfig({
            principalTokenAddress: address(principalToken),
            collateralTokenAddress: address(collateralToken),
            marketId: 1,
            maxLoanDuration: 5000000,
            interestRateLowerBound: 0,
            interestRateUpperBound: 800,
            liquidityThresholdPercent: 10000,
            collateralRatio: 10000
        });
    }

    function _routes(address _venue, uint32 _twap)
        internal
        pure
        returns (IUniswapPricingLibrary.PoolRouteConfig[] memory routes)
    {
        routes = new IUniswapPricingLibrary.PoolRouteConfig[](1);
        routes[0] = IUniswapPricingLibrary.PoolRouteConfig({
            pool: _venue,
            zeroForOne: false,
            twapInterval: _twap,
            token0Decimals: 18,
            token1Decimals: 18
        });
    }

    function _twoHopRoutes(uint32 _twap0, uint32 _twap1)
        internal
        view
        returns (IUniswapPricingLibrary.PoolRouteConfig[] memory routes)
    {
        routes = new IUniswapPricingLibrary.PoolRouteConfig[](2);
        routes[0] = _routes(address(venue), _twap0)[0];
        routes[1] = _routes(address(venue2), _twap1)[0];
    }

    function _freshPool() internal returns (LenderCommitmentGroup_Pool_V2_Override) {
        return new LenderCommitmentGroup_Pool_V2_Override(
            address(_tellerV2),
            address(_smartCommitmentForwarder),
            address(0),
            address(helper)
        );
    }

    /* ---------------- floor on initialize ---------------- */

    function test_initialize_rejects_twap_below_floor() public {
        LenderCommitmentGroup_Pool_V2_Override p = _freshPool();
        IUniswapPricingLibrary.PoolRouteConfig[] memory routes = _routes(address(venue), 1799);
        ILenderCommitmentGroup_V2.CommitmentGroupConfig memory config = _config();

        vm.expectRevert(
            abi.encodeWithSelector(LenderCommitmentGroupGuards.TwapIntervalTooShort.selector, 1799, 1800)
        );
        p.initialize(config, routes);
    }

    function test_initialize_rejects_spot_price() public {
        LenderCommitmentGroup_Pool_V2_Override p = _freshPool();
        IUniswapPricingLibrary.PoolRouteConfig[] memory routes = _routes(address(venue), 0);
        ILenderCommitmentGroup_V2.CommitmentGroupConfig memory config = _config();

        vm.expectRevert(
            abi.encodeWithSelector(LenderCommitmentGroupGuards.TwapIntervalTooShort.selector, 0, 1800)
        );
        p.initialize(config, routes);
    }

    function test_initialize_rejects_short_second_hop() public {
        LenderCommitmentGroup_Pool_V2_Override p = _freshPool();
        IUniswapPricingLibrary.PoolRouteConfig[] memory routes = _twoHopRoutes(1800, 5);
        ILenderCommitmentGroup_V2.CommitmentGroupConfig memory config = _config();

        vm.expectRevert(
            abi.encodeWithSelector(LenderCommitmentGroupGuards.TwapIntervalTooShort.selector, 5, 1800)
        );
        p.initialize(config, routes);
    }

    function test_initialize_rejects_empty_route() public {
        LenderCommitmentGroup_Pool_V2_Override p = _freshPool();
        IUniswapPricingLibrary.PoolRouteConfig[] memory routes = new IUniswapPricingLibrary.PoolRouteConfig[](0);
        ILenderCommitmentGroup_V2.CommitmentGroupConfig memory config = _config();

        vm.expectRevert(bytes("PRL"));
        p.initialize(config, routes);
    }

    function test_initialize_accepts_floor() public {
        (address venuePool, , uint32 twap, , ) = pool.poolOracleRoutes(0);
        assertEq(venuePool, address(venue));
        assertEq(twap, 1800);
    }

    /* ---------------- setPriceRoute ---------------- */

    function test_setPriceRoute_only_protocol_owner() public {
        IUniswapPricingLibrary.PoolRouteConfig[] memory routes = _routes(address(venue2), 3600);

        vm.expectRevert(bytes("OO"));
        pool.setPriceRoute(routes);

        // the pool's own owner cannot change pricing either
        vm.prank(pool.owner());
        vm.expectRevert(bytes("OO"));
        pool.setPriceRoute(routes);
    }

    function test_setPriceRoute_replaces_routes_and_emits() public {
        IUniswapPricingLibrary.PoolRouteConfig[] memory oldRoutes = _routes(address(venue), 1800);
        IUniswapPricingLibrary.PoolRouteConfig[] memory newRoutes = _twoHopRoutes(3600, 1800);

        vm.expectEmit(true, true, true, true, address(pool));
        emit PriceRouteUpdated(keccak256(abi.encode(oldRoutes)), keccak256(abi.encode(newRoutes)));

        vm.prank(protocolOwner);
        pool.setPriceRoute(newRoutes);

        (address p0, , uint32 t0, , ) = pool.poolOracleRoutes(0);
        (address p1, , uint32 t1, , ) = pool.poolOracleRoutes(1);
        assertEq(p0, address(venue));
        assertEq(t0, 3600);
        assertEq(p1, address(venue2));
        assertEq(t1, 1800);

        // shrink back to one hop: the second entry is gone
        vm.prank(protocolOwner);
        pool.setPriceRoute(_routes(address(venue2), 1800));
        (address only, , , , ) = pool.poolOracleRoutes(0);
        assertEq(only, address(venue2));
        vm.expectRevert();
        pool.poolOracleRoutes(1);

        // pricing still works after the change
        _borrow(1e17);
    }

    function test_setPriceRoute_rejects_twap_below_floor() public {
        IUniswapPricingLibrary.PoolRouteConfig[] memory routes = _twoHopRoutes(1800, 1799);

        vm.prank(protocolOwner);
        vm.expectRevert(
            abi.encodeWithSelector(LenderCommitmentGroupGuards.TwapIntervalTooShort.selector, 1799, 1800)
        );
        pool.setPriceRoute(routes);

        (, , uint32 twap, , ) = pool.poolOracleRoutes(0);
        assertEq(twap, 1800, "route unchanged");
    }

    function test_setPriceRoute_rejects_bad_length() public {
        IUniswapPricingLibrary.PoolRouteConfig[] memory routes = new IUniswapPricingLibrary.PoolRouteConfig[](3);
        for (uint256 i = 0; i < 3; i++) routes[i] = _routes(address(venue), 1800)[0];

        vm.prank(protocolOwner);
        vm.expectRevert(bytes("PRL"));
        pool.setPriceRoute(routes);
    }

    function test_deviation_uses_every_hop() public {
        vm.prank(protocolOwner);
        pool.setPriceRoute(_twoHopRoutes(1800, 1800));
        _setMaxPriceDeviationBps(200);

        venue2.setAvgTick(60, TICK_500_BPS);

        uint256 bidId = nextBidId++;
        _tellerV2.submitBid(address(principalToken), 0, 1e17, 5000000, 800, "", borrower);
        vm.expectRevert();
        vm.prank(address(_smartCommitmentForwarder));
        pool.acceptFundsForAcceptBid(borrower, bidId, 1e17, 1e18, address(collateralToken), 0, 5000000, 800);
    }

    /* ---------------- withdraw delay (parity with the Base V2 implementation) ---------------- */

    function test_setWithdrawDelayTime() public {
        vm.expectRevert(bytes("OO"));
        pool.setWithdrawDelayTime(1209600);

        vm.prank(protocolOwner);
        pool.setWithdrawDelayTime(1209600);
        assertEq(pool.withdrawDelayTimeSeconds(), 1209600);

        vm.prank(protocolOwner);
        vm.expectRevert(bytes("WD"));
        pool.setWithdrawDelayTime(2592000);

        assertEq(pool.DEFAULT_WITHDRAW_DELAY_TIME_SECONDS(), 300);
        assertEq(pool.MAX_WITHDRAW_DELAY_TIME(), 2592000);
    }
}

contract LenderCommitmentGroup_Guards_V3_Test is GuardsTestBase {
    LenderCommitmentGroup_Pool_V3_Override pool;
    PriceAdapterUniswapV3 adapter;

    event PriceRouteUpdated(address indexed priceAdapter, bytes32 oldRouteHash, bytes32 newRouteHash);

    function setUp() public {
        _baseSetUp();
        adapter = new PriceAdapterUniswapV3();

        pool = new LenderCommitmentGroup_Pool_V3_Override(address(_tellerV2), address(_smartCommitmentForwarder));
        pool.initialize(_config(), address(adapter), _route(address(venue), 1800));

        pool.set_mock_requiredCollateralAmount(1);
        pool.set_totalPrincipalTokensCommitted(1e24);
        principalToken.transfer(address(pool), 1e21);
    }

    function _pool() internal view override returns (address) {
        return address(pool);
    }

    function _config() internal view returns (ILenderCommitmentGroup_V3.CommitmentGroupConfig memory) {
        return ILenderCommitmentGroup_V3.CommitmentGroupConfig({
            principalTokenAddress: address(principalToken),
            collateralTokenAddress: address(collateralToken),
            marketId: 1,
            maxLoanDuration: 5000000,
            interestRateLowerBound: 0,
            interestRateUpperBound: 800,
            liquidityThresholdPercent: 10000,
            collateralRatio: 10000
        });
    }

    function _hops(address _venue, uint32 _twap) internal pure returns (PriceAdapterUniswapV3.PoolRoute[] memory hops) {
        hops = new PriceAdapterUniswapV3.PoolRoute[](1);
        hops[0] = PriceAdapterUniswapV3.PoolRoute({
            pool: _venue,
            zeroForOne: false,
            twapInterval: _twap,
            token0Decimals: 18,
            token1Decimals: 18
        });
    }

    function _route(address _venue, uint32 _twap) internal pure returns (bytes memory) {
        return abi.encode(_hops(_venue, _twap));
    }

    function _twoHopRoute(uint32 _twap0, uint32 _twap1) internal view returns (bytes memory) {
        PriceAdapterUniswapV3.PoolRoute[] memory hops = new PriceAdapterUniswapV3.PoolRoute[](2);
        hops[0] = _hops(address(venue), _twap0)[0];
        hops[1] = _hops(address(venue2), _twap1)[0];
        return abi.encode(hops);
    }

    function _freshPool() internal returns (LenderCommitmentGroup_Pool_V3_Override) {
        return new LenderCommitmentGroup_Pool_V3_Override(address(_tellerV2), address(_smartCommitmentForwarder));
    }

    /* ---------------- floor on initialize ---------------- */

    function test_initialize_rejects_twap_below_floor() public {
        LenderCommitmentGroup_Pool_V3_Override p = _freshPool();
        bytes memory route = _route(address(venue), 5);
        ILenderCommitmentGroup_V3.CommitmentGroupConfig memory config = _config();

        vm.expectRevert(
            abi.encodeWithSelector(LenderCommitmentGroupGuards.TwapIntervalTooShort.selector, 5, 1800)
        );
        p.initialize(config, address(adapter), route);
    }

    function test_initialize_rejects_short_second_hop() public {
        LenderCommitmentGroup_Pool_V3_Override p = _freshPool();
        bytes memory route = _twoHopRoute(1800, 0);
        ILenderCommitmentGroup_V3.CommitmentGroupConfig memory config = _config();

        vm.expectRevert(
            abi.encodeWithSelector(LenderCommitmentGroupGuards.TwapIntervalTooShort.selector, 0, 1800)
        );
        p.initialize(config, address(adapter), route);
    }

    function test_initialize_rejects_empty_route() public {
        LenderCommitmentGroup_Pool_V3_Override p = _freshPool();
        bytes memory route = abi.encode(new PriceAdapterUniswapV3.PoolRoute[](0));
        ILenderCommitmentGroup_V3.CommitmentGroupConfig memory config = _config();

        vm.expectRevert(bytes("PRL"));
        p.initialize(config, address(adapter), route);
    }

    function test_initialize_registers_route_and_short_window_route() public {
        bytes memory route = _route(address(venue), 1800);
        bytes memory shortRoute = _route(address(venue), 60);

        assertEq(pool.priceAdapter(), address(adapter));
        assertEq(pool.priceRouteHash(), keccak256(route));
        assertEq(pool.shortWindowPriceRouteHash(), keccak256(shortRoute));
        assertEq(adapter.priceRoutes(keccak256(shortRoute)), shortRoute);
    }

    /* ---------------- setPriceRoute ---------------- */

    function test_setPriceRoute_only_protocol_owner() public {
        bytes memory route = _route(address(venue2), 3600);
        address a = address(adapter);

        vm.expectRevert(bytes("OO"));
        pool.setPriceRoute(a, route);

        // the pool's own owner cannot change pricing either
        vm.prank(pool.owner());
        vm.expectRevert(bytes("OO"));
        pool.setPriceRoute(a, route);
    }

    function test_setPriceRoute_replaces_route_and_emits() public {
        bytes32 oldHash = pool.priceRouteHash();
        bytes memory newRoute = _twoHopRoute(3600, 1800);
        PriceAdapterUniswapV3 newAdapter = new PriceAdapterUniswapV3();

        vm.expectEmit(true, true, true, true, address(pool));
        emit PriceRouteUpdated(address(newAdapter), oldHash, keccak256(newRoute));

        vm.prank(protocolOwner);
        pool.setPriceRoute(address(newAdapter), newRoute);

        assertEq(pool.priceAdapter(), address(newAdapter));
        assertEq(pool.priceRouteHash(), keccak256(newRoute));
        assertEq(pool.shortWindowPriceRouteHash(), keccak256(_twoHopRoute(60, 60)));

        // pricing still works after the change
        _borrow(1e17);
    }

    function test_setPriceRoute_rejects_twap_below_floor() public {
        bytes32 oldHash = pool.priceRouteHash();
        bytes memory route = _twoHopRoute(1800, 1799);
        address a = address(adapter);

        vm.prank(protocolOwner);
        vm.expectRevert(
            abi.encodeWithSelector(LenderCommitmentGroupGuards.TwapIntervalTooShort.selector, 1799, 1800)
        );
        pool.setPriceRoute(a, route);

        assertEq(pool.priceRouteHash(), oldHash, "route unchanged");
    }

    function test_setPriceRoute_rejects_zero_adapter() public {
        bytes memory route = _route(address(venue), 1800);

        vm.prank(protocolOwner);
        vm.expectRevert(bytes("PA"));
        pool.setPriceRoute(address(0), route);
    }

    function test_deviation_uses_every_hop() public {
        vm.prank(protocolOwner);
        pool.setPriceRoute(address(adapter), _twoHopRoute(1800, 1800));
        _setMaxPriceDeviationBps(200);

        venue2.setAvgTick(60, -TICK_500_BPS);

        uint256 bidId = nextBidId++;
        _tellerV2.submitBid(address(principalToken), 0, 1e17, 5000000, 800, "", borrower);
        vm.expectRevert();
        vm.prank(address(_smartCommitmentForwarder));
        pool.acceptFundsForAcceptBid(borrower, bidId, 1e17, 1e18, address(collateralToken), 0, 5000000, 800);
    }

    function test_setMaxPriceDeviationBps_needs_short_window_route() public {
        // a pool initialized by an older implementation has no short-window route
        pool.force_set_shortWindowPriceRouteHash(bytes32(0));

        vm.prank(protocolOwner);
        vm.expectRevert(bytes("SRH"));
        pool.setMaxPriceDeviationBps(200);

        // disabling is always allowed
        _setMaxPriceDeviationBps(0);

        // setPriceRoute registers it
        vm.prank(protocolOwner);
        pool.setPriceRoute(address(adapter), _route(address(venue), 1800));
        _setMaxPriceDeviationBps(200);
    }
}

/**
 * Why the deviation check uses a 60s TWAP and not twapInterval 0: on PancakeSwap V3 a spot read
 * through the adapter reverts, because slot0's feeProtocol (uint32) does not decode as uint8.
 */
contract PriceAdapter_PancakeSpot_Test is Testable {
    function test_pancake_spot_reverts_but_short_twap_works() public {
        PriceAdapterUniswapV3 adapter = new PriceAdapterUniswapV3();
        PancakeV3VenueMock pancake = new PancakeV3VenueMock();

        PriceAdapterUniswapV3.PoolRoute[] memory hops = new PriceAdapterUniswapV3.PoolRoute[](1);
        hops[0] = PriceAdapterUniswapV3.PoolRoute({
            pool: address(pancake),
            zeroForOne: true,
            twapInterval: 0,
            token0Decimals: 18,
            token1Decimals: 18
        });
        bytes32 spotHash = adapter.registerPriceRoute(abi.encode(hops));

        hops[0].twapInterval = 60;
        bytes32 shortHash = adapter.registerPriceRoute(abi.encode(hops));

        vm.expectRevert();
        adapter.getPriceRatioQ96(spotHash);

        assertEq(adapter.getPriceRatioQ96(shortHash), 2**96);
    }
}
