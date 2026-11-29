// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {
    ReentrancyGuardTransient
} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import { Deed, Ruling, Status } from "../interfaces/IShipped.sol";

/// The slice of the registry the Ledger treasury reads and calls.
interface ILedgerRegistry {
    function getDeed(uint256 deedId) external view returns (Deed memory);
    function treasury() external view returns (address);
    function owed(address account, address asset) external view returns (uint256);
    function withdraw(address asset) external returns (uint256);
    function MAX_VERIFIER_SHARE_BPS() external view returns (uint16);
}

/// The slice of the Shipped Ledger collection it reads: an ERC-721 whose pieces are numbered from
/// 1 to `MAX_SUPPLY` in the order they are minted, with an optional end to minting.
interface ILedgerCollection {
    function ownerOf(uint256 tokenId) external view returns (address);
    function totalSupply() external view returns (uint256);
    function MAX_SUPPLY() external view returns (uint256);
    function END_TIME() external view returns (uint64);
}

/// Shipped's treasury, once the registry names it, paying each bond's fee to that bond's page.
///
/// The registry takes its fee only from what a settled bond releases to its creator, and credits it
/// to whatever address is its treasury at that moment. Named as the treasury, this contract pays
/// each such fee out once: `PAGE_SHARE_BPS` of it to the holder of piece k of the Shipped Ledger,
/// the collection in which piece k stands for bond No. k, and the rest to `HOUSE`. Bonds are
/// numbered from the registry's `FIRST_BOND`, so piece 1 is that bond's page. A bond with no page
/// (a test bond before `FIRST_BOND`, a number past the collection's supply, or a piece never minted
/// once minting has closed) sends the page's share to `UNCLAIMED`. A page not minted yet while minting is still open
/// waits: the fee is paid to whoever mints it.
///
/// Each fee is recomputed from the registry's record of the bond, with the registry's own
/// arithmetic, so nothing off chain says what a page is owed. Only bonds settled while this contract
/// was the treasury are paid: after `activate`, which checks that the registry names it, and before
/// `retire`, which checks that it no longer does. Naming another treasury therefore goes in one
/// transaction with `retire`; a bond settled in the same second as either step is not paid, since
/// its fee may have been credited elsewhere.
///
/// There is no owner and nothing can be changed after deployment.
contract LedgerTreasury is ReentrancyGuardTransient {
    using SafeERC20 for IERC20;

    uint256 public constant BPS = 10_000;

    ILedgerRegistry public immutable REGISTRY;
    ILedgerCollection public immutable LEDGER;
    /// The share of each bond's fee paid to its page, in basis points.
    uint16 public immutable PAGE_SHARE_BPS;
    /// Where the rest of each fee goes.
    address public immutable HOUSE;
    /// Where a page's share goes when the bond has no page to pay.
    address public immutable UNCLAIMED;
    /// The registry's bond that is No. 1, the bond of piece 1.
    uint256 public immutable FIRST_BOND;
    /// The registry's cap on a verifier's fee, read once so a payout uses the registry's own figure.
    uint16 public immutable MAX_VERIFIER_SHARE_BPS;

    /// When the registry was first seen naming this contract its treasury; zero until then.
    uint64 public activatedAt;
    /// When the registry was first seen naming another treasury after that; zero until then.
    uint64 public retiredAt;
    /// Whether a bond's fee has been paid out.
    mapping(uint256 deedId => bool) public paid;

    error ZeroAddress();
    error FirstBondZero();
    error ShareTooHigh();
    error NotTreasury();
    error StillTreasury();
    error NotActive();
    error AlreadyActive();
    error AlreadyRetired();
    error AlreadyPaid();
    error NotSettled();
    error NotThisTreasury();
    error PageNotMinted();

    event Activated(uint64 at);
    event Retired(uint64 at);
    /// `toPage` went to `page`, the holder of the bond's piece or `UNCLAIMED`, and `toHouse` to the
    /// house, in `asset`.
    event Paid(
        uint256 indexed deedId,
        address indexed page,
        address indexed asset,
        uint256 toPage,
        uint256 toHouse
    );

    constructor(
        ILedgerRegistry registry,
        ILedgerCollection ledger,
        uint16 pageShareBps,
        address house,
        address unclaimed,
        uint256 firstBond
    ) {
        if (
            address(registry) == address(0) || address(ledger) == address(0) || house == address(0)
                || unclaimed == address(0)
        ) revert ZeroAddress();
        if (pageShareBps > BPS) revert ShareTooHigh();
        if (firstBond == 0) revert FirstBondZero();
        REGISTRY = registry;
        LEDGER = ledger;
        PAGE_SHARE_BPS = pageShareBps;
        HOUSE = house;
        UNCLAIMED = unclaimed;
        FIRST_BOND = firstBond;
        MAX_VERIFIER_SHARE_BPS = registry.MAX_VERIFIER_SHARE_BPS();
    }

    /// Start paying, once the registry names this contract its treasury. Anyone may call it; the
    /// owner of the registry calls it in the same transaction that names this contract.
    function activate() external {
        if (activatedAt != 0) revert AlreadyActive();
        if (REGISTRY.treasury() != address(this)) revert NotTreasury();
        activatedAt = uint64(block.timestamp);
        emit Activated(activatedAt);
    }

    /// Stop counting new bonds, once the registry names another treasury. Bonds settled before
    /// stay payable.
    function retire() external {
        if (activatedAt == 0) revert NotActive();
        if (retiredAt != 0) revert AlreadyRetired();
        if (REGISTRY.treasury() == address(this)) revert StillTreasury();
        retiredAt = uint64(block.timestamp);
        emit Retired(retiredAt);
    }

    /// Pay out a settled bond's fee: the page's share to the holder of its piece (or `UNCLAIMED`),
    /// the rest to the house. Anyone may call it, once per bond.
    function pay(uint256 deedId) external nonReentrant {
        if (activatedAt == 0) revert NotActive();
        // Named elsewhere without `retire`, the treasury cannot tell which fees reached it.
        if (retiredAt == 0 && REGISTRY.treasury() != address(this)) revert NotTreasury();
        if (paid[deedId]) revert AlreadyPaid();
        Deed memory d = REGISTRY.getDeed(deedId);
        if (d.status != Status.Settled) revert NotSettled();
        if (!_withinTerm(d.settledAt)) revert NotThisTreasury();
        (address page, bool ready) = pageOf(deedId);
        if (!ready) revert PageNotMinted();

        paid[deedId] = true;
        address asset = d.terms.asset;
        uint256 fee = _feeOf(d);
        uint256 toPage = fee * PAGE_SHARE_BPS / BPS;
        uint256 toHouse = fee - toPage;
        if (fee != 0) {
            if (REGISTRY.owed(address(this), asset) != 0) REGISTRY.withdraw(asset);
            if (toPage != 0) IERC20(asset).safeTransfer(page, toPage);
            if (toHouse != 0) IERC20(asset).safeTransfer(HOUSE, toHouse);
        }
        emit Paid(deedId, page, asset, toPage, toHouse);
    }

    /// The fee the registry took on a settled bond, and its asset. Zero for a bond that released
    /// nothing to its creator.
    function feeOf(uint256 deedId) external view returns (address asset, uint256 fee) {
        Deed memory d = REGISTRY.getDeed(deedId);
        if (d.status != Status.Settled) revert NotSettled();
        return (d.terms.asset, _feeOf(d));
    }

    /// Who a bond's page share goes to now, and whether it can be paid yet: the holder of the
    /// bond's piece, or `UNCLAIMED` when the bond has no page. Not ready while its piece is still
    /// to be minted.
    function pageOf(uint256 deedId) public view returns (address page, bool ready) {
        if (deedId < FIRST_BOND) return (UNCLAIMED, true);
        uint256 piece = deedId - FIRST_BOND + 1;
        if (piece > LEDGER.MAX_SUPPLY()) return (UNCLAIMED, true);
        if (piece <= LEDGER.totalSupply()) return (LEDGER.ownerOf(piece), true);
        uint64 end = LEDGER.END_TIME();
        if (end != 0 && block.timestamp > end) return (UNCLAIMED, true);
        return (address(0), false);
    }

    /// Whether a bond can be paid now: settled while this contract was the treasury, not paid yet,
    /// with its page ready.
    function canPay(uint256 deedId) external view returns (bool) {
        if (activatedAt == 0 || paid[deedId]) return false;
        if (retiredAt == 0 && REGISTRY.treasury() != address(this)) return false;
        Deed memory d = REGISTRY.getDeed(deedId);
        if (d.status != Status.Settled || !_withinTerm(d.settledAt)) return false;
        (, bool ready) = pageOf(deedId);
        return ready;
    }

    function _withinTerm(uint64 settledAt) private view returns (bool) {
        return settledAt > activatedAt && (retiredAt == 0 || settledAt < retiredAt);
    }

    /// The registry's settlement arithmetic (`ShippedDeeds._settle`), read from its record.
    function _feeOf(Deed memory d) private view returns (uint256) {
        uint256 total = d.balance;
        uint256 verifierFee;
        if (_paidVerifier(d)) {
            uint256 ceiling = total * MAX_VERIFIER_SHARE_BPS / BPS;
            verifierFee = d.terms.verifierFee < ceiling ? d.terms.verifierFee : ceiling;
        }
        uint256 net = total - verifierFee;
        uint256 toRemainder = net * d.remainderBps / BPS;
        return toRemainder * d.feeBps / BPS;
    }

    /// `ShippedDeeds._paysVerifier`.
    function _paidVerifier(Deed memory d) private pure returns (bool) {
        if (d.overturned || d.terms.verifierFee == 0) return false;
        if (d.ruledBy != d.terms.verifier && d.ruledBy != d.terms.backupVerifier) return false;
        Ruling kind = d.ruling;
        return kind == Ruling.Accepted || kind == Ruling.Rejected || kind == Ruling.Partial
            || kind == Ruling.Invalid;
    }
}
