// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IUniversalRouter} from "../interfaces/IUniversalRouter.sol";
import {IPermit2} from "../interfaces/IPermit2.sol";
import {IStateView} from "../interfaces/IStateView.sol";
import {ICLPool} from "../interfaces/ICLPool.sol";
import {IUniswapV3Pool} from "../interfaces/IUniswapV3Pool.sol";
import {FullMath} from "./FullMath.sol";
import {SwapLib} from "./SwapLib.sol";

interface IWETH9 {
    function deposit() external payable;
    function withdraw(uint256) external;
}

/// @title RouteLib: multi-hop routes for strategic tokens that do not trade directly against WETH
/// @notice A route is the path a strategic token is BOUGHT on, starting from WETH; it is sold on the same pools
///         in reverse. Each hop is either:
///           - CL: any Uniswap-V3-style concentrated liquidity pool (Uniswap V3, Aerodrome Slipstream), swapped
///             directly against the pool (the treasury answers the pool's uniswapV3SwapCallback), or
///           - V4: a Uniswap V4 pool, swapped through the Universal Router. `native` marks a pool whose currency is
///             native ETH where the route says WETH: the treasury unwraps before and wraps after.
///         This is how tokens quoted against tokenized stocks are held: e.g. WETH → USDC → AMZNc → DGUY.
/// @dev External library (DELEGATECALL): address(this) is the treasury, so every swap pays from and returns to it.
library RouteLib {
    using SafeERC20 for IERC20;

    enum Dex {
        CL,
        V4
    }

    struct Hop {
        Dex dex;
        address tokenOut; // the token this hop buys (on the buy direction)
        address pool; // CL: the pool; V4: unused
        uint24 fee; // V4 pool key fee (may carry the dynamic-fee flag)
        int24 tickSpacing; // V4 pool key tick spacing
        address hooks; // V4 pool key hooks
        bool native; // V4: the pool uses native ETH in place of WETH
        uint16 extraFeeBps; // fee the pool takes beyond its LP fee (e.g. a V4 hook's own fee), for quoting only
    }

    uint32 internal constant TWAP_WINDOW = 1800;
    uint256 internal constant Q96 = 1 << 96;
    uint160 internal constant CL_MIN_SQRT = 4295128739 + 1;
    uint160 internal constant CL_MAX_SQRT = 1461446703485210103287273052203988822378723970342 - 1;
    uint24 internal constant V4_DYNAMIC_FEE_FLAG = 0x800000;
    uint256 internal constant MAX_HOPS = 4;

    error BadRoute(uint256 hop);
    error AmountTooLarge();

    // ─────────────────────────────── tokens along a route ───────────────────────────────

    /// @notice tokens[0] = WETH, tokens[i + 1] = hops[i].tokenOut
    function tokensOf(Hop[] memory hops, address weth) public pure returns (address[] memory t) {
        t = new address[](hops.length + 1);
        t[0] = weth;
        for (uint256 i; i < hops.length; ++i) {
            t[i + 1] = hops[i].tokenOut;
        }
    }

    // ─────────────────────────────── validation ───────────────────────────────

    /// @notice Checks that every hop's pool exists and trades the two tokens it should, and that the route ends
    ///         at `token`. Reverts with the index of the first bad hop.
    function validate(Hop[] memory hops, address token, address weth, address stateView) public view {
        uint256 n = hops.length;
        if (n == 0 || n > MAX_HOPS || hops[n - 1].tokenOut != token) revert BadRoute(n);
        address tokenIn = weth;
        for (uint256 i; i < n; ++i) {
            Hop memory h = hops[i];
            if (h.tokenOut == address(0) || h.tokenOut == tokenIn || h.extraFeeBps > 2000) revert BadRoute(i);
            if (h.dex == Dex.CL) {
                if (h.pool == address(0) || h.native) revert BadRoute(i);
                address t0 = ICLPool(h.pool).token0();
                address t1 = ICLPool(h.pool).token1();
                if (!((t0 == tokenIn && t1 == h.tokenOut) || (t0 == h.tokenOut && t1 == tokenIn))) revert BadRoute(i);
                if (_clSqrtPrice(h.pool) == 0) revert BadRoute(i);
            } else {
                if (h.native && tokenIn != weth && h.tokenOut != weth) revert BadRoute(i);
                (uint160 sqrtP,,,) = IStateView(stateView).getSlot0(poolId(h, tokenIn, weth));
                if (sqrtP == 0) revert BadRoute(i);
            }
            tokenIn = h.tokenOut;
        }
    }

    // ─────────────────────────────── V4 pool key ───────────────────────────────

    function v4Currencies(Hop memory h, address tokenIn, address weth)
        public
        pure
        returns (address currencyIn, address currencyOut)
    {
        currencyIn = (h.native && tokenIn == weth) ? address(0) : tokenIn;
        currencyOut = (h.native && h.tokenOut == weth) ? address(0) : h.tokenOut;
    }

    /// @dev also valid on the sell direction: pass the hop's own tokenIn (the token before it on the buy path)
    function poolId(Hop memory h, address tokenIn, address weth) public pure returns (bytes32) {
        (address a, address b) = v4Currencies(h, tokenIn, weth);
        (address c0, address c1) = a < b ? (a, b) : (b, a);
        return keccak256(abi.encode(c0, c1, h.fee, h.tickSpacing, h.hooks));
    }

    // ─────────────────────────────── quoting ───────────────────────────────

    /// @notice Expected output of a whole route, net of pool fees. `buy`: WETH → token; else token → WETH.
    ///         CL hops are priced with a 30-minute TWAP when the pool has the history (spot otherwise);
    ///         V4 hops with spot (V4 keeps no price history).
    function quote(Hop[] memory hops, uint256 amountIn, bool buy, address weth, address stateView)
        public
        view
        returns (uint256 out)
    {
        address[] memory t = tokensOf(hops, weth);
        uint256 n = hops.length;
        out = amountIn;
        if (buy) {
            for (uint256 i; i < n; ++i) {
                out = quoteHop(hops[i], t[i], t[i + 1], out, t[i], weth, stateView);
            }
        } else {
            for (uint256 i = n; i > 0; --i) {
                out = quoteHop(hops[i - 1], t[i], t[i - 1], out, t[i - 1], weth, stateView);
            }
        }
    }

    /// @param keyTokenIn the hop's token on the WETH side of the buy path (to rebuild a V4 pool id)
    function quoteHop(
        Hop memory h,
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        address keyTokenIn,
        address weth,
        address stateView
    ) public view returns (uint256 out) {
        uint256 sqrtP;
        uint256 feePips;
        bool inIsToken0;
        if (h.dex == Dex.CL) {
            sqrtP = _clTwapSqrtPrice(h.pool);
            feePips = ICLPool(h.pool).fee();
            inIsToken0 = tokenIn < tokenOut;
        } else {
            (uint160 s,,, uint24 lpFee) = IStateView(stateView).getSlot0(poolId(h, keyTokenIn, weth));
            sqrtP = s;
            feePips = lpFee;
            inIsToken0 = currency(h, tokenIn, weth) < currency(h, tokenOut, weth);
        }
        if (sqrtP == 0) return 0;
        if (inIsToken0) {
            out = FullMath.mulDiv(FullMath.mulDiv(amountIn, sqrtP, Q96), sqrtP, Q96);
        } else {
            out = FullMath.mulDiv(FullMath.mulDiv(amountIn, Q96, sqrtP), Q96, sqrtP);
        }
        if (feePips >= 1e6) return 0;
        out = out * (1e6 - feePips) / 1e6;
        out = out * (10000 - h.extraFeeBps) / 10000;
    }

    /// @notice the V4 currency a route token stands for on this hop (native ETH for WETH on a native pool)
    function currency(Hop memory h, address token, address weth) public pure returns (address) {
        return (h.native && token == weth) ? address(0) : token;
    }

    function _clTwapSqrtPrice(address pool) private view returns (uint256) {
        uint32[] memory ago = new uint32[](2);
        ago[0] = TWAP_WINDOW;
        try ICLPool(pool).observe(ago) returns (int56[] memory cum, uint160[] memory) {
            int56 d = cum[1] - cum[0];
            int24 tick = int24(d / int56(int32(TWAP_WINDOW)));
            if (d < 0 && (d % int56(int32(TWAP_WINDOW)) != 0)) tick--;
            return SwapLib._getSqrtRatioAtTick(tick);
        } catch {
            return _clSqrtPrice(pool);
        }
    }

    /// @dev slot0's first word, whatever the rest looks like (Uniswap V3 and Slipstream differ after it)
    function _clSqrtPrice(address pool) private view returns (uint256 s) {
        (bool ok, bytes memory r) = pool.staticcall(abi.encodeWithSelector(ICLPool.slot0.selector));
        if (!ok || r.length < 32) return 0;
        s = abi.decode(r, (uint256));
    }

    // ─────────────────────────────── USD price ───────────────────────────────

    /// @notice USD per whole token, 18 decimals: one whole token quoted to WETH along the route, times WETH's
    ///         USD price (30-minute TWAP of the USDC/WETH pool, USDC scaled to 18 decimals)
    function priceUsd(Hop[] memory hops, address token, address weth, address stateView, address usdcWethPool)
        public
        view
        returns (uint256)
    {
        uint256 wethOut = quote(hops, 10 ** decimalsOf(token), false, weth, stateView);
        uint256 wethUsd = SwapLib.getV3TwapPrice(IUniswapV3Pool(usdcWethPool), weth) * 1e12;
        return FullMath.mulDiv(wethOut, wethUsd, 1e18);
    }

    /// @notice market cap in USD (18 decimals) from the circulating supply (see circulatingSupply)
    function marketCapUsd(address token, uint256 price) public view returns (uint256) {
        return FullMath.mulDiv(price, circulatingSupply(token), 10 ** decimalsOf(token));
    }

    /// @notice market cap in USD (18 decimals) of a token priced against WETH: `priceInWeth` is WETH per token in
    ///         raw units, times 1e18 (SwapLib's prices); `wethUsd` is USDC per WETH in raw units, times 1e18
    function marketCapFromWethPrice(address token, uint256 priceInWeth, uint256 wethUsd) public view returns (uint256) {
        uint256 wethValue = FullMath.mulDiv(circulatingSupply(token), priceInWeth, 1e18);
        return FullMath.mulDiv(wethValue, wethUsd * 1e12, 1e18);
    }

    /// @notice market cap of a strategic token (USD, 18 decimals), routed or single-pool: a routed token through
    ///         its route's quote; a single-pool one from its own pool (V3 TWAP or V4 spot) and the WETH/USDC TWAP
    function marketCapOf(
        Hop[] storage hops,
        address token,
        bool isV4,
        address v3Pool,
        bytes32 v4PoolId,
        address v4Currency0,
        address weth,
        address stateView,
        address usdcWethPool
    ) public view returns (uint256) {
        if (hops.length != 0) return marketCapUsd(token, priceUsd(hops, token, weth, stateView, usdcWethPool));
        if (v3Pool == address(0) && v4PoolId == bytes32(0)) return 0;
        uint256 pW = isV4
            ? SwapLib.getV4SpotPrice(IStateView(stateView), v4PoolId, v4Currency0, token)
            : SwapLib.getV3TwapPrice(IUniswapV3Pool(v3Pool), token);
        return marketCapFromWethPrice(token, pW, SwapLib.getV3TwapPrice(IUniswapV3Pool(usdcWethPool), weth));
    }

    /// @notice the unlock share (bps) of a strategic token for the operator's rebalance: the larger of the ROI rule
    ///         (10x its entry price = 25%, +5% per further multiple) and the market cap rule ($100M = 25%, +5% per
    ///         $10M more), both capped at 100%. The ROI price is the one v2 used for a single-pool token (its pool
    ///         times the WETH/USDC TWAP, in the units its entry price was set in) and the route's for a routed one.
    function unlockBps(
        Hop[] storage hops,
        address token,
        bool isV4,
        address v3Pool,
        bytes32 v4PoolId,
        address v4Currency0,
        uint256 buyPriceUsd,
        address weth,
        address stateView,
        address usdcWethPool
    ) external view returns (uint256) {
        uint256 p;
        if (hops.length != 0) {
            p = priceUsd(hops, token, weth, stateView, usdcWethPool);
        } else {
            uint256 pW = isV4
                ? SwapLib.getV4SpotPrice(IStateView(stateView), v4PoolId, v4Currency0, token)
                : SwapLib.getV3TwapPrice(IUniswapV3Pool(v3Pool), token);
            p = FullMath.mulDiv(pW, SwapLib.getV3TwapPrice(IUniswapV3Pool(usdcWethPool), weth), 1e18);
        }
        uint256 roi;
        if (buyPriceUsd != 0 && p >= buyPriceUsd * 10) roi = 2500 + (p / buyPriceUsd - 10) * 500;
        uint256 mcap = marketCapOf(hops, token, isV4, v3Pool, v4PoolId, v4Currency0, weth, stateView, usdcWethPool);
        uint256 m;
        if (mcap >= 100_000_000e18) m = 2500 + (mcap - 100_000_000e18) / 10_000_000e18 * 500;
        uint256 bps = roi > m ? roi : m;
        return bps > 10_000 ? 10_000 : bps;
    }

    /// @notice the real supply in circulation: totalSupply minus what sits at the dead address and at address(0).
    ///         A token that burns by destroying lowers totalSupply itself; one that burns by sending to dead does
    ///         not, so dead is taken off here; the two never overlap. 0 if the token does not answer totalSupply.
    function circulatingSupply(address token) public view returns (uint256) {
        (bool ok, bytes memory r) = token.staticcall{gas: 100_000}(abi.encodeWithSelector(IERC20.totalSupply.selector));
        if (!ok || r.length < 32) return 0;
        uint256 s = abi.decode(r, (uint256));
        uint256 gone = _balance(token, 0x000000000000000000000000000000000000dEaD) + _balance(token, address(0));
        return gone >= s ? 0 : s - gone;
    }

    function _balance(address token, address who) private view returns (uint256) {
        (bool ok, bytes memory r) = token.staticcall{gas: 100_000}(abi.encodeWithSelector(IERC20.balanceOf.selector, who));
        return ok && r.length >= 32 ? abi.decode(r, (uint256)) : 0;
    }

    function decimalsOf(address token) public view returns (uint8) {
        (bool ok, bytes memory r) = token.staticcall{gas: 100_000}(abi.encodeWithSignature("decimals()"));
        return ok && r.length >= 32 ? abi.decode(r, (uint8)) : 18;
    }

    // ─────────────────────────────── V4 swap ───────────────────────────────

    /// @notice Swaps `amountIn` of `tokenIn` for the other side of a V4 hop through the Universal Router, paying
    ///         from and receiving into the treasury. Native ETH is unwrapped / wrapped around the swap.
    /// @param keyTokenIn the hop's token on the WETH side of the buy path
    function swapV4(
        Hop memory h,
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        address keyTokenIn,
        address weth,
        address router,
        address permit2
    ) public returns (uint256 out) {
        if (amountIn > type(uint128).max) revert AmountTooLarge();
        address cIn = currency(h, tokenIn, weth);
        address cOut = currency(h, tokenOut, weth);
        keyTokenIn; // the pool key is rebuilt from the currencies themselves

        uint256 value;
        bool approved; // some tokens (e.g. IPOD) give Permit2 a fixed infinite allowance and refuse approve()
        if (cIn == address(0)) {
            IWETH9(weth).withdraw(amountIn);
            value = amountIn;
        } else {
            if (IERC20(cIn).allowance(address(this), permit2) < amountIn) {
                IERC20(cIn).forceApprove(permit2, amountIn);
                approved = true;
            }
            IPermit2(permit2).approve(cIn, router, uint160(amountIn), uint48(block.timestamp + 1 hours));
        }
        uint256 before = cOut == address(0) ? address(this).balance : IERC20(cOut).balanceOf(address(this));

        SwapLib.PathKey[] memory path = new SwapLib.PathKey[](1);
        path[0] = SwapLib.PathKey({
            intermediateCurrency: cOut, fee: h.fee, tickSpacing: h.tickSpacing, hooks: h.hooks, hookData: ""
        });
        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(
            SwapLib.ExactInputParams({currencyIn: cIn, path: path, amountIn: uint128(amountIn), amountOutMinimum: 0})
        );
        params[1] = abi.encode(cIn, uint256(0), cIn != address(0)); // SETTLE the full debt: ERC20 via Permit2, ETH from msg.value
        params[2] = abi.encode(cOut, address(this), uint256(0)); // TAKE the full credit to the treasury
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(abi.encodePacked(uint8(0x07), uint8(0x0b), uint8(0x0e)), params);
        IUniversalRouter(router).execute{value: value}(abi.encodePacked(uint8(0x10)), inputs, block.timestamp);

        if (cOut == address(0)) {
            out = address(this).balance - before;
            IWETH9(weth).deposit{value: out}();
        } else {
            out = IERC20(cOut).balanceOf(address(this)) - before;
        }
        if (approved) IERC20(cIn).forceApprove(permit2, 0);
    }
}
