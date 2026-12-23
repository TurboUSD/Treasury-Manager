// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {McapGateLib} from "../src/libraries/McapGateLib.sol";

contract GateHarness {
    McapGateLib.Gate g;

    function poke(uint256 mcap) external returns (uint256, bool) {
        return McapGateLib.poke(g, address(1), mcap);
    }

    function isOpen(uint256 mcap) external view returns (bool) {
        return McapGateLib.isOpen(g, mcap);
    }

    function status(uint256 mcap) external view returns (McapGateLib.Status memory) {
        return McapGateLib.status(g, mcap);
    }
}

/// @dev the $100M gate of the permissionless rebalance, on its own (no fork needed)
contract McapGateTest is Test {
    GateHarness h;
    uint256 constant HI = 150_000_000e18;
    uint256 constant LO = 90_000_000e18;
    uint256 t0 = 1_800_000_000;

    function setUp() public {
        h = new GateHarness();
        vm.warp(t0);
        vm.roll(100);
    }

    function _at(uint256 hoursLater) internal {
        vm.warp(t0 + hoursLater * 1 hours);
        vm.roll(block.number + 1);
    }

    function _fourReadings() internal {
        for (uint256 i; i < 4; ++i) {
            _at(i * 12);
            h.poke(HI);
        }
    }

    function test_opens_after_four_readings_twelve_hours_apart() public {
        _fourReadings();
        assertFalse(h.isOpen(HI), "never in the block of the last reading");
        vm.roll(block.number + 1);
        assertTrue(h.isOpen(HI));
        assertFalse(h.isOpen(LO), "the market cap at the sale must be above too");
    }

    function test_three_readings_are_not_enough() public {
        for (uint256 i; i < 3; ++i) {
            _at(i * 12);
            h.poke(HI);
        }
        vm.roll(block.number + 1);
        assertFalse(h.isOpen(HI));
    }

    function test_readings_closer_than_twelve_hours_do_not_count() public {
        for (uint256 i; i < 8; ++i) {
            _at(i * 5); // every 5 hours: 35 hours, but only 0, 12 (at 15), 24 (at 30) count
            h.poke(HI);
        }
        vm.roll(block.number + 1);
        McapGateLib.Status memory s = h.status(HI);
        assertEq(s.streak, 3);
        assertFalse(s.open);
    }

    function test_one_low_reading_resets_at_any_time() public {
        _at(0);
        h.poke(HI);
        _at(12);
        h.poke(HI);
        _at(13); // an honest reading an hour later sees the real price
        (uint256 streak, bool counted) = h.poke(LO);
        assertEq(streak, 0);
        assertFalse(counted);
        _at(24);
        h.poke(HI);
        _at(36);
        h.poke(HI);
        vm.roll(block.number + 1);
        assertFalse(h.isOpen(HI), "the streak started again at 24h");
    }

    function test_a_long_gap_restarts_the_streak() public {
        _at(0);
        h.poke(HI);
        _at(12);
        h.poke(HI);
        _at(60); // 48 hours later
        (uint256 streak,) = h.poke(HI);
        assertEq(streak, 1);
    }

    function test_the_gate_closes_a_day_after_the_last_reading() public {
        _fourReadings();
        _at(36 + 24);
        assertTrue(h.isOpen(HI));
        _at(36 + 25);
        assertFalse(h.isOpen(HI));
        // a new reading 12h+ after the last counted one keeps it open
        h.poke(HI);
        vm.roll(block.number + 1);
        assertFalse(h.isOpen(HI), "more than 36h since the last counted reading: the streak restarted");
    }

    function test_status_lists_the_readings_newest_first() public {
        _fourReadings();
        _at(40);
        h.poke(LO);
        McapGateLib.Status memory s = h.status(HI);
        assertEq(s.readings.length, 5);
        assertEq(s.readings[0].marketCapUsd, LO);
        assertFalse(s.readings[0].counted);
        assertEq(s.readings[4].at, t0);
        assertTrue(s.readings[4].counted);
        assertEq(s.streak, 0);
        assertEq(s.needed, 4);
    }

    function test_keeps_the_last_eight_readings() public {
        for (uint256 i; i < 11; ++i) {
            _at(i);
            h.poke(HI);
        }
        McapGateLib.Status memory s = h.status(HI);
        assertEq(s.readings.length, 8);
        assertEq(s.readings[0].at, t0 + 10 hours);
        assertEq(s.readings[7].at, t0 + 3 hours);
    }
}
