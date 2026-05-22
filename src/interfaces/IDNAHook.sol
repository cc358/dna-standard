// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title IDNAHook
/// @notice Public surface of the DNA-tracking ERC-20 / V4 hook.
interface IDNAHook {
    /// @notice One ancestor's share of a holder's DNA, in basis points (10000 = 100%).
    /// @dev Packs into a single storage slot: address(20) + uint16(2).
    struct DNASegment {
        address ancestor;
        uint16 percentage;
    }

    event DNAUpdated(address indexed holder, address indexed newGene, uint16 influence);
    event DevTaxCollected(address indexed payer, uint256 amount, bool isBuy);
    event RewardClaimed(uint256 indexed recipeId, address indexed claimer);

    function getDNA(address holder) external view returns (DNASegment[] memory);
    function getDNAPercentage(address holder, address ancestor) external view returns (uint16);
    function totalDNASegments(address holder) external view returns (uint256);
}
