// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ERC721 } from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { Ownable2Step } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {
    Deed,
    IDeedRenderer,
    IMilestoneCheck,
    IRefundVault,
    IShippedRecords,
    ProjectKind,
    Ruling,
    Status,
    Terms
} from "./interfaces/IShipped.sol";

/// Money locked behind a promise to ship.
///
/// A creator opens a deed: a milestone, a deadline, an escrow in one ERC-20, and a named verifier
/// (or an on-chain check). Two tokens mark the two sides of the escrow. The remainder, held by the
/// creator, is paid what the ruling gives the creator. The reversion, held by the refund vault
/// for the project's holders or by a named address, is paid the rest. When the deed settles both
/// tokens burn and a record of the outcome is minted to the creator in `ShippedRecords`.
///
/// Every term is fixed when the deed is opened. No role can move escrow, change a split or rule a
/// deed it was not named on. The owner can only list escrow assets, set the protocol fee for deeds
/// opened afterwards, set where that fee is paid, pause the opening of new deeds and change how
/// tokens render.
///
/// A holder refund is allocated off chain from public transfer history and published to the
/// `RefundVault`, where it waits out a public review before it can be claimed; the vault states
/// who can do what with a refund. An on-chain check is only as good as the state it reads: it must
/// read something that cannot be created and undone inside one transaction, such as a supply that
/// only grows or a flag that is set once. A mark on a check can be re-sampled by anyone while it
/// waits out `CHECK_HOLD`, and lapses if the check no longer holds.
///
/// Both tokens are soulbound in this version: the side that is paid is the side named at creation.
/// A later version can make the remainder tradeable once its terms are designed; it will be a new
/// deployment, and deeds opened here keep these rules for good.
contract ShippedDeeds is ERC721, Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint16 public constant BPS = 10_000;
    uint16 public constant MAX_FEE_BPS = 500;
    uint256 public constant MAX_TITLE = 96;
    uint256 public constant MAX_MILESTONE = 2_048;
    uint256 public constant MAX_CHECK_DATA = 1_024;
    uint256 public constant MAX_EXCLUDED = 32;
    uint64 public constant MIN_LEAD = 10 minutes;
    uint64 public constant MAX_TERM = 3 * 365 days;
    uint32 public constant MIN_WINDOW = 1 hours;
    uint32 public constant MAX_WINDOW = 60 days;
    /// A check must still hold this long after it was first seen met, so it cannot be met for
    /// one block with borrowed money.
    uint64 public constant CHECK_HOLD = 1 hours;
    /// How long after the hold a met check can be confirmed before the mark lapses.
    uint64 public constant CHECK_CONFIRM = 1 days;
    uint256 public constant CHECK_GAS = 1_000_000;
    /// The most a verifier's fee can take of the escrow, whatever the terms say, so a fee can never
    /// become a way to divert a refund.
    uint16 public constant MAX_VERIFIER_SHARE_BPS = 1_000;

    IRefundVault public immutable VAULT;
    IShippedRecords public immutable RECORDS;

    address public treasury;
    uint16 public feeBps;
    bool public creationPaused;
    address public renderer;
    mapping(address asset => bool) public assetAllowed;

    // The four counters below count every deed, including deeds opened with no escrow and deeds
    // whose creator also controls the verifier. Anyone can raise them for the cost of gas, so they
    // measure nothing a creator could not produce alone and must never be the target of a check.

    /// Deeds opened so far. Ids run from 1 to this number.
    uint256 public deedCount;
    /// Deeds settled so far, by any outcome.
    uint256 public settledCount;
    /// Settled deeds that somebody ruled on, as opposed to deeds that ran out their windows.
    uint256 public settledByRulingCount;
    /// Settled deeds accepted by a ruling or proven by a check. Silence and a voided milestone
    /// never count, whatever they pay.
    uint256 public deliveredCount;

    /// What each account can withdraw, per asset.
    mapping(address account => mapping(address asset => uint256)) public owed;
    /// Everything this contract owes in an asset: open escrow, appeal bonds and `owed`.
    mapping(address asset => uint256) public liabilities;

    mapping(uint256 deedId => Deed) private _deeds;

    event DeedCreated(
        uint256 indexed deedId,
        address indexed creator,
        address indexed project,
        Terms terms,
        uint256 deposit,
        uint16 feeBps
    );
    event Funded(uint256 indexed deedId, address indexed from, uint256 amount, uint256 balance);
    event EvidencePosted(
        uint256 indexed deedId, address indexed by, string uri, bytes32 contentHash
    );
    event CheckMarked(uint256 indexed deedId, address indexed by);
    event CheckLapsed(uint256 indexed deedId);
    event Ruled(
        uint256 indexed deedId,
        address indexed by,
        Ruling ruling,
        uint16 remainderBps,
        string reason
    );
    event Appealed(uint256 indexed deedId, address indexed appellant, uint256 bond, string reason);
    event AppealDecided(
        uint256 indexed deedId,
        address indexed panel,
        bool overturned,
        uint16 remainderBps,
        string reason
    );
    event AppealLapsed(uint256 indexed deedId);
    event Settled(
        uint256 indexed deedId,
        Ruling ruling,
        uint16 remainderBps,
        uint256 toRemainder,
        uint256 toReversion,
        uint256 verifierFee,
        uint256 protocolFee
    );
    event Credited(address indexed account, address indexed asset, uint256 amount);
    event Withdrawn(address indexed account, address indexed asset, uint256 amount);
    event TreasurySet(address treasury);
    event FeeSet(uint16 feeBps);
    event AssetSet(address indexed asset, bool allowed);
    event CreationPausedSet(bool paused);
    event RendererSet(address renderer);

    error AssetNotAllowed();
    error CreationIsPaused();
    error InvalidTitle();
    error InvalidMilestone();
    error InvalidEvidence();
    error InvalidDeadline();
    error InvalidVerifier();
    error InvalidProject();
    error InvalidRefund();
    error InvalidCheck();
    error InvalidWindow();
    error InvalidAppeal();
    error InvalidSplit();
    error InvalidFee();
    error ZeroAddress();
    error UnknownDeed();
    error NotOpen();
    error NotRuled();
    error NotAppealed();
    error NotCreator();
    error NotVerifier();
    error NotPanel();
    error NotPoster();
    error PanelCannotAppeal();
    error TooEarly();
    error WindowClosed();
    error PartialNotAllowed();
    error NoCheck();
    error CheckNotMet();
    error NotMarked();
    error NothingOwed();
    error TransferMismatch();
    error Soulbound();
    error InsufficientGas();

    constructor(
        address owner_,
        address treasury_,
        IRefundVault vault,
        IShippedRecords records,
        uint16 feeBps_
    ) ERC721("Shipped Deeds", "DEED") Ownable(owner_) {
        if (treasury_ == address(0) || address(vault) == address(0) || address(records) == address(0))
        {
            revert ZeroAddress();
        }
        if (feeBps_ > MAX_FEE_BPS) revert InvalidFee();
        treasury = treasury_;
        feeBps = feeBps_;
        VAULT = vault;
        RECORDS = records;
        emit TreasurySet(treasury_);
        emit FeeSet(feeBps_);
    }

    /// Open a deed on the caller's behalf and optionally lock a first deposit.
    /// The caller becomes the creator and receives the remainder token.
    function create(Terms calldata t, uint256 deposit)
        external
        nonReentrant
        returns (uint256 deedId)
    {
        if (creationPaused) revert CreationIsPaused();
        _validate(t);
        deedId = ++deedCount;
        Deed storage d = _deeds[deedId];
        d.creator = msg.sender;
        d.status = Status.Open;
        d.feeBps = feeBps;
        d.createdAt = uint64(block.timestamp);
        _store(d.terms, t);
        if (deposit > 0) {
            uint256 arrived = _pull(t.asset, msg.sender, deposit);
            d.balance = arrived;
        }
        _mint(msg.sender, deedId * 2);
        _mint(t.refundTo == address(0) ? address(VAULT) : t.refundTo, deedId * 2 + 1);
        emit DeedCreated(deedId, msg.sender, t.project, t, d.balance, d.feeBps);
    }

    /// Add to a deed's escrow while it is open. Anyone may, so a fee split can pass on its share.
    function fund(uint256 deedId, uint256 amount) external nonReentrant {
        Deed storage d = _open(deedId);
        if (amount == 0) revert TransferMismatch();
        uint256 arrived = _pull(d.terms.asset, msg.sender, amount);
        d.balance += arrived;
        emit Funded(deedId, msg.sender, arrived, d.balance);
    }

    /// Point at what was delivered. The creator, the verifiers and the panel may post. The chain
    /// keeps the link and its hash; the content lives wherever the link points.
    function postEvidence(uint256 deedId, string calldata uri, bytes32 contentHash) external {
        Deed storage d = _deeds[deedId];
        if (d.status == Status.None) revert UnknownDeed();
        if (d.status == Status.Settled) revert NotOpen();
        Terms storage t = d.terms;
        if (
            msg.sender != d.creator && msg.sender != t.verifier && msg.sender != t.backupVerifier
                && msg.sender != t.appealPanel
        ) revert NotPoster();
        if (bytes(uri).length == 0 || bytes(uri).length > MAX_MILESTONE) revert InvalidEvidence();
        emit EvidencePosted(deedId, msg.sender, uri, contentHash);
    }

    /// The verifier's or the backup's ruling, as the creator's share in basis points.
    ///
    /// The verifier may accept at any time up to the end of its grace, and may reject or rule a
    /// partial delivery only once the deadline has passed. The backup may rule only after the
    /// verifier's grace has run out, and only until its own has.
    function rule(uint256 deedId, uint16 remainderBps, string calldata reason)
        external
        nonReentrant
    {
        Deed storage d = _open(deedId);
        Terms storage t = d.terms;
        uint256 verifierEnd = uint256(t.deadline) + t.verifierGrace;
        if (msg.sender == t.verifier) {
            if (block.timestamp > verifierEnd) revert WindowClosed();
            if (remainderBps != BPS && block.timestamp <= t.deadline) revert TooEarly();
        } else if (msg.sender == t.backupVerifier) {
            if (block.timestamp <= verifierEnd) revert TooEarly();
            if (block.timestamp > verifierEnd + t.backupGrace) revert WindowClosed();
        } else {
            revert NotVerifier();
        }
        _checkSplit(t, remainderBps);
        _decide(deedId, d, _kindOf(remainderBps), remainderBps, msg.sender, reason);
    }

    /// The milestone can no longer be judged: the thing it measured stopped existing, or the
    /// terms turned out to be ambiguous. Settles at the default split, like silence would. Like a
    /// rejection, it waits for the deadline: before it, a verifier can only accept.
    function ruleInvalid(uint256 deedId, string calldata reason) external nonReentrant {
        Deed storage d = _open(deedId);
        Terms storage t = d.terms;
        uint256 verifierEnd = uint256(t.deadline) + t.verifierGrace;
        if (msg.sender == t.verifier) {
            if (block.timestamp <= t.deadline) revert TooEarly();
            if (block.timestamp > verifierEnd) revert WindowClosed();
        } else if (msg.sender == t.backupVerifier) {
            if (block.timestamp <= verifierEnd) revert TooEarly();
            if (block.timestamp > verifierEnd + t.backupGrace) revert WindowClosed();
        } else {
            revert NotVerifier();
        }
        _decide(deedId, d, Ruling.Invalid, t.defaultRemainderBps, msg.sender, reason);
    }

    /// The creator gives up the milestone. Everything goes to the refund side, at once.
    function concede(uint256 deedId, string calldata reason) external nonReentrant {
        Deed storage d = _open(deedId);
        if (msg.sender != d.creator) revert NotCreator();
        _decide(deedId, d, Ruling.Conceded, 0, msg.sender, reason);
    }

    /// Record that the deed's on-chain check is met, or re-sample a mark that is waiting.
    ///
    /// Without a mark, anyone may set one up to the deadline if the check holds. With a mark,
    /// anyone may sample it again at any time, and it lapses if the check no longer holds: a
    /// check met only inside the transactions that marked and confirmed it does not survive a
    /// sample taken in between. The acceptance waits `CHECK_HOLD` after the mark.
    function markCheck(uint256 deedId) external {
        Deed storage d = _open(deedId);
        if (d.terms.check == address(0)) revert NoCheck();
        bool met = _checkMet(deedId, d);
        if (d.checkMetAt != 0) {
            if (!met) {
                d.checkMetAt = 0;
                emit CheckLapsed(deedId);
            }
            return;
        }
        if (block.timestamp > d.terms.deadline) revert WindowClosed();
        if (!met) revert CheckNotMet();
        d.checkMetAt = uint64(block.timestamp);
        emit CheckMarked(deedId, msg.sender);
    }

    /// Accept the deed if its check still holds after the hold. If it no longer holds, or the
    /// confirmation window has passed, the mark lapses and can be set again before the deadline.
    function confirmCheck(uint256 deedId) external nonReentrant returns (bool accepted) {
        Deed storage d = _open(deedId);
        uint64 markedAt = d.checkMetAt;
        if (markedAt == 0) revert NotMarked();
        if (block.timestamp < markedAt + CHECK_HOLD) revert TooEarly();
        if (block.timestamp > markedAt + CHECK_HOLD + CHECK_CONFIRM || !_checkMet(deedId, d)) {
            d.checkMetAt = 0;
            emit CheckLapsed(deedId);
            return false;
        }
        _decide(deedId, d, Ruling.CheckMet, BPS, d.terms.check, "");
        return true;
    }

    /// Nobody ruled in time. Anyone may settle the deed at the split fixed when it was opened.
    function settleDefault(uint256 deedId) external nonReentrant {
        Deed storage d = _open(deedId);
        if (block.timestamp <= _defaultAt(d)) revert TooEarly();
        Terms storage t = d.terms;
        d.ruling = Ruling.Default;
        d.remainderBps = t.defaultRemainderBps;
        d.ruledAt = uint64(block.timestamp);
        d.windowEnd = t.deadline;
        emit Ruled(deedId, address(0), Ruling.Default, t.defaultRemainderBps, "");
        _settle(deedId, d);
    }

    /// Contest a ruling within the appeal window by posting the deed's bond. Anyone may; the
    /// panel may not appeal to itself.
    function appeal(uint256 deedId, string calldata reason) external nonReentrant {
        Deed storage d = _deeds[deedId];
        if (d.status != Status.Ruled) revert NotRuled();
        Terms storage t = d.terms;
        if (msg.sender == t.appealPanel) revert PanelCannotAppeal();
        if (block.timestamp > uint256(d.ruledAt) + t.appealWindow) revert WindowClosed();
        uint256 bond = t.appealBond;
        if (_pull(t.asset, msg.sender, bond) != bond) revert TransferMismatch();
        d.appellant = msg.sender;
        d.appealedAt = uint64(block.timestamp);
        d.status = Status.Appealed;
        emit Appealed(deedId, msg.sender, bond, reason);
    }

    /// The panel's answer. Overturning sets a new split and returns the bond; upholding keeps the
    /// ruling and pays the bond to the panel. Either way the deed settles.
    function decideAppeal(
        uint256 deedId,
        bool overturn,
        uint16 remainderBps,
        string calldata reason
    ) external nonReentrant {
        Deed storage d = _deeds[deedId];
        if (d.status != Status.Appealed) revert NotAppealed();
        Terms storage t = d.terms;
        if (msg.sender != t.appealPanel) revert NotPanel();
        if (block.timestamp > uint256(d.appealedAt) + t.panelWindow) revert WindowClosed();
        if (overturn) {
            _checkSplit(t, remainderBps);
            d.overturned = true;
            d.remainderBps = remainderBps;
            d.ruling = _kindOf(remainderBps);
            _credit(d.appellant, t.asset, t.appealBond);
        } else {
            _credit(t.appealPanel, t.asset, t.appealBond);
        }
        emit AppealDecided(deedId, msg.sender, overturn, d.remainderBps, reason);
        _settle(deedId, d);
    }

    /// Settle a ruled deed once its appeal window has closed, or an appealed one the panel left
    /// unanswered. An unanswered appeal returns its bond and the ruling stands.
    function finalize(uint256 deedId) external nonReentrant {
        Deed storage d = _deeds[deedId];
        Terms storage t = d.terms;
        if (d.status == Status.Ruled) {
            if (block.timestamp <= uint256(d.ruledAt) + t.appealWindow) revert TooEarly();
        } else if (d.status == Status.Appealed) {
            if (block.timestamp <= uint256(d.appealedAt) + t.panelWindow) revert TooEarly();
            _credit(d.appellant, t.asset, t.appealBond);
            emit AppealLapsed(deedId);
        } else {
            revert NotRuled();
        }
        _settle(deedId, d);
    }

    function withdraw(address asset) external nonReentrant returns (uint256) {
        return _withdraw(msg.sender, asset);
    }

    /// Pay an account what it is owed. Anyone may push it; the money only ever goes to `account`.
    function withdrawFor(address account, address asset) external nonReentrant returns (uint256) {
        return _withdraw(account, asset);
    }

    function setTreasury(address treasury_) external onlyOwner {
        if (treasury_ == address(0)) revert ZeroAddress();
        treasury = treasury_;
        emit TreasurySet(treasury_);
    }

    /// The protocol fee for deeds opened from now on. Open deeds keep the fee they were opened at.
    function setFeeBps(uint16 feeBps_) external onlyOwner {
        if (feeBps_ > MAX_FEE_BPS) revert InvalidFee();
        feeBps = feeBps_;
        emit FeeSet(feeBps_);
    }

    /// Which ERC-20s new deeds may escrow. Open deeds are unaffected by a removal. Only plain
    /// ERC-20s may be listed: no fee on transfer, no rebasing, no transfer callbacks. Settlement
    /// moves exact amounts, so an asset that delivers less than it is told to would leave every
    /// deed in it with a refund side unable to settle.
    function setAssetAllowed(address asset, bool allowed) external onlyOwner {
        if (asset.code.length == 0) revert AssetNotAllowed();
        assetAllowed[asset] = allowed;
        emit AssetSet(asset, allowed);
    }

    function setCreationPaused(bool paused) external onlyOwner {
        creationPaused = paused;
        emit CreationPausedSet(paused);
    }

    function setRenderer(address renderer_) external onlyOwner {
        renderer = renderer_;
        emit RendererSet(renderer_);
    }

    function getDeed(uint256 deedId) external view returns (Deed memory) {
        Deed storage d = _deeds[deedId];
        if (d.status == Status.None) revert UnknownDeed();
        return d;
    }

    /// The four facts a fee split needs, without copying the milestone text.
    function core(uint256 deedId)
        external
        view
        returns (address creator, Status status, address asset, uint64 deadline)
    {
        Deed storage d = _deeds[deedId];
        return (d.creator, d.status, d.terms.asset, d.terms.deadline);
    }

    /// The moments that bound each step, in unix seconds. Zero where a step does not apply.
    function timeline(uint256 deedId)
        external
        view
        returns (
            uint64 deadline,
            uint64 verifierEnd,
            uint64 backupEnd,
            uint64 defaultAt,
            uint64 appealEnd,
            uint64 panelEnd
        )
    {
        Deed storage d = _deeds[deedId];
        if (d.status == Status.None) revert UnknownDeed();
        Terms storage t = d.terms;
        deadline = t.deadline;
        if (t.verifier != address(0)) verifierEnd = deadline + t.verifierGrace;
        if (t.backupVerifier != address(0)) backupEnd = verifierEnd + t.backupGrace;
        defaultAt = uint64(_defaultAt(d));
        if (
            d.ruledAt != 0 && t.appealPanel != address(0) && d.ruling != Ruling.Conceded
                && d.ruling != Ruling.Default
        ) appealEnd = d.ruledAt + t.appealWindow;
        if (d.appealedAt != 0) panelEnd = d.appealedAt + t.panelWindow;
    }

    /// Whether the deed's check is met right now, for anyone deciding whether to mark it.
    function checkMet(uint256 deedId) external view returns (bool) {
        Deed storage d = _deeds[deedId];
        if (d.terms.check == address(0)) return false;
        return _checkMet(deedId, d);
    }

    function remainderTokenId(uint256 deedId) public pure returns (uint256) {
        return deedId * 2;
    }

    function reversionTokenId(uint256 deedId) public pure returns (uint256) {
        return deedId * 2 + 1;
    }

    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        _requireOwned(tokenId);
        address r = renderer;
        return r == address(0) ? "" : IDeedRenderer(r).deedURI(tokenId);
    }

    function _validate(Terms calldata t) private view {
        uint256 titleLength = bytes(t.title).length;
        if (titleLength == 0 || titleLength > MAX_TITLE) revert InvalidTitle();
        uint256 milestoneLength = bytes(t.milestone).length;
        if (milestoneLength == 0 || milestoneLength > MAX_MILESTONE) revert InvalidMilestone();
        if (t.deadline < block.timestamp + MIN_LEAD || t.deadline > block.timestamp + MAX_TERM) {
            revert InvalidDeadline();
        }
        if (!assetAllowed[t.asset]) revert AssetNotAllowed();

        // Who rules. A deed nobody can rule and nothing can check could only ever settle at its
        // default split, which is not a promise. Nobody may rule on their own deed.
        if (t.verifier == address(0)) {
            if (t.check == address(0) || t.backupVerifier != address(0) || t.verifierFee != 0) {
                revert InvalidVerifier();
            }
            if (t.verifierGrace != 0) revert InvalidWindow();
        } else {
            if (t.verifier == msg.sender) revert InvalidVerifier();
            if (t.verifierGrace < MIN_WINDOW || t.verifierGrace > MAX_WINDOW) {
                revert InvalidWindow();
            }
        }
        if (t.backupVerifier != address(0)) {
            if (t.backupVerifier == msg.sender || t.backupVerifier == t.verifier) {
                revert InvalidVerifier();
            }
            if (t.backupGrace < MIN_WINDOW || t.backupGrace > MAX_WINDOW) revert InvalidWindow();
        } else if (t.backupGrace != 0) {
            revert InvalidWindow();
        }

        // Appeals: all of panel, windows and bond, or none of them.
        if (t.appealPanel != address(0)) {
            if (
                t.appealPanel == msg.sender || t.appealPanel == t.verifier
                    || t.appealPanel == t.backupVerifier
            ) revert InvalidAppeal();
            if (
                t.appealWindow < MIN_WINDOW || t.appealWindow > MAX_WINDOW
                    || t.panelWindow < MIN_WINDOW || t.panelWindow > MAX_WINDOW
                    || t.appealBond == 0
            ) revert InvalidAppeal();
        } else if (t.appealWindow != 0 || t.panelWindow != 0 || t.appealBond != 0) {
            revert InvalidAppeal();
        }

        // What the deed is about, and who the refund goes to.
        if ((t.projectKind == ProjectKind.None) != (t.project == address(0))) {
            revert InvalidProject();
        }
        if (t.project != address(0) && t.project.code.length == 0) revert InvalidProject();
        if (t.refundTo == address(0)) {
            if (t.projectKind == ProjectKind.None) revert InvalidRefund();
            if (t.refundExcluded.length > MAX_EXCLUDED) revert InvalidRefund();
        } else {
            // The registry and the records contract could never spend a refund paid to them.
            if (
                t.refundTo == msg.sender || t.refundTo == address(VAULT)
                    || t.refundTo == address(this) || t.refundTo == address(RECORDS)
                    || t.refundExcluded.length != 0 || t.refundCapBps != 0
            ) {
                revert InvalidRefund();
            }
        }
        if (t.refundCapBps > BPS || t.defaultRemainderBps > BPS) revert InvalidSplit();

        if (t.check != address(0)) {
            if (t.check.code.length == 0 || t.checkData.length > MAX_CHECK_DATA) {
                revert InvalidCheck();
            }
        } else if (t.checkData.length != 0) {
            revert InvalidCheck();
        }
    }

    function _store(Terms storage s, Terms calldata t) private {
        s.title = t.title;
        s.milestone = t.milestone;
        s.project = t.project;
        s.projectKind = t.projectKind;
        s.asset = t.asset;
        s.deadline = t.deadline;
        s.verifier = t.verifier;
        s.backupVerifier = t.backupVerifier;
        s.appealPanel = t.appealPanel;
        s.check = t.check;
        s.checkData = t.checkData;
        s.refundTo = t.refundTo;
        s.defaultRemainderBps = t.defaultRemainderBps;
        s.refundCapBps = t.refundCapBps;
        s.allowPartial = t.allowPartial;
        s.verifierGrace = t.verifierGrace;
        s.backupGrace = t.backupGrace;
        s.appealWindow = t.appealWindow;
        s.panelWindow = t.panelWindow;
        s.appealBond = t.appealBond;
        s.verifierFee = t.verifierFee;
        for (uint256 i; i < t.refundExcluded.length; ++i) {
            s.refundExcluded.push(t.refundExcluded[i]);
        }
    }

    function _open(uint256 deedId) private view returns (Deed storage d) {
        d = _deeds[deedId];
        if (d.status == Status.None) revert UnknownDeed();
        if (d.status != Status.Open) revert NotOpen();
    }

    function _checkSplit(Terms storage t, uint16 remainderBps) private view {
        if (remainderBps > BPS) revert InvalidSplit();
        if (remainderBps != 0 && remainderBps != BPS && !t.allowPartial) {
            revert PartialNotAllowed();
        }
    }

    function _kindOf(uint16 remainderBps) private pure returns (Ruling) {
        if (remainderBps == BPS) return Ruling.Accepted;
        if (remainderBps == 0) return Ruling.Rejected;
        return Ruling.Partial;
    }

    /// Record a ruling. A deed without an appeal panel, and a concession, settle in the same call;
    /// every other ruling waits out the appeal window.
    function _decide(
        uint256 deedId,
        Deed storage d,
        Ruling kind,
        uint16 remainderBps,
        address by,
        string memory reason
    ) private {
        uint64 deadline = d.terms.deadline;
        d.ruling = kind;
        d.remainderBps = remainderBps;
        d.ruledBy = by;
        d.ruledAt = uint64(block.timestamp);
        d.windowEnd = block.timestamp < deadline ? uint64(block.timestamp) : deadline;
        d.status = Status.Ruled;
        emit Ruled(deedId, by, kind, remainderBps, reason);
        if (kind == Ruling.Conceded || d.terms.appealPanel == address(0)) _settle(deedId, d);
    }

    function _settle(uint256 deedId, Deed storage d) private {
        Terms storage t = d.terms;
        address asset = t.asset;
        // The balance stays as the amount settled, for the record; nothing reads it as escrow
        // once the deed is settled.
        uint256 total = d.balance;
        d.status = Status.Settled;
        d.settledAt = uint64(block.timestamp);

        uint256 verifierFee;
        if (_paysVerifier(d, t)) {
            uint256 ceiling = total * MAX_VERIFIER_SHARE_BPS / BPS;
            verifierFee = t.verifierFee < ceiling ? t.verifierFee : ceiling;
            _credit(d.ruledBy, asset, verifierFee);
        }
        uint256 net = total - verifierFee;
        uint256 toRemainder = net * d.remainderBps / BPS;
        uint256 protocolFee = toRemainder * d.feeBps / BPS;
        uint256 toReversion = net - toRemainder;

        _credit(_ownerOf(deedId * 2), asset, toRemainder - protocolFee);
        _credit(treasury, asset, protocolFee);
        address reversionHolder = _ownerOf(deedId * 2 + 1);
        if (toReversion > 0) {
            if (reversionHolder == address(VAULT)) {
                liabilities[asset] -= toReversion;
                IERC20(asset).safeTransfer(address(VAULT), toReversion);
                VAULT.credit(deedId, asset, toReversion, d.createdAt, d.windowEnd);
            } else {
                _credit(reversionHolder, asset, toReversion);
            }
        }

        _burn(deedId * 2);
        _burn(deedId * 2 + 1);
        RECORDS.mint(d.creator, deedId);

        ++settledCount;
        if (d.ruling != Ruling.Default) ++settledByRulingCount;
        if (d.ruling == Ruling.Accepted || d.ruling == Ruling.CheckMet) ++deliveredCount;
        emit Settled(
            deedId,
            d.ruling,
            d.remainderBps,
            toRemainder - protocolFee,
            toReversion,
            verifierFee,
            protocolFee
        );
    }

    /// A verifier's fee is for a ruling that stood: not for a concession, a check, silence or a
    /// ruling the panel overturned.
    function _paysVerifier(Deed storage d, Terms storage t) private view returns (bool) {
        if (d.overturned || t.verifierFee == 0) return false;
        if (d.ruledBy != t.verifier && d.ruledBy != t.backupVerifier) return false;
        Ruling kind = d.ruling;
        return kind == Ruling.Accepted || kind == Ruling.Rejected || kind == Ruling.Partial
            || kind == Ruling.Invalid;
    }

    function _defaultAt(Deed storage d) private view returns (uint256 when) {
        Terms storage t = d.terms;
        when = t.deadline;
        if (t.verifier != address(0)) when += t.verifierGrace;
        if (t.backupVerifier != address(0)) when += t.backupGrace;
        if (t.check != address(0)) {
            uint256 checkEnd = uint256(t.deadline) + CHECK_HOLD + CHECK_CONFIRM;
            if (checkEnd > when) when = checkEnd;
        }
    }

    /// A check that ran out of gas would read as "not met", so a caller could lapse a met check by
    /// sending too little. The call is refused unless the check can have its full budget. The
    /// check and its data are read from storage first, so the gas measured is the gas it gets.
    function _checkMet(uint256 deedId, Deed storage d) private view returns (bool) {
        address check = d.terms.check;
        bytes memory data = d.terms.checkData;
        if (gasleft() < CHECK_GAS * 64 / 63 + 10_000) revert InsufficientGas();
        try IMilestoneCheck(check).isMet{ gas: CHECK_GAS }(deedId, data) returns (bool met) {
            return met;
        } catch {
            return false;
        }
    }

    /// Take `amount` from `from` and count only what arrived.
    function _pull(address asset, address from, uint256 amount) private returns (uint256 arrived) {
        IERC20 token = IERC20(asset);
        uint256 before = token.balanceOf(address(this));
        token.safeTransferFrom(from, address(this), amount);
        arrived = token.balanceOf(address(this)) - before;
        if (arrived == 0) revert TransferMismatch();
        liabilities[asset] += arrived;
    }

    /// Move an amount already held from escrow to an account's withdrawable balance.
    function _credit(address account, address asset, uint256 amount) private {
        if (amount == 0) return;
        owed[account][asset] += amount;
        emit Credited(account, asset, amount);
    }

    function _withdraw(address account, address asset) private returns (uint256 amount) {
        amount = owed[account][asset];
        if (amount == 0) revert NothingOwed();
        owed[account][asset] = 0;
        liabilities[asset] -= amount;
        IERC20(asset).safeTransfer(account, amount);
        emit Withdrawn(account, asset, amount);
    }

    /// Deed tokens are minted and burned by this contract and never move in between.
    function _update(address to, uint256 tokenId, address auth)
        internal
        override
        returns (address from)
    {
        from = _ownerOf(tokenId);
        if (from != address(0) && to != address(0)) revert Soulbound();
        return super._update(to, tokenId, auth);
    }
}
