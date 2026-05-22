// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {DNAMath} from "../src/libraries/DNAMath.sol";
import {IDNAHook} from "../src/interfaces/IDNAHook.sol";
import {DNAMathHarness} from "./DNAMathHarness.sol";

contract DNAMathTest is Test {
    DNAMathHarness h;

    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address charlie = address(0xC0FFEE);
    address dave = address(0xDA7E);

    function setUp() public {
        h = new DNAMathHarness();
    }

    // ----- helpers -----------------------------------------------------

    function _gene(address ancestor, uint16 pct) internal pure returns (IDNAHook.DNASegment[] memory g) {
        g = new IDNAHook.DNASegment[](1);
        g[0] = IDNAHook.DNASegment({ancestor: ancestor, percentage: pct});
    }

    // ----- calculateInfluence -----------------------------------------

    function test_CalculateInfluence_FirstReceive() public pure {
        assertEq(DNAMath.calculateInfluence(0, 1000), 10000);
    }

    function test_CalculateInfluence_EqualReceive() public pure {
        assertEq(DNAMath.calculateInfluence(1000, 1000), 5000);
    }

    function test_CalculateInfluence_TinyAmount() public pure {
        // 1 wei into a 10000 balance => truncates to 0 (anti-spam)
        assertEq(DNAMath.calculateInfluence(10000, 1), 0);
    }

    // ----- merge behaviour --------------------------------------------

    function test_FirstReceive_DNAIs100PercentSender() public {
        // Bob (empty) receives 1000 from a fresh Alice.
        h.applyReceive(bob, 0, 1000, _gene(alice, 10000));

        assertEq(h.len(bob), 1);
        assertEq(h.pctOf(bob, alice), 10000);
        assertEq(h.sum(bob), 10000);
    }

    function test_SecondReceive_DNAMixedCorrectly() public {
        // Bob has [Alice 100%] at balance 1000, then receives 500 from fresh Charlie.
        h.applyReceive(bob, 0, 1000, _gene(alice, 10000));
        h.applyReceive(bob, 1000, 500, _gene(charlie, 10000)); // influence = 500/1500 = 3333 bps

        assertEq(h.len(bob), 2);
        assertEq(h.pctOf(bob, alice), 6667);
        assertEq(h.pctOf(bob, charlie), 3333);
        assertEq(h.sum(bob), 10000);
    }

    function test_DustThreshold_RemovesTinySegments() public {
        h.applyReceive(bob, 0, 10000, _gene(alice, 10000)); // Bob = [Alice 100%]
        // 10 tokens into a 10000 balance => influence 9 bps (< 0.1% dust threshold).
        h.applyReceive(bob, 10000, 10, _gene(charlie, 10000));

        assertEq(h.len(bob), 1, "dust segment must be pruned");
        assertEq(h.pctOf(bob, charlie), 0);
        assertEq(h.pctOf(bob, alice), 10000);
        assertEq(h.sum(bob), 10000);
    }

    function test_MaxSegments_KeepsTop64() public {
        // A single sender carrying 100 distinct ancestors at 100 bps each (sum 10000),
        // merged at full influence into an empty receiver.
        IDNAHook.DNASegment[] memory big = new IDNAHook.DNASegment[](100);
        for (uint256 i = 0; i < 100; i++) {
            big[i] = IDNAHook.DNASegment({ancestor: address(uint160(0x10000 + i)), percentage: 100});
        }
        h.applyMerge(bob, big, 10000);

        assertEq(h.len(bob), 64, "must cap at 64 segments");
        assertEq(h.sum(bob), 10000, "must renormalize to 10000 after eviction");
    }

    function test_1uAttack_NegligibleImpact() public {
        h.applyReceive(bob, 0, 10000, _gene(alice, 10000)); // Bob = [Alice 100%], balance 10000
        address attacker = address(0xBAD);

        // 200 rounds of 1-wei spam; each contributes 0 influence and is ignored.
        for (uint256 i = 0; i < 200; i++) {
            h.applyReceive(bob, 10000 + i, 1, _gene(attacker, 10000));
        }

        assertEq(h.pctOf(bob, attacker), 0, "spam must not register");
        assertEq(h.pctOf(bob, alice), 10000);
        assertEq(h.len(bob), 1);
        assertEq(h.sum(bob), 10000);
    }

    function test_MergeBoostsExistingAncestor() public {
        // Receiver starts with [alice 6000, charlie 4000].
        IDNAHook.DNASegment[] memory g1 = new IDNAHook.DNASegment[](2);
        g1[0] = IDNAHook.DNASegment(alice, 6000);
        g1[1] = IDNAHook.DNASegment(charlie, 4000);
        h.applyMerge(bob, g1, 10000);

        // Merge in [alice 5000, dave 5000] at 50% influence: alice already present => combined.
        IDNAHook.DNASegment[] memory g2 = new IDNAHook.DNASegment[](2);
        g2[0] = IDNAHook.DNASegment(alice, 5000);
        g2[1] = IDNAHook.DNASegment(dave, 5000);
        h.applyMerge(bob, g2, 5000);

        // alice: 6000*0.5 + 5000*0.5 = 3000 + 2500 = 5500; charlie: 2000; dave: 2500.
        assertEq(h.pctOf(bob, alice), 5500);
        assertEq(h.pctOf(bob, charlie), 2000);
        assertEq(h.pctOf(bob, dave), 2500);
        assertEq(h.len(bob), 3);
        assertEq(h.sum(bob), 10000);
    }

    // ----- invariants (fuzz) ------------------------------------------

    /// @dev After any receipt chain, a non-empty DNA always sums to exactly 10000
    ///      and never exceeds 64 segments.
    function testFuzz_InvariantSumIs10000(uint256 amt1, uint256 amt2, uint256 amt3) public {
        amt1 = bound(amt1, 1, 1e33);
        amt2 = bound(amt2, 1, 1e33);
        amt3 = bound(amt3, 1, 1e33);

        h.applyReceive(bob, 0, amt1, _gene(alice, 10000));
        h.applyReceive(bob, amt1, amt2, _gene(charlie, 10000));
        h.applyReceive(bob, amt1 + amt2, amt3, _gene(dave, 10000));

        assertEq(h.sum(bob), 10000, "sum invariant broken");
        assertLe(h.len(bob), 64, "segment cap broken");

        // No single segment may exceed 100%.
        IDNAHook.DNASegment[] memory dna = h.getDNA(bob);
        for (uint256 i = 0; i < dna.length; i++) {
            assertLe(dna[i].percentage, 10000);
        }
    }
}
