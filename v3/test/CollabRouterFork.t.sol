// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test, console} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {CollabRouter} from "../src/CollabRouter.sol";
import {RouteLib} from "../src/libraries/RouteLib.sol";
import {Routes} from "../script/Routes.sol";
import {MockB20} from "./TreasuryV3Fork.t.sol";

interface ITurboCollab {
    function burn(uint256 partnerId, bool tusd, uint256 amount, address target, bytes calldata data, uint256 minOut)
        external
        returns (uint256);
    function setSwapTarget(address target, bool allowed) external;
    function owner() external view returns (address);
    function books(uint256)
        external
        view
        returns (uint256, uint256, uint256, uint256, uint256, uint256, uint256, uint256, uint256);
}

/// @dev The collab burns for every project through CollabRouter: DGUY, DCAT (crosses Uniswap V3 and Slipstream)
///      and IPOD (Slipstream, then V4 with a hook). Run on a Base fork with the B20 tokens mocked.
contract CollabRouterForkTest is Test {
    address constant USDC = Routes.USDC;
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;
    address constant POOL_MANAGER = 0x498581fF718922c3f8e6A244956aF099B2652b2b;
    address constant UR = 0x6fF5693b99212Da76ad316178A184AB56D299b43;
    address constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    /// the TEST collab already on Base, with the DCAT and IPOD halves still booked
    ITurboCollab constant COLLAB = ITurboCollab(0xdF102a587d9D2cbD8b8ae995410439eB8882a4b7);

    /// @dev the block right before the TEST collab's own burns of the DCAT and IPOD halves (Dec 15, 2026: txs
    ///      0xf25f2d27… and 0xe22b896e…): the burn tests run there, so they never depend on what is booked today
    uint256 constant BEFORE_BURNS = 70_839_812;

    CollabRouter r;
    bool forked;
    string url;

    function setUp() public {
        url = vm.envOr("BASE_RPC_URL", string(""));
        if (bytes(url).length == 0) return;
        uint256 blk = vm.envOr("FORK_BLOCK", uint256(0));
        _forkAt(blk);
        forked = true;
    }

    /// @dev a fork at `blk` (0 = latest), the B20 tokens mocked there and a fresh router
    function _forkAt(uint256 blk) internal {
        if (blk == 0) vm.createSelectFork(url);
        else vm.createSelectFork(url, blk);
        address[] memory amzn = new address[](2);
        amzn[0] = Routes.POOL_USDC_AMZNC;
        amzn[1] = Routes.POOL_AMZNC_DGUY;
        _mockB20(Routes.AMZNC, amzn);
        address[] memory aapl = new address[](2);
        aapl[0] = Routes.POOL_USDC_AAPLC;
        aapl[1] = POOL_MANAGER;
        _mockB20(Routes.AAPLC, aapl);
        r = new CollabRouter(Routes.WETH, UR, PERMIT2);
    }

    /// the treasury's buy route without its first hop (WETH → USDC): from USDC
    function _fromUsdc(RouteLib.Hop[] memory h) internal pure returns (RouteLib.Hop[] memory o) {
        o = new RouteLib.Hop[](h.length - 1);
        for (uint256 i = 1; i < h.length; ++i) o[i - 1] = h[i];
    }

    function _direct(RouteLib.Hop[] memory hops, address token, string memory name) internal {
        address user = makeAddr("user");
        deal(USDC, user, 5e6);
        vm.startPrank(user);
        IERC20(USDC).approve(address(r), 5e6);
        uint256 out = r.swap(USDC, 5e6, _fromUsdc(hops), user, 1);
        vm.stopPrank();
        assertEq(IERC20(token).balanceOf(user), out);
        assertEq(IERC20(USDC).balanceOf(address(r)), 0);
        assertEq(IERC20(token).balanceOf(address(r)), 0);
        console.log(name, "for 5 USDC:", out);
    }

    function test_direct_dguy() public {
        if (forked) _direct(Routes.dguy(), Routes.DGUY, "DGUY");
    }

    function test_direct_dcat() public {
        if (forked) _direct(Routes.dcat(), Routes.DCAT, "DCAT");
    }

    function test_direct_ipod() public {
        if (forked) _direct(Routes.ipod(), Routes.IPOD, "IPOD");
    }

    function _collabBurn(uint256 pid, RouteLib.Hop[] memory hops, address token) internal {
        _forkAt(BEFORE_BURNS);
        (uint256 booked,,,,,, uint256 burnedBefore,,) = COLLAB.books(pid);
        assertGt(booked, 0, "nothing booked");
        uint256 deadBefore = IERC20(token).balanceOf(DEAD);
        vm.prank(COLLAB.owner());
        COLLAB.setSwapTarget(address(r), true);
        bytes memory data = abi.encodeCall(CollabRouter.swap, (USDC, booked, _fromUsdc(hops), address(COLLAB), 1));
        vm.prank(COLLAB.owner());
        uint256 got = COLLAB.burn(pid, false, booked, address(r), data, 1);
        (uint256 left,,,,,, uint256 burnedAfter,,) = COLLAB.books(pid);
        assertEq(left, 0);
        assertEq(burnedAfter - burnedBefore, got);
        assertEq(IERC20(token).balanceOf(DEAD) - deadBefore, got);
        console.log("collab burned for project", pid, got);
    }

    function test_collab_burns_dcat() public {
        if (forked) _collabBurn(1, Routes.dcat(), Routes.DCAT);
    }

    function test_collab_burns_ipod() public {
        if (forked) _collabBurn(2, Routes.ipod(), Routes.IPOD);
    }

    function test_only_the_pool_can_be_paid() public {
        if (!forked) return;
        vm.expectRevert(CollabRouter.NotPool.selector);
        r.uniswapV3SwapCallback(1, 0, abi.encode(USDC));
    }

    function _mockB20(address token, address[] memory holders) internal {
        uint256[] memory bals = new uint256[](holders.length);
        for (uint256 i; i < holders.length; ++i) bals[i] = _real(token, abi.encodeWithSignature("balanceOf(address)", holders[i]));
        uint256 supply = _real(token, abi.encodeWithSignature("totalSupply()"));
        uint8 dec = uint8(_real(token, abi.encodeWithSignature("decimals()")));
        vm.etch(token, type(MockB20).runtimeCode);
        MockB20(token).__init(supply, dec);
        for (uint256 i; i < holders.length; ++i) MockB20(token).__set(holders[i], bals[i]);
    }

    function _real(address to, bytes memory data) internal returns (uint256) {
        // block numbers go as hex without leading zeros
        string memory p = string.concat('[{"to":"', vm.toString(to), '","data":"', vm.toString(data), '"},"', _hex(block.number), '"]');
        return abi.decode(vm.rpc("eth_call", p), (uint256));
    }

    function _hex(uint256 v) internal pure returns (string memory) {
        bytes memory d = "0123456789abcdef";
        bytes memory b = new bytes(64);
        uint256 n;
        while (v > 0) {
            b[n++] = d[v & 15];
            v >>= 4;
        }
        bytes memory o = new bytes(n + 2);
        o[0] = "0";
        o[1] = "x";
        for (uint256 i; i < n; ++i) o[i + 2] = b[n - 1 - i];
        return string(o);
    }
}
