// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

/// What a deed is about. `None` is a deed with no token or collection behind it, such as an app
/// milestone funded by one party; its refund goes to a named address instead of to holders.
enum ProjectKind {
    None,
    Token,
    Collection
}

/// Where a deed is in its life. `Ruled` waits out the appeal window, `Appealed` waits for the
/// panel, `Settled` has paid out and is final.
enum Status {
    None,
    Open,
    Ruled,
    Appealed,
    Settled
}

/// How a deed was decided. `CheckMet` is an acceptance proven by the deed's on-chain check,
/// `Default` is the split fixed at creation, applied when nobody ruled in time.
enum Ruling {
    None,
    Accepted,
    Rejected,
    Partial,
    Invalid,
    Conceded,
    Default,
    CheckMet
}

/// Everything a creator fixes when a deed is opened. None of it can change afterwards.
struct Terms {
    /// One line, shown everywhere the deed is shown. 1 to 96 bytes.
    string title;
    /// What will be delivered and how anyone can tell. 1 to 2,048 bytes, stored on chain.
    string milestone;
    /// The token or collection whose holders are refunded, or zero.
    address project;
    ProjectKind projectKind;
    /// The ERC-20 held in escrow. Must be on the registry's asset list.
    address asset;
    /// When the milestone is due, unix seconds.
    uint64 deadline;
    /// Who rules. Zero only when an on-chain check decides the deed.
    address verifier;
    /// Who rules if the verifier stays silent past its grace. Zero for none.
    address backupVerifier;
    /// Who hears an appeal. Zero for a deed whose rulings are final at once.
    address appealPanel;
    /// An IMilestoneCheck that can prove delivery on chain, or zero.
    address check;
    bytes checkData;
    /// Who receives the refund side. Zero sends it to the refund vault for the project's holders.
    address refundTo;
    /// The creator's share, in basis points, when nobody rules or the milestone is ruled invalid.
    uint16 defaultRemainderBps;
    /// The most any one holder may receive of a holder refund, in basis points. Zero for no cap.
    uint16 refundCapBps;
    /// Whether the verifier may rule a partial delivery.
    bool allowPartial;
    uint32 verifierGrace;
    uint32 backupGrace;
    uint32 appealWindow;
    uint32 panelWindow;
    uint128 appealBond;
    /// Paid from escrow to whoever rules, when a verifier's ruling settles the deed.
    uint128 verifierFee;
    /// Wallets that never count as holders for this deed's refund, on top of the fixed ones.
    address[] refundExcluded;
}

/// A deed as the registry holds it.
struct Deed {
    address creator;
    Status status;
    Ruling ruling;
    uint16 remainderBps;
    uint16 feeBps;
    bool overturned;
    uint64 createdAt;
    uint64 ruledAt;
    uint64 appealedAt;
    uint64 settledAt;
    uint64 checkMetAt;
    /// The end of the period holders are weighted over: the deadline, or the ruling if earlier.
    uint64 windowEnd;
    address ruledBy;
    address appellant;
    /// Escrow held while the deed is open; once settled, the amount that was settled.
    uint256 balance;
    Terms terms;
}

/// A contract that can say whether a milestone has been met, from chain state alone.
interface IMilestoneCheck {
    function isMet(uint256 deedId, bytes calldata data) external view returns (bool);
}

interface IRefundVault {
    function credit(
        uint256 deedId,
        address asset,
        uint256 amount,
        uint64 windowStart,
        uint64 windowEnd
    ) external;
}

interface IShippedRecords {
    function mint(address to, uint256 deedId) external;
}

interface IDeedRenderer {
    function deedURI(uint256 tokenId) external view returns (string memory);
    function recordURI(uint256 deedId) external view returns (string memory);
}

/// The slice of the registry other Shipped contracts read.
interface IShippedDeeds {
    function core(uint256 deedId)
        external
        view
        returns (address creator, Status status, address asset, uint64 deadline);
    function getDeed(uint256 deedId) external view returns (Deed memory);
    function fund(uint256 deedId, uint256 amount) external;
    function renderer() external view returns (address);
    function VAULT() external view returns (address);
    function RECORDS() external view returns (address);
}
