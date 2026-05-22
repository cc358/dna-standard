// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IDNAHook} from "../src/interfaces/IDNAHook.sol";
import {DNAMathHarness} from "./DNAMathHarness.sol";

/// @notice Gas benchmark for the DNA-mixing cost of a single direct transfer,
///         as a function of how many DNA segments the receiver already holds.
///         Quantifies risk R3 (kept 64-segment cap is acceptable on Base).
contract DNAGasTest is Test {
    DNAMathHarness h;

    function setUp() public {
        h = new DNAMathHarness();
    }

    /// @dev Seed `who` with `n` distinct ancestors summing to 100%.
    function _seed(address who, uint256 n) internal {
        IDNAHook.DNASegment[] memory g = new IDNAHook.DNASegment[](n);
        uint16 each = uint16(10000 / n);
        for (uint256 i = 0; i < n; i++) {
            g[i] = IDNAHook.DNASegment(address(uint160(0x100000 + i)), each);
        }
        h.applyMerge(who, g, 10000);
    }

    function test_Gas_MergeCostBySegmentCount() public {
        uint256[4] memory counts = [uint256(1), 8, 32, 63];
        for (uint256 k = 0; k < counts.length; k++) {
            address rcv = address(uint160(0xBEEF00 + k));
            _seed(rcv, counts[k]);

            // A new, distinct sender contributes [self 100%] at ~33% influence.
            IDNAHook.DNASegment[] memory s = new IDNAHook.DNASegment[](1);
            s[0] = IDNAHook.DNASegment(address(uint160(0x990000 + k)), 10000);

            uint256 g0 = gasleft();
            h.applyReceive(rcv, 1000 ether, 500 ether, s);
            uint256 used = g0 - gasleft();

            emit log_named_uint(string.concat("DNA merge gas @ existing segments = ", vm.toString(counts[k])), used);
        }
    }
}
