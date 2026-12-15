// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console} from "forge-std/Script.sol";
import {CollabRouter} from "../src/CollabRouter.sol";
import {RouteLib} from "../src/libraries/RouteLib.sol";
import {Routes} from "./Routes.sol";

interface ICollab {
    function burn(uint256 partnerId, bool tusd, uint256 amount, address target, bytes calldata data, uint256 minOut)
        external
        returns (uint256);
    function setSwapTarget(address target, bool allowed) external;
    function swapTargets(address) external view returns (bool);
    function owner() external view returns (address);
    function partnerCount() external view returns (uint256);
    function partners(uint256) external view returns (address token, bool active, string memory name);
    function books(uint256)
        external
        view
        returns (uint256, uint256, uint256, uint256, uint256, uint256, uint256, uint256, uint256);
}

/**
 * @notice Prints, for every project with a booked token half, the collab.burn call that buys it through
 *         CollabRouter (the treasury's routes, from USDC) and burns it. It only reads: Base's B20 tokens
 *         (AMZNc, AAPLc) cannot run in forge's local EVM, so collab-burns.sh sends these calls with cast.
 *
 * Env: COLLAB, ROUTER.  Output lines: BURN <pid> <name> <usdc> <calldata of burn(...)>
 */
contract CollabBurns is Script {
    function run() external view {
        ICollab c = ICollab(vm.envAddress("COLLAB"));
        address router = vm.envAddress("ROUTER");
        uint256 n = c.partnerCount();
        for (uint256 pid; pid < n; ++pid) {
            (address token,, string memory name) = c.partners(pid);
            (uint256 booked,,,,,,,,) = c.books(pid);
            RouteLib.Hop[] memory hops = routeFor(token);
            if (booked == 0 || hops.length == 0) {
                console.log("SKIP", pid, name, booked == 0 ? "nothing booked" : "no route");
                continue;
            }
            bytes memory swap = abi.encodeCall(CollabRouter.swap, (Routes.USDC, booked, hops, address(c), 1));
            bytes memory call = abi.encodeCall(ICollab.burn, (pid, false, booked, router, swap, 1));
            console.log(string.concat("BURN ", vm.toString(pid), " ", name, " ", vm.toString(booked), " ", vm.toString(call)));
        }
    }

    /// @notice the treasury's buy route from USDC (its first hop, WETH -> USDC, left out)
    function routeFor(address token) public pure returns (RouteLib.Hop[] memory o) {
        RouteLib.Hop[] memory h;
        if (token == Routes.DGUY) h = Routes.dguy();
        else if (token == Routes.DCAT) h = Routes.dcat();
        else if (token == Routes.IPOD) h = Routes.ipod();
        else return o;
        o = new RouteLib.Hop[](h.length - 1);
        for (uint256 i = 1; i < h.length; ++i) o[i - 1] = h[i];
    }
}
