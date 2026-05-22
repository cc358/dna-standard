// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IDNAHook} from "../src/interfaces/IDNAHook.sol";
import {DNAMath} from "../src/libraries/DNAMath.sol";

/// @notice Test-only contract that mirrors the real DNAHook storage layout
///         (DNA array + percentage mirror mapping) so DNAMath can be exercised
///         against real storage exactly as the production contract will use it.
contract DNAMathHarness {
    mapping(address => IDNAHook.DNASegment[]) internal _dna;
    mapping(address => mapping(address => uint16)) public dnaPercentage;

    /// @notice Simulate `receiver` getting `amount` tokens from a sender whose DNA is `senderDNA`,
    ///         given the receiver's balance before receipt.
    function applyReceive(
        address receiver,
        uint256 receiverBalanceBefore,
        uint256 amount,
        IDNAHook.DNASegment[] memory senderDNA
    ) external {
        uint16 influence = DNAMath.calculateInfluence(receiverBalanceBefore, amount);
        DNAMath.mergeDNA(_dna[receiver], senderDNA, influence, dnaPercentage, receiver);
    }

    /// @notice Lower-level entry: merge with an explicit influence (for targeted tests).
    function applyMerge(address receiver, IDNAHook.DNASegment[] memory senderDNA, uint16 influence) external {
        DNAMath.mergeDNA(_dna[receiver], senderDNA, influence, dnaPercentage, receiver);
    }

    /// @notice Helper to model a fresh sender: if they have no DNA, their gene is [self 100%].
    function senderDNAOf(address sender) public view returns (IDNAHook.DNASegment[] memory dna) {
        dna = _dna[sender];
        if (dna.length == 0) {
            dna = new IDNAHook.DNASegment[](1);
            dna[0] = IDNAHook.DNASegment({ancestor: sender, percentage: DNAMath.MAX_PERCENTAGE});
        }
    }

    function getDNA(address holder) external view returns (IDNAHook.DNASegment[] memory) {
        return _dna[holder];
    }

    function len(address holder) external view returns (uint256) {
        return _dna[holder].length;
    }

    function sum(address holder) external view returns (uint256 s) {
        IDNAHook.DNASegment[] storage dna = _dna[holder];
        for (uint256 i = 0; i < dna.length; i++) {
            s += dna[i].percentage;
        }
    }

    function pctOf(address holder, address ancestor) external view returns (uint16) {
        return dnaPercentage[holder][ancestor];
    }
}
