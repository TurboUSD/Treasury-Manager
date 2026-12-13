// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @notice The parts shared by Uniswap V3 and Aerodrome Slipstream pools (slot0's later fields differ, so only its
///         first word is ever read).
interface ICLPool {
    function slot0() external view returns (uint160 sqrtPriceX96);
    function token0() external view returns (address);
    function token1() external view returns (address);
    function fee() external view returns (uint24);
    function observe(uint32[] calldata secondsAgos)
        external
        view
        returns (int56[] memory tickCumulatives, uint160[] memory secondsPerLiquidityCumulativeX128s);
    function swap(address recipient, bool zeroForOne, int256 amountSpecified, uint160 sqrtPriceLimitX96, bytes calldata data)
        external
        returns (int256 amount0, int256 amount1);
}
