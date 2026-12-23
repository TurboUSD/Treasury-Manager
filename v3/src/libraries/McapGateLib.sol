// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title McapGateLib: the $100M market cap gate of the permissionless rebalance
/// @notice The permissionless fallback may only sell a strategic token whose market cap has stayed at or above
///         $100M across several readings spread over about two days. Anyone records a reading with
///         `pokeMarketCap` (AMI does it every few hours). The rules:
///           - a reading counts towards the streak only 12 hours or more after the last counted one;
///           - a reading below $100M, at any time and by anyone, resets the streak to zero;
///           - more than 36 hours between counted readings restarts the streak;
///           - the sale needs 4 counted readings (so at least 36 hours of a market cap held above $100M), the
///             last one at most 24 hours old, the market cap read again at the sale still above $100M, and a
///             block after the last reading (a reading and a sale never share a transaction).
///         A price pushed up inside one transaction (a flash loan) is gone by the next block, so it can fake one
///         reading at most; every honest reading in between that sees the real price resets the streak.
/// @dev External library (DELEGATECALL): its event is emitted by the treasury.
library McapGateLib {
    uint256 public constant THRESHOLD_USD = 100_000_000e18;
    uint256 public constant MIN_SPACING = 12 hours;
    uint256 public constant MAX_GAP = 36 hours;
    uint256 public constant FRESH_FOR = 24 hours;
    uint256 public constant NEEDED = 4;
    uint256 internal constant KEPT = 8;

    /// @dev one reading: when, how much (USD, 18 decimals), and whether it counted towards the streak
    struct Reading {
        uint48 at;
        uint200 marketCapUsd;
        bool counted;
    }

    struct Gate {
        uint48 lastCountedAt;
        uint64 lastReadingBlock;
        uint8 streak;
        uint8 next; // ring index of the next reading
        Reading[8] readings;
    }

    /// @notice what the dashboard shows for one token
    struct Status {
        uint256 marketCapUsd; // read now
        uint256 streak; // counted readings in a row at or above the threshold
        uint256 needed;
        uint256 lastCountedAt;
        uint256 nextCountAt; // the earliest time a reading counts again (0 = any time)
        uint256 openUntil; // the gate stays open until then, if the streak is complete (0 = not complete)
        bool open; // a permissionless sale may run now (gate only; the fallback's own timing still applies)
        Reading[] readings; // newest first
    }

    event MarketCapRead(address indexed token, address indexed by, uint256 marketCapUsd, uint256 streak, bool counted);

    function poke(Gate storage g, address token, uint256 mcap) external returns (uint256, bool counted) {
        uint256 t = block.timestamp;
        if (mcap < THRESHOLD_USD) {
            g.streak = 0;
            g.lastCountedAt = 0;
        } else if (g.streak == 0 || t > g.lastCountedAt + MAX_GAP) {
            g.streak = 1;
            g.lastCountedAt = uint48(t);
            counted = true;
        } else if (t >= g.lastCountedAt + MIN_SPACING) {
            if (g.streak < type(uint8).max) g.streak += 1;
            g.lastCountedAt = uint48(t);
            counted = true;
        }
        g.lastReadingBlock = uint64(block.number);
        g.readings[g.next] = Reading(uint48(t), uint200(mcap > type(uint200).max ? type(uint200).max : mcap), counted);
        g.next = uint8((g.next + 1) % KEPT);
        emit MarketCapRead(token, msg.sender, mcap, g.streak, counted);
        return (g.streak, counted);
    }

    function isOpen(Gate storage g, uint256 mcapNow) public view returns (bool) {
        return g.streak >= NEEDED && block.timestamp <= g.lastCountedAt + FRESH_FOR
            && block.number > g.lastReadingBlock && mcapNow >= THRESHOLD_USD;
    }

    function status(Gate storage g, uint256 mcapNow) external view returns (Status memory s) {
        s.marketCapUsd = mcapNow;
        s.streak = g.streak;
        s.needed = NEEDED;
        s.lastCountedAt = g.lastCountedAt;
        if (g.streak != 0) s.nextCountAt = g.lastCountedAt + MIN_SPACING;
        if (g.streak >= NEEDED) s.openUntil = g.lastCountedAt + FRESH_FOR;
        s.open = isOpen(g, mcapNow);
        uint256 n;
        for (uint256 i; i < KEPT; ++i) if (g.readings[i].at != 0) ++n;
        s.readings = new Reading[](n);
        for (uint256 k; k < n; ++k) s.readings[k] = g.readings[(g.next + KEPT - 1 - k) % KEPT];
    }
}
