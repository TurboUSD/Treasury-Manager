// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test, console} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TreasuryManagerV3} from "../src/TreasuryManagerV3.sol";
import {RouteLib} from "../src/libraries/RouteLib.sol";
import {Routes} from "../script/Routes.sol";
import {McapGateLib} from "../src/libraries/McapGateLib.sol";

/// @dev Base's B20 tokens (tokenized stocks, BLUECHIP, Basecat) have code 0xef that only Base's own client runs,
///      so in a fork each one is replaced by this plain ERC20 holding the real balances of the pools that trade it
///      (read from Base itself with eth_call). Everything else is Base as it is: pools, hooks, routers.
contract MockB20 {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalSupply;
    uint8 public decimals;

    function __set(address a, uint256 v) external {
        balanceOf[a] = v;
    }

    function __init(uint256 s, uint8 d) external {
        totalSupply = s;
        decimals = d;
    }

    function approve(address s, uint256 v) external returns (bool) {
        allowance[msg.sender][s] = v;
        return true;
    }

    function transfer(address to, uint256 v) external returns (bool) {
        balanceOf[msg.sender] -= v;
        balanceOf[to] += v;
        return true;
    }

    function transferFrom(address f, address to, uint256 v) external returns (bool) {
        uint256 a = allowance[f][msg.sender];
        if (a != type(uint256).max) allowance[f][msg.sender] = a - v;
        balanceOf[f] -= v;
        balanceOf[to] += v;
        return true;
    }
}

interface IOld {
    function authorizedOperator() external view returns (address);
}

