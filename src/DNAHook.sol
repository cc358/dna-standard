// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

import {BaseHook} from "@openzeppelin/uniswap-hooks/src/base/BaseHook.sol";
import {BaseHookFee} from "@openzeppelin/uniswap-hooks/src/fee/BaseHookFee.sol";
import {CurrencySettler} from "@openzeppelin/uniswap-hooks/src/utils/CurrencySettler.sol";

import {IDNAHook} from "./interfaces/IDNAHook.sol";
import {DNAMath} from "./libraries/DNAMath.sol";

/**
 * @title DNAHook
 * @notice ERC-20 token whose every *direct* (wallet-to-wallet) transfer mixes the
 *         sender's "DNA" into the receiver's, plus a Uniswap V4 hook that takes a 1%
 *         developer fee on swaps. Designed for Base mainnet.
 *
 * @dev Key design decisions (see docs/SPEC.md + STATUS.md):
 *      - DNA is updated ONLY on direct transfers. Pool-routed transfers (to/from the
 *        PoolManager or this contract) are exempt, so buys/sells/liquidity never染色 DNA.
 *        A fresh holder's gene is [self 100%] (matches SPEC example 1).
 *      - The 1% fee is taken on the swap's OUTPUT currency via the audited OZ
 *        {BaseHookFee} (afterSwap + ERC-6909 claims). Buys accrue DNA to the dev,
 *        sells accrue WETH. {handleHookFees} redeems accrued fees to {DEVELOPER}.
 *      - All state is immutable: no setters, no pause, no upgradeability, no pre-mint
 *        to the developer beyond the one-shot full-supply mint that seeds the LP.
 */
contract DNAHook is ERC20, BaseHookFee, IDNAHook {
    using CurrencySettler for Currency;

    /// @notice Full fixed supply, minted once to the developer to seed the LP.
    uint256 public constant TOTAL_SUPPLY_CAP = 210_000 ether;

    /// @notice 1% expressed in hundredths of a bip (1e6 = 100%), as required by {BaseHookFee}.
    uint24 public constant DEV_TAX_PIPS = 10_000;

    /// @notice Recipient of all swap fees and initial supply. Immutable.
    address public immutable DEVELOPER;

    /// @dev holder => ordered DNA segments (sum of percentages == 10000 when non-empty).
    mapping(address => DNASegment[]) private _dna;

    /// @dev holder => ancestor => percentage (bps). Mirror of {_dna} for O(1) reads.
    mapping(address => mapping(address => uint16)) public dnaPercentage;

    error InvalidDeveloper();

    constructor(IPoolManager _poolManager, address _developer) ERC20("DNA", "DNA") BaseHook(_poolManager) {
        if (_developer == address(0)) revert InvalidDeveloper();
        DEVELOPER = _developer;
        // R1 fix: mint to the developer (NEVER msg.sender — under CREATE2 hook mining
        // msg.sender is the factory, which would strand the entire supply).
        _mint(_developer, TOTAL_SUPPLY_CAP);
    }

    // =========================================================================
    // V4 fee hook (output-currency tax via audited BaseHookFee)
    // =========================================================================

    /// @inheritdoc BaseHookFee
    function _getHookFee(address, PoolKey calldata, SwapParams calldata, BalanceDelta, bytes calldata)
        internal
        pure
        override
        returns (uint24)
    {
        return DEV_TAX_PIPS;
    }

    /// @notice Redeem accrued ERC-6909 fee claims for the given currencies to the DEVELOPER.
    /// @dev Permissionless: funds can only ever go to the immutable DEVELOPER, so there is
    ///      nothing to gate. Anyone may trigger a sweep.
    function handleHookFees(Currency[] memory currencies) public override {
        // The unlock return value carries no data we need; fees are swept in unlockCallback.
        // slither-disable-next-line unused-return
        poolManager.unlock(abi.encode(currencies));
    }

    /// @dev PoolManager unlock callback: burn the hook's claims and send real tokens to DEVELOPER.
    function unlockCallback(bytes calldata data) external onlyPoolManager returns (bytes memory) {
        Currency[] memory currencies = abi.decode(data, (Currency[]));
        address developer = DEVELOPER;
        // Bounded loop over a caller-supplied currency list (typically 1-2 entries);
        // funds can only go to the immutable DEVELOPER, so there is no value extraction risk.
        // slither-disable-start calls-loop
        for (uint256 i = 0; i < currencies.length; i++) {
            uint256 amount = poolManager.balanceOf(address(this), currencies[i].toId());
            if (amount > 0) {
                currencies[i].settle(poolManager, address(this), amount, true); // burn ERC-6909 claims
                currencies[i].take(poolManager, developer, amount, false); // take underlying tokens
            }
        }
        // slither-disable-end calls-loop
        return "";
    }

    // =========================================================================
    // ERC-20 with DNA tracking on direct transfers
    // =========================================================================

    /// @dev Overrides OZ ERC20 to mix DNA after every direct (non-pool) transfer.
    function _update(address from, address to, uint256 value) internal override {
        uint256 receiverBalanceBefore = balanceOf(to);

        super._update(from, to, value);

        // Mint/burn (zero address) and any pool-routed movement are exempt from DNA mixing.
        if (value != 0 && from != address(0) && to != address(0) && !_dnaExempt(from) && !_dnaExempt(to)) {
            _onReceive(to, from, value, receiverBalanceBefore);
        }
    }

    /// @dev Pool-routed transfers (to/from the PoolManager or this hook) do not染色 DNA.
    function _dnaExempt(address account) internal view returns (bool) {
        return account == address(poolManager) || account == address(this);
    }

    function _onReceive(address receiver, address sender, uint256 amount, uint256 receiverBalanceBefore) internal {
        uint16 influence = DNAMath.calculateInfluence(receiverBalanceBefore, amount);
        DNASegment[] memory senderDNA = _senderDNAForMerge(sender);
        DNAMath.mergeDNA(_dna[receiver], senderDNA, influence, dnaPercentage, receiver);
        emit DNAUpdated(receiver, sender, influence);
    }

    /// @dev A sender with no DNA history contributes a fresh [self 100%] gene.
    function _senderDNAForMerge(address sender) internal view returns (DNASegment[] memory dna) {
        dna = _dna[sender];
        if (dna.length == 0) {
            dna = new DNASegment[](1);
            dna[0] = DNASegment({ancestor: sender, percentage: DNAMath.MAX_PERCENTAGE});
        }
    }

    // =========================================================================
    // Views (IDNAHook)
    // =========================================================================

    function getDNA(address holder) external view returns (DNASegment[] memory) {
        return _dna[holder];
    }

    function getDNAPercentage(address holder, address ancestor) external view returns (uint16) {
        return dnaPercentage[holder][ancestor];
    }

    function totalDNASegments(address holder) external view returns (uint256) {
        return _dna[holder].length;
    }
}
