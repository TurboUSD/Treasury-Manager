// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {RouteLib} from "../src/libraries/RouteLib.sol";

/// @notice The strategic tokens the v3 treasury starts with and the pools each is bought on, from WETH.
///         Pools checked on Base on 13 Dec 2026 (the deepest route for each token at that date).
library Routes {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;

    // tokenized stocks (Base B20 tokens, 8 decimals)
    address internal constant AMZNC = 0xb200000000000000000000d9192b6B456483C2E8;
    address internal constant NVDAC = 0xb20000000000000000000078ee7ce2fE4908108C;
    address internal constant MUC = 0xb200000000000000000000Fd2f87532B90095211;
    address internal constant AAPLC = 0xb200000000000000000000C2e324d24d7eEcd1fb;

    // strategic tokens
    address internal constant DGUY = 0xe34356DCD3d7bb991248F322E4ec31B5d60Bc54e;
    address internal constant DCAT = 0x2e39d91ebbf9d032Fe119AEF84Be115F13DB5B0C;
    address internal constant BLUECHIP = 0xB200000000000000000000cFbdF64a8706a94a01;
    address internal constant BASECAT = 0xB2000000000000000000004c27f6523082f41D01;
    address internal constant TEMU = 0xa4CCdeaeB02e574aaF89EB39bCa73169327dcCcc; // symbol "TE"
    address internal constant IPOD = 0xA6af0cEa8FBC93E1eCcC00f1FdD9a0BBa251FeE1;

    // CL pools (Uniswap V3 / Aerodrome Slipstream)
    address internal constant POOL_WETH_USDC = 0xd0b53D9277642d899DF5C87A3966A349A798F224; // Uniswap V3 0.05%
    address internal constant POOL_USDC_AMZNC = 0x532e0F46d1e528507FC9454d5847C231f23bDDf6; // Slipstream
    address internal constant POOL_AMZNC_DGUY = 0x4bE684f77419999AA3E1162D25D9aE6FF64C05a0; // Uniswap V3 1%
    address internal constant POOL_DGUY_DCAT = 0xF935bB81ba4003c8a63E9A87Dd3dDED40f98cEF8; // Slipstream
    address internal constant POOL_WETH_NVDAC = 0xCe56168C09f4B7FCa30523822C48008705C01156; // Slipstream
    address internal constant POOL_USDC_MUC = 0x41e21950362B1014bC629252ecFFF8fcA5F1646C; // Slipstream
    address internal constant POOL_USDC_AAPLC = 0xF5FCB9CDAFcE67d50AfEf298F88E709d2B946BA6; // Slipstream

    // V4 hooks (pool keys read from swaps on each pool)
    address internal constant HOOK_BLUECHIP = 0x3b2b979DF21036CEe51B8debB13100e2CB8DeaCC;
    address internal constant HOOK_BASECAT = 0x985C14BAa2a18316ffdA0aeFB3a632fAdfcA2AcC;
    address internal constant HOOK_TEMU = 0x5E320eA6278107968C119942E57d876c5F922AcC;
    address internal constant HOOK_IPOD = 0xBDF938149ac6a781F94FAa0ed45E6A0e984c6544; // dynamic fee

    // what the V4 hooks take on top of the LP fee, for quoting: ~1% each, measured by test_owner_buys_every_route
    uint16 internal constant HOOK_FEE_BLUECHIP = 100;
    uint16 internal constant HOOK_FEE_BASECAT = 100;
    uint16 internal constant HOOK_FEE_TEMU = 100;
    uint16 internal constant HOOK_FEE_IPOD = 100;

    function cl(address pool, address tokenOut) internal pure returns (RouteLib.Hop memory) {
        return RouteLib.Hop(RouteLib.Dex.CL, tokenOut, pool, 0, 0, address(0), false, 0);
    }

    function v4(address tokenOut, uint24 fee, int24 tickSpacing, address hooks, bool native, uint16 extraFeeBps)
        internal
        pure
        returns (RouteLib.Hop memory)
    {
        return RouteLib.Hop(RouteLib.Dex.V4, tokenOut, address(0), fee, tickSpacing, hooks, native, extraFeeBps);
    }

    /// @notice WETH → USDC → AMZNc → DGUY
    function dguy() internal pure returns (RouteLib.Hop[] memory h) {
        h = new RouteLib.Hop[](3);
        h[0] = cl(POOL_WETH_USDC, USDC);
        h[1] = cl(POOL_USDC_AMZNC, AMZNC);
        h[2] = cl(POOL_AMZNC_DGUY, DGUY);
    }

    /// @notice WETH → USDC → AMZNc → DGUY → DCAT
    function dcat() internal pure returns (RouteLib.Hop[] memory h) {
        h = new RouteLib.Hop[](4);
        h[0] = cl(POOL_WETH_USDC, USDC);
        h[1] = cl(POOL_USDC_AMZNC, AMZNC);
        h[2] = cl(POOL_AMZNC_DGUY, DGUY);
        h[3] = cl(POOL_DGUY_DCAT, DCAT);
    }

    /// @notice WETH → NVDAc → BLUECHIP (V4)
    function bluechip() internal pure returns (RouteLib.Hop[] memory h) {
        h = new RouteLib.Hop[](2);
        h[0] = cl(POOL_WETH_NVDAC, NVDAC);
        h[1] = v4(BLUECHIP, 0, 200, HOOK_BLUECHIP, false, HOOK_FEE_BLUECHIP);
    }

    /// @notice ETH → Basecat (V4, native ETH pool)
    function basecat() internal pure returns (RouteLib.Hop[] memory h) {
        h = new RouteLib.Hop[](1);
        h[0] = v4(BASECAT, 0, 200, HOOK_BASECAT, true, HOOK_FEE_BASECAT);
    }

    /// @notice WETH → USDC → MUc → TEMU (V4)
    function temu() internal pure returns (RouteLib.Hop[] memory h) {
        h = new RouteLib.Hop[](3);
        h[0] = cl(POOL_WETH_USDC, USDC);
        h[1] = cl(POOL_USDC_MUC, MUC);
        h[2] = v4(TEMU, 0, 200, HOOK_TEMU, false, HOOK_FEE_TEMU);
    }

    /// @notice WETH → USDC → AAPLc → IPOD (V4, dynamic fee)
    function ipod() internal pure returns (RouteLib.Hop[] memory h) {
        h = new RouteLib.Hop[](3);
        h[0] = cl(POOL_WETH_USDC, USDC);
        h[1] = cl(POOL_USDC_AAPLC, AAPLC);
        h[2] = v4(IPOD, 0x800000, 200, HOOK_IPOD, false, HOOK_FEE_IPOD);
    }
}