contract TreasuryV3ForkTest is Test {
    address constant WETH = Routes.WETH;
    address constant USDC = Routes.USDC;
    address constant TUSD = 0x3d5e487B21E0569048c4D1A60E98C36e1B09DB07;
    address constant POOL_MANAGER = 0x498581fF718922c3f8e6A244956aF099B2652b2b;

    TreasuryManagerV3 t;
    address owner = makeAddr("owner");
    address operator = makeAddr("operator");
    address collab = makeAddr("collab");
    address[6] tokens = [Routes.DGUY, Routes.DCAT, Routes.BLUECHIP, Routes.BASECAT, Routes.TEMU, Routes.IPOD];
    string[6] names = ["DGUY", "DCAT", "BLUECHIP", "BASECAT", "TEMU", "IPOD"];
    bool forked;

    function setUp() public {
        string memory url = vm.envOr("BASE_RPC_URL", string(""));
        if (bytes(url).length == 0) return;
        // BASE_FORK_BLOCK pins the fork a few blocks back when the public RPC lags ("block not found")
        uint256 at = vm.envOr("BASE_FORK_BLOCK", uint256(0));
        if (at != 0) vm.createSelectFork(url, at);
        else vm.createSelectFork(url);
        forked = true;

        address[] memory amzn = new address[](2);
        amzn[0] = Routes.POOL_USDC_AMZNC;
        amzn[1] = Routes.POOL_AMZNC_DGUY;
        _mockB20(Routes.AMZNC, amzn);
        address[] memory nvda = new address[](2);
        nvda[0] = Routes.POOL_WETH_NVDAC;
        nvda[1] = POOL_MANAGER;
        _mockB20(Routes.NVDAC, nvda);
        address[] memory mu = new address[](2);
        mu[0] = Routes.POOL_USDC_MUC;
        mu[1] = POOL_MANAGER;
        _mockB20(Routes.MUC, mu);
        address[] memory blue = new address[](2);
        blue[0] = POOL_MANAGER;
        blue[1] = Routes.HOOK_BLUECHIP;
        _mockB20(Routes.BLUECHIP, blue);
        address[] memory cat = new address[](2);
        cat[0] = POOL_MANAGER;
        cat[1] = Routes.HOOK_BASECAT;
        _mockB20(Routes.BASECAT, cat);
        address[] memory aapl = new address[](2);
        aapl[0] = Routes.POOL_USDC_AAPLC;
        aapl[1] = POOL_MANAGER;
        _mockB20(Routes.AAPLC, aapl);

        t = new TreasuryManagerV3(owner);
        vm.startPrank(owner);
        t.addStrategicRoute(Routes.DGUY, Routes.dguy(), 0, 0, 500);
        t.addStrategicRoute(Routes.DCAT, Routes.dcat(), 0, 0, 500);
        t.addStrategicRoute(Routes.BLUECHIP, Routes.bluechip(), 0, 0, 500);
        t.addStrategicRoute(Routes.BASECAT, Routes.basecat(), 0, 0, 500);
        t.addStrategicRoute(Routes.TEMU, Routes.temu(), 0, 0, 500);
        t.addStrategicRoute(Routes.IPOD, Routes.ipod(), 0, 0, 500);
        t.setOperator(operator);
        vm.stopPrank();
        deal(WETH, address(t), 5 ether);
    }

    function _mockB20(address token, address[] memory holders) internal {
        string memory blk = vm.toString(abi.encodePacked(bytes32(block.number)));
        uint256[] memory bals = new uint256[](holders.length);
        for (uint256 i; i < holders.length; ++i) {
            bals[i] = _realUint(token, abi.encodeWithSignature("balanceOf(address)", holders[i]), blk);
        }
        uint256 supply = _realUint(token, abi.encodeWithSignature("totalSupply()"), blk);
        uint8 dec = uint8(_realUint(token, abi.encodeWithSignature("decimals()"), blk));
        vm.etch(token, type(MockB20).runtimeCode);
        MockB20(token).__init(supply, dec);
        for (uint256 i; i < holders.length; ++i) {
            MockB20(token).__set(holders[i], bals[i]);
        }
    }

    function _realUint(address to, bytes memory data, string memory blk) internal returns (uint256) {
        string memory params = string.concat(
            '[{"to":"', vm.toString(to), '","data":"', vm.toString(data), '"},"', _trimHex(blk), '"]'
        );
        return abi.decode(vm.rpc("eth_call", params), (uint256));
    }

    /// @dev 0x000…0abc → 0xabc (block numbers in JSON-RPC have no leading zeros)
    function _trimHex(string memory h) internal pure returns (string memory) {
        bytes memory b = bytes(h);
        uint256 i = 2;
        while (i < b.length - 1 && b[i] == "0") i++;
        bytes memory o = new bytes(b.length - i + 2);
        o[0] = "0";
        o[1] = "x";
        for (uint256 j = i; j < b.length; ++j) o[j - i + 2] = b[j];
        return string(o);
    }

    // ─────────────────────────── tests ───────────────────────────

    function test_routes_registered_with_prices() public {
        if (!forked) return;
        assertEq(t.knownTokenCount(), 9);
        for (uint256 i; i < 6; ++i) {
            (bool enabled,,,,,,,,,,,,,,,,,,,,,,) = t.strategicTokens(tokens[i]);
            assertTrue(enabled);
            assertTrue(t.isRouted(tokens[i]));
            (uint256 p, uint256 mc) = t.routedPriceUsd(tokens[i]);
            console.log(names[i]);
            console.log("  price USD x1e18 / mcap USD:", p, mc / 1e18);
            assertGt(p, 0);
        }
    }

    /// @dev the owner buys 0.01 ETH of each; the quote and the real fill are compared (this is how the V4 hooks'
    ///      own fees were measured for Routes.HOOK_FEE_*)
    function test_owner_buys_every_route() public {
        if (!forked) return;
        for (uint256 i; i < 6; ++i) {
            uint256 q = t.quoteRoute(tokens[i], 0.01 ether, true);
            uint256 w0 = IERC20(WETH).balanceOf(address(t));
            vm.prank(owner);
            t.buyStrategicToken(tokens[i], 0.01 ether);
            uint256 got = IERC20(tokens[i]).balanceOf(address(t));
            assertEq(w0 - IERC20(WETH).balanceOf(address(t)), 0.01 ether, "exactly the WETH asked");
            assertGt(got, 0);
            console.log(names[i]);
            console.log("  quoted / received / received vs quote (bps):", q, got, got * 10000 / q);
            (,,,,,,,,,,,,, uint256 tracked,,,,,,,,,) = t.strategicTokens(tokens[i]);
            assertEq(tracked, got);
        }
        // nothing left anywhere it should not be
        assertEq(IERC20(USDC).balanceOf(address(t)), 0);
        assertEq(IERC20(Routes.AMZNC).balanceOf(address(t)), 0);
        assertEq(IERC20(Routes.NVDAC).balanceOf(address(t)), 0);
        assertEq(IERC20(Routes.MUC).balanceOf(address(t)), 0);
        assertEq(IERC20(Routes.AAPLC).balanceOf(address(t)), 0);
        assertEq(address(t).balance, 0);
    }

    /// @dev the operator (AMI) buys with WETH the collab sent, inside its caps and the route's slippage floor
    function test_operator_buys_with_collab_weth() public {
        if (!forked) return;
        deal(WETH, collab, 0.06 ether);
        vm.prank(collab);
        IERC20(WETH).transfer(address(t), 0.06 ether);
        uint256 ts = block.timestamp;
        for (uint256 i; i < 6; ++i) {
            ts += 61 minutes;
            vm.warp(ts);
            uint256 g = gasleft();
            vm.prank(operator);
            t.buyStrategicToken(tokens[i], 0.01 ether);
            console.log(names[i], "operator buy gas:", g - gasleft());
            assertGt(IERC20(tokens[i]).balanceOf(address(t)), 0);
        }
    }

    function test_operator_caps_and_cooldown() public {
        if (!forked) return;
        vm.prank(operator);
        vm.expectRevert();
        t.buyStrategicToken(Routes.DGUY, 0.6 ether); // over 0.5 per action
        vm.prank(operator);
        t.buyStrategicToken(Routes.DGUY, 0.01 ether);
        vm.prank(operator);
        vm.expectRevert();
        t.buyStrategicToken(Routes.DCAT, 0.01 ether); // cooldown
    }

    /// @dev selling back: owner rebalance sells along the route in reverse, 75% → ₸USD kept, 25% → USDC to owner
    function test_owner_rebalance_every_route() public {
        if (!forked) return;
        for (uint256 i; i < 6; ++i) {
            vm.prank(owner);
            t.buyStrategicToken(tokens[i], 0.02 ether);
            uint256 bal = IERC20(tokens[i]).balanceOf(address(t));
            uint256 tusd0 = IERC20(TUSD).balanceOf(address(t));
            uint256 usdc0 = IERC20(USDC).balanceOf(owner);
            uint256 qWeth = t.quoteRoute(tokens[i], bal / 2, false);
            uint256 g = gasleft();
            vm.prank(owner);
            t.rebalanceStrategicToken(tokens[i], bal / 2);
            g -= gasleft();
            assertEq(IERC20(tokens[i]).balanceOf(address(t)), bal - bal / 2);
            assertGt(IERC20(TUSD).balanceOf(address(t)), tusd0, "TUSD bought");
            assertGt(IERC20(USDC).balanceOf(owner), usdc0, "USDC to owner");
            console.log(names[i]);
            console.log("  sell quote WETH / rebalance gas:", qWeth, g);
        }
        assertEq(IERC20(Routes.AMZNC).balanceOf(address(t)), 0);
        assertEq(address(t).balance, 0);
    }

    /// @dev the operator may not sell routed tokens before they unlock (ROI 10x or $100M mcap)
    function test_operator_cannot_sell_locked() public {
        if (!forked) return;
        vm.prank(owner);
        t.buyStrategicToken(Routes.DGUY, 0.01 ether);
        uint256 bal = IERC20(Routes.DGUY).balanceOf(address(t));
        vm.prank(operator);
        vm.expectRevert();
        t.rebalanceStrategicToken(Routes.DGUY, bal / 100);
    }

    function test_callback_only_from_the_pool_in_use() public {
        if (!forked) return;
        vm.expectRevert(TreasuryManagerV3.NotAuthorized.selector);
        t.uniswapV3SwapCallback(1, 0, abi.encode(WETH));
        vm.prank(Routes.POOL_WETH_USDC);
        vm.expectRevert(TreasuryManagerV3.NotAuthorized.selector);
        t.uniswapV3SwapCallback(1 ether, 0, abi.encode(WETH));
    }

    function test_bad_routes_rejected() public {
        if (!forked) return;
        address fake = makeAddr("fake");
        RouteLib.Hop[] memory h = Routes.dguy();
        h[2].tokenOut = fake; // pool does not trade it
        vm.prank(owner);
        vm.expectRevert();
        t.addStrategicRoute(fake, h, 0, 0, 500);

        h = Routes.dguy();
        vm.prank(owner);
        vm.expectRevert(TreasuryManagerV3.TokenAlreadyAdded.selector);
        t.addStrategicRoute(Routes.DGUY, h, 0, 0, 500);

        RouteLib.Hop[] memory w = new RouteLib.Hop[](1);
        w[0] = Routes.v4(Routes.TEMU, 0, 60, Routes.HOOK_TEMU, false, 0); // no such pool
        vm.prank(owner);
        vm.expectRevert();
        t.addStrategicRoute(Routes.TEMU, w, 0, 0, 500);

        vm.prank(operator);
        vm.expectRevert();
        t.addStrategicRoute(fake, Routes.dguy(), 0, 0, 500);
    }

    /// @dev v2 behaviour untouched: WETH buyback into ₸USD and burn
    function test_v2_buyback_and_burn_still_work() public {
        if (!forked) return;
        vm.prank(owner);
        t.buybackWETH(0.01 ether);
        uint256 tusd = IERC20(TUSD).balanceOf(address(t));
        assertGt(tusd, 0);
        vm.prank(owner);
        t.burnTUSD(tusd);
        assertEq(IERC20(TUSD).balanceOf(address(t)), 0);
    }

    function test_ownership_two_step_and_no_renounce() public {
        if (!forked) return;
        address safe = makeAddr("safe");
        vm.prank(owner);
        t.transferOwnership(safe);
        assertEq(t.owner(), owner);
        vm.prank(safe);
        t.acceptOwnership();
        assertEq(t.owner(), safe);
        vm.prank(safe);
        vm.expectRevert();
        t.renounceOwnership();
    }

    // ─────────────────────────── v3.1: real supply, $100M gate ───────────────────────────

    function _gate(address token) internal view returns (McapGateLib.Status memory) {
        return abi.decode(t.marketCapGate(token), (McapGateLib.Status));
    }

    /// @dev circulating = totalSupply - dead - address(0), never counting a burn twice
    function test_circulating_supply_takes_off_dead() public {
        if (!forked) return;
        address dead = 0x000000000000000000000000000000000000dEaD;
        uint256 s = IERC20(TUSD).totalSupply();
        uint256 c = RouteLib.circulatingSupply(TUSD);
        assertEq(c, s - IERC20(TUSD).balanceOf(dead) - IERC20(TUSD).balanceOf(address(0)));
        console.log("TUSD circulating (whole tokens):", c / 1e18);
        assertLt(c, 100_000_000_000e18);
    }

    /// @dev every known token, routed or single-pool, gets a market cap from its own supply
    function test_market_caps_from_real_supply() public {
        if (!forked) return;
        address[] memory all = t.getKnownTokens();
        for (uint256 i; i < all.length; ++i) {
            (bool enabled,,,,,,,,,,,,,,,,,,,,,,) = t.strategicTokens(all[i]);
            if (!enabled) continue;
            McapGateLib.Status memory g = _gate(all[i]);
            console.log(vm.toString(all[i]), "mcap USD:", g.marketCapUsd / 1e18);
            assertGt(g.marketCapUsd, 0);
            assertLt(g.marketCapUsd, 1e12 * 1e18, "no absurd market cap");
            assertFalse(g.open);
        }
    }

    /// @dev 180 days without AMI: the fallback window is open, but DGUY is under $100M, so the sale is refused
    function test_permissionless_needs_the_gate() public {
        if (!forked) return;
        vm.prank(owner);
        t.buyStrategicToken(Routes.DGUY, 0.05 ether);
        uint256 bal = IERC20(Routes.DGUY).balanceOf(address(t));
        vm.warp(block.timestamp + 181 days);
        vm.roll(block.number + 1);
        t.pokeMarketCap(Routes.DGUY);
        vm.expectRevert(TreasuryManagerV3.MarketCapGateClosed.selector);
        t.permissionlessRebalanceStrategicToken(Routes.DGUY, bal / 100);
    }

    /// @dev the same, with DGUY's supply made 10,000x bigger so its market cap clears $100M: four readings 12h
    ///      apart open the gate, the sale goes through in a later block, and a reading below $100M shuts it again
    function test_permissionless_after_the_gate_opens() public {
        if (!forked) return;
        vm.prank(owner);
        t.buyStrategicToken(Routes.DGUY, 0.05 ether);
        uint256 bal = IERC20(Routes.DGUY).balanceOf(address(t));
        uint256 ts = block.timestamp + 181 days;
        // block number and time kept in locals: with via_ir the test's own block.number reads can be cached
        uint256 bn = block.number;
        vm.mockCall(Routes.DGUY, abi.encodeWithSelector(IERC20.totalSupply.selector), abi.encode(IERC20(Routes.DGUY).totalSupply() * 10_000));
        for (uint256 i; i < 4; ++i) {
            vm.warp(ts + i * 12 hours);
            vm.roll(++bn);
            vm.prank(makeAddr("anyone"));
            t.pokeMarketCap(Routes.DGUY);
        }
        McapGateLib.Status memory g = _gate(Routes.DGUY);
        console.log("DGUY mocked mcap USD:", g.marketCapUsd / 1e18);
        assertEq(g.streak, 4);
        assertFalse(g.open, "not in the block of the last reading");
        vm.expectRevert(TreasuryManagerV3.MarketCapGateClosed.selector);
        t.permissionlessRebalanceStrategicToken(Routes.DGUY, bal / 100);

        vm.roll(++bn);
        assertTrue(_gate(Routes.DGUY).open);
        uint256 tusd0 = IERC20(TUSD).balanceOf(address(t));
        vm.prank(makeAddr("anyone"));
        t.permissionlessRebalanceStrategicToken(Routes.DGUY, bal / 100);
        assertGt(IERC20(TUSD).balanceOf(address(t)), tusd0, "TUSD bought");

        // the real supply again: an honest reading under $100M shuts the gate
        vm.clearMockedCalls();
        vm.warp(ts + 37 hours);
        vm.roll(++bn);
        t.pokeMarketCap(Routes.DGUY);
        assertEq(_gate(Routes.DGUY).streak, 0);
        assertFalse(_gate(Routes.DGUY).open);
    }
}
