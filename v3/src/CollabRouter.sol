// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {ICLPool} from "./interfaces/ICLPool.sol";
import {RouteLib} from "./libraries/RouteLib.sol";

/// @title CollabRouter: the treasury's multi-hop routes, for anyone who holds the input token
/// @notice Runs a route of the same hops the treasury v3 uses (CL pools of Uniswap V3 or Aerodrome Slipstream,
///         swapped straight against the pool, and Uniswap V4 pools through the Universal Router), so one swap can
///         cross both DEXes: e.g. USDC → AMZNc (Slipstream) → DGUY (Uniswap V3) → DCAT (Slipstream), or
///         USDC → AAPLc → IPOD (V4 with a hook). TurboCollab allows it as a swap target to buy the tokens it burns.
/// @dev Holds nothing between calls and has no owner: it pulls the caller's input, swaps it, and sends all the
///      output to `to`. Only the pool it is swapping against, only during that swap, can make it pay.
contract CollabRouter is ReentrancyGuard {
    using SafeERC20 for IERC20;

    address public immutable WETH;
    address public immutable UNIVERSAL_ROUTER;
    address public immutable PERMIT2;

    address private _clPool;
    uint256 private _clMaxIn;

    error NotPool();
    error TooMuch(uint256 asked, uint256 max);
    error TooLittle(uint256 got, uint256 min);
    error NoHops();

    event Swapped(address indexed caller, address tokenIn, address tokenOut, uint256 amountIn, uint256 amountOut);

    constructor(address weth, address universalRouter, address permit2) {
        WETH = weth;
        UNIVERSAL_ROUTER = universalRouter;
        PERMIT2 = permit2;
    }

    /// @notice Swaps `amountIn` of `tokenIn` from the caller along `hops` and sends what it buys to `to`.
    function swap(address tokenIn, uint256 amountIn, RouteLib.Hop[] calldata hops, address to, uint256 minOut)
        external
        nonReentrant
        returns (uint256 out)
    {
        uint256 n = hops.length;
        if (n == 0 || n > RouteLib.MAX_HOPS) revert NoHops();
        IERC20(tokenIn).safeTransferFrom(msg.sender, address(this), amountIn);
        address cur = tokenIn;
        out = amountIn;
        for (uint256 i; i < n; ++i) {
            RouteLib.Hop memory h = hops[i];
            out = h.dex == RouteLib.Dex.CL
                ? _swapCL(h.pool, cur, h.tokenOut, out)
                : RouteLib.swapV4(h, cur, h.tokenOut, out, cur, WETH, UNIVERSAL_ROUTER, PERMIT2);
            cur = h.tokenOut;
        }
        if (out < minOut || out == 0) revert TooLittle(out, minOut);
        IERC20(cur).safeTransfer(to, out);
        emit Swapped(msg.sender, tokenIn, cur, amountIn, out);
    }

    function _swapCL(address pool, address tokenIn, address tokenOut, uint256 amountIn) internal returns (uint256) {
        bool zeroForOne = tokenIn < tokenOut;
        uint256 before = IERC20(tokenOut).balanceOf(address(this));
        _clPool = pool;
        _clMaxIn = amountIn;
        ICLPool(pool).swap(
            address(this),
            zeroForOne,
            int256(amountIn),
            zeroForOne ? RouteLib.CL_MIN_SQRT : RouteLib.CL_MAX_SQRT,
            abi.encode(tokenIn)
        );
        _clPool = address(0);
        _clMaxIn = 0;
        return IERC20(tokenOut).balanceOf(address(this)) - before;
    }

    /// @notice Pays a CL pool during a swap this contract started: only that pool, only then, only up to the input.
    function uniswapV3SwapCallback(int256 amount0Delta, int256 amount1Delta, bytes calldata data) external {
        address pool = _clPool;
        if (pool == address(0) || msg.sender != pool) revert NotPool();
        uint256 pay = uint256(amount0Delta > 0 ? amount0Delta : amount1Delta);
        if (pay > _clMaxIn) revert TooMuch(pay, _clMaxIn);
        IERC20(abi.decode(data, (address))).safeTransfer(pool, pay);
    }

    receive() external payable {
        // RouteLib.swapV4 may unwrap/wrap ETH for native-ETH V4 pools
        if (msg.sender != WETH && msg.sender != UNIVERSAL_ROUTER) revert NotPool();
    }
}
