// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console} from "forge-std/Script.sol";
import {TreasuryManagerV3} from "../src/TreasuryManagerV3.sol";
import {Routes} from "./Routes.sol";

interface IOldTreasury {
    function authorizedOperator() external view returns (address);
}

/// @notice Deploys TreasuryManager v3 from the wallet that runs it (AMI's hot wallet), which stays owner for the
///         smoke test; ownership goes to turbousd.base.eth afterwards (treasury-v3.sh handover / accept).
///         - the 6 routed strategic tokens: DGUY, DCAT, BLUECHIP, BASECAT, TEMU, IPOD (entry price = price at deploy)
///         - the same operator as the v2 treasury (AMI's keeper), unless OPERATOR is set
///         - limits: the v2 defaults, which are also what the v2 treasury runs with today
///
///   PRIVATE_KEY=0x... forge script script/DeployTreasuryV3.s.sol --rpc-url base --broadcast
contract DeployTreasuryV3 is Script {
    address constant OLD_TREASURY = 0xAF8b3FEBA3411430FAc757968Ac1c9FB25b84107;
    uint16 constant ROUTE_SLIPPAGE_BPS = 500; // 5% floor for AMI on multi-hop routes

    function run() external returns (TreasuryManagerV3 t) {
        uint256 pk = vm.envUint("PRIVATE_KEY");
        address me = vm.addr(pk);
        address operator = vm.envOr("OPERATOR", IOldTreasury(OLD_TREASURY).authorizedOperator());

        vm.startBroadcast(pk);
        t = new TreasuryManagerV3(me);
        t.addStrategicRoute(Routes.DGUY, Routes.dguy(), 0, 0, ROUTE_SLIPPAGE_BPS);
        t.addStrategicRoute(Routes.DCAT, Routes.dcat(), 0, 0, ROUTE_SLIPPAGE_BPS);
        t.addStrategicRoute(Routes.BLUECHIP, Routes.bluechip(), 0, 0, ROUTE_SLIPPAGE_BPS);
        t.addStrategicRoute(Routes.BASECAT, Routes.basecat(), 0, 0, ROUTE_SLIPPAGE_BPS);
        t.addStrategicRoute(Routes.TEMU, Routes.temu(), 0, 0, ROUTE_SLIPPAGE_BPS);
        t.addStrategicRoute(Routes.IPOD, Routes.ipod(), 0, 0, ROUTE_SLIPPAGE_BPS);
        if (operator != address(0)) t.setOperator(operator);
        vm.stopBroadcast();

        console.log("TREASURY_V3=%s", address(t));
        console.log("OWNER=%s", me);
        console.log("OPERATOR=%s", operator);
    }
}
