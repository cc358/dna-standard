// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IDNAHook} from "../interfaces/IDNAHook.sol";

/// @title DNAMath
/// @notice Core gene-mixing math for DNA Pool. Operates on a holder's DNA array
///         plus the `dnaPercentage[holder][ancestor]` mirror mapping, which is kept
///         in sync with the array at all times so reads (e.g. recipe checks) are O(1).
/// @dev    Invariant maintained by `mergeDNA`: for any non-empty DNA, the sum of all
///         segment percentages equals exactly MAX_PERCENTAGE (10000). Empty DNA = 0.
library DNAMath {
    uint16 internal constant MAX_PERCENTAGE = 10000; // 100% in basis points
    uint16 internal constant MAX_DNA_SEGMENTS = 64; // owner decision: keep 64 (Base gas is cheap)
    uint16 internal constant DUST_THRESHOLD = 10; // 0.1% — segments below this are pruned

    /// @notice Influence (bps) of an incoming gene, given the receiver's balance before receipt.
    /// @dev First receipt (balance 0) => 100%. Tiny amounts truncate to 0 (anti 1-wei spam).
    function calculateInfluence(uint256 receiverBalanceBefore, uint256 amountReceived)
        internal
        pure
        returns (uint16 influence)
    {
        if (receiverBalanceBefore == 0) {
            return MAX_PERCENTAGE;
        }
        uint256 total = receiverBalanceBefore + amountReceived;
        // safe: amountReceived < total => result < MAX_PERCENTAGE (10000), fits uint16.
        // forge-lint: disable-next-line(unsafe-typecast)
        influence = uint16((amountReceived * MAX_PERCENTAGE) / total);
    }

    /// @notice Mix `senderDNA` into `receiverDNA` with weight `newInfluence` (bps).
    /// @dev Steps: scale existing -> prune dust -> add sender shares -> prune dust ->
    ///      enforce 64-segment cap -> normalize to exactly 10000.
    function mergeDNA(
        IDNAHook.DNASegment[] storage receiverDNA,
        IDNAHook.DNASegment[] memory senderDNA,
        uint16 newInfluence,
        mapping(address => mapping(address => uint16)) storage dnaPercentage,
        address receiver
    ) internal {
        uint16 oldPreservation = MAX_PERCENTAGE - newInfluence; // newInfluence is always <= 10000

        // Step 1: shrink receiver's existing genes by the preservation factor.
        uint256 len = receiverDNA.length;
        for (uint256 i = 0; i < len; i++) {
            // safe: percentage <= 10000 and oldPreservation <= 10000 => result <= 10000.
            // forge-lint: disable-next-line(unsafe-typecast)
            uint16 scaled = uint16((uint256(receiverDNA[i].percentage) * oldPreservation) / MAX_PERCENTAGE);
            receiverDNA[i].percentage = scaled;
            dnaPercentage[receiver][receiverDNA[i].ancestor] = scaled;
        }

        // Step 1.5: prune dust now so `dnaPercentage == 0` reliably means "not in array"
        // before we start merging (prevents duplicate segments for a re-introduced ancestor).
        _removeDustSegments(receiverDNA, dnaPercentage, receiver);

        // Step 2: add the sender's genes, scaled by the new influence.
        uint256 sLen = senderDNA.length;
        for (uint256 j = 0; j < sLen; j++) {
            address ancestor = senderDNA[j].ancestor;
            // safe: percentage <= 10000 and newInfluence <= 10000 => result <= 10000.
            // forge-lint: disable-next-line(unsafe-typecast)
            uint16 contribution = uint16((uint256(senderDNA[j].percentage) * newInfluence) / MAX_PERCENTAGE);
            if (contribution == 0) continue;

            uint16 existing = dnaPercentage[receiver][ancestor];
            uint16 combined = existing + contribution;
            if (existing > 0) {
                _updateExistingSegment(receiverDNA, ancestor, combined);
            } else {
                receiverDNA.push(IDNAHook.DNASegment({ancestor: ancestor, percentage: combined}));
            }
            dnaPercentage[receiver][ancestor] = combined;
        }

        // Step 3: prune dust again (tiny sender contributions that didn't merge into a larger share).
        _removeDustSegments(receiverDNA, dnaPercentage, receiver);

        // Step 4: enforce the 64-segment cap, evicting the smallest each time.
        while (receiverDNA.length > MAX_DNA_SEGMENTS) {
            _removeSmallestSegment(receiverDNA, dnaPercentage, receiver);
        }

        // Step 5: normalize so the surviving segments sum to exactly 10000.
        _normalize(receiverDNA, dnaPercentage, receiver);
    }

    // ---------------------------------------------------------------------
    // Internal helpers
    // ---------------------------------------------------------------------

    function _updateExistingSegment(IDNAHook.DNASegment[] storage dna, address ancestor, uint16 newPercentage)
        private
    {
        uint256 len = dna.length;
        for (uint256 i = 0; i < len; i++) {
            if (dna[i].ancestor == ancestor) {
                dna[i].percentage = newPercentage;
                return;
            }
        }
    }

    function _removeDustSegments(
        IDNAHook.DNASegment[] storage dna,
        mapping(address => mapping(address => uint16)) storage dnaPercentage,
        address holder
    ) private {
        uint256 i = 0;
        while (i < dna.length) {
            if (dna[i].percentage < DUST_THRESHOLD) {
                dnaPercentage[holder][dna[i].ancestor] = 0;
                dna[i] = dna[dna.length - 1];
                dna.pop();
            } else {
                i++;
            }
        }
    }

    function _removeSmallestSegment(
        IDNAHook.DNASegment[] storage dna,
        mapping(address => mapping(address => uint16)) storage dnaPercentage,
        address holder
    ) private {
        uint256 smallestIdx = 0;
        uint16 smallestPct = dna[0].percentage;
        uint256 len = dna.length;
        for (uint256 i = 1; i < len; i++) {
            if (dna[i].percentage < smallestPct) {
                smallestPct = dna[i].percentage;
                smallestIdx = i;
            }
        }
        dnaPercentage[holder][dna[smallestIdx].ancestor] = 0;
        dna[smallestIdx] = dna[dna.length - 1];
        dna.pop();
    }

    /// @dev Scales every segment to sum to MAX_PERCENTAGE, assigning the truncation
    ///      remainder to the largest segment so the total is exactly 10000.
    function _normalize(
        IDNAHook.DNASegment[] storage dna,
        mapping(address => mapping(address => uint16)) storage dnaPercentage,
        address holder
    ) private {
        uint256 len = dna.length;
        if (len == 0) return;

        uint256 total = 0;
        for (uint256 i = 0; i < len; i++) {
            total += dna[i].percentage;
        }
        if (total == 0) return;

        uint256 sum = 0;
        uint256 largestIdx = 0;
        uint16 largestVal = 0;
        for (uint256 i = 0; i < len; i++) {
            // safe: percentage <= total => result <= MAX_PERCENTAGE (10000), fits uint16.
            // forge-lint: disable-next-line(unsafe-typecast)
            uint16 scaled = uint16((uint256(dna[i].percentage) * MAX_PERCENTAGE) / total);
            dna[i].percentage = scaled;
            dnaPercentage[holder][dna[i].ancestor] = scaled;
            sum += scaled;
            if (scaled >= largestVal) {
                largestVal = scaled;
                largestIdx = i;
            }
        }

        // Distribute the rounding remainder (always >= 0 after flooring) to the largest segment.
        if (sum < MAX_PERCENTAGE) {
            // safe: (MAX_PERCENTAGE - sum) is a small flooring remainder (< segment count <= 64).
            // forge-lint: disable-next-line(unsafe-typecast)
            uint16 fixedVal = dna[largestIdx].percentage + uint16(MAX_PERCENTAGE - sum);
            dna[largestIdx].percentage = fixedVal;
            dnaPercentage[holder][dna[largestIdx].ancestor] = fixedVal;
        }
    }
}
