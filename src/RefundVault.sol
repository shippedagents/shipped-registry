// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { MerkleProof } from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { Ownable2Step } from "@openzeppelin/contracts/access/Ownable2Step.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// Where a deed's refund waits for the project's holders.
///
/// When a deed settles with a refund side, the registry sends it here against the deed's id. The
/// publisher computes who held the project over the deed's window, weighted by balance and time,
/// with the deed's exclusions, and proposes a Merkle root of the amounts. A root becomes claimable
/// after `REVIEW_WINDOW`, during which anyone can recompute it from public transfer history and
/// the owner can veto it. A vetoed root can be proposed again; an active root is final. Claims
/// never expire and there is no sweep.
///
/// Each pool keeps the publisher it was funded under; `setPublisher` only reaches pools funded
/// later. The owner can veto a root during its review, which strikes the root and leaves the pool
/// with its publisher, and can hand a pool to another publisher only once its own has gone silent
/// (see `reassign`). So a lost key can be replaced after `REASSIGN_AFTER`, a publisher still at
/// work never loses its pool, and a key that keeps proposing bad roots is vetoed each time. No key
/// acting alone can redirect a refund unseen: every root is public for `REVIEW_WINDOW` before it
/// pays, and the vault always has an owner to veto it.
contract RefundVault is Ownable2Step, ReentrancyGuard {
    using SafeERC20 for IERC20;

    struct Pool {
        address asset;
        uint64 windowStart;
        uint64 windowEnd;
        /// When the latest root was proposed. A veto keeps it, so `reassign` can tell a publisher
        /// that is still at work from one that has gone silent.
        uint64 proposedAt;
        address publisher;
        uint64 fundedAt;
        uint256 funded;
        uint256 total;
        uint256 claimed;
        bytes32 root;
        bytes32 manifestHash;
    }

    struct Claim {
        uint256 deedId;
        address account;
        uint256 amount;
        bytes32[] proof;
    }

    bytes32 public constant LEAF_TYPEHASH = keccak256(
        "ShippedRefund(uint256 chainId,address vault,uint256 deedId,address account,uint256 amount)"
    );
    uint64 public constant REVIEW_WINDOW = 2 days;
    uint64 public constant REASSIGN_AFTER = 14 days;

    address public immutable REGISTRY;
    address public publisher;

    mapping(uint256 deedId => Pool) private _pools;
    mapping(uint256 deedId => mapping(address account => bool)) public claimed;
    /// What the vault owes in each asset across all pools.
    mapping(address asset => uint256) public reserved;

    event Credited(
        uint256 indexed deedId,
        address indexed asset,
        uint256 amount,
        uint64 windowStart,
        uint64 windowEnd
    );
    event Proposed(
        uint256 indexed deedId,
        bytes32 indexed root,
        uint256 total,
        bytes32 manifestHash,
        string manifestURI
    );
    event Vetoed(uint256 indexed deedId, bytes32 indexed root, string reason);
    event Claimed(uint256 indexed deedId, address indexed account, uint256 amount);
    event PublisherSet(address indexed publisher);
    event Reassigned(uint256 indexed deedId, address indexed publisher);

    error NotRegistry();
    error NotPublisher();
    error ZeroAddress();
    error AlreadyFunded();
    error NotFunded();
    error AlreadyProposed();
    error NotProposed();
    error InvalidTotal();
    error ReviewOver();
    error NotActive();
    error InvalidAccount();
    error InvalidProof();
    error AlreadyClaimed();
    error OverBudget();
    error Underfunded();
    error ActiveRoot();
    error TooEarly();
    error OwnerCannotPublish();
    error UnderReview();
    error CannotRenounce();

    constructor(address owner_, address registry, address publisher_) Ownable(owner_) {
        if (registry == address(0) || publisher_ == address(0)) revert ZeroAddress();
        if (publisher_ == owner_) revert OwnerCannotPublish();
        REGISTRY = registry;
        publisher = publisher_;
        emit PublisherSet(publisher_);
    }

    /// Called by the registry after it has transferred `amount` here.
    function credit(
        uint256 deedId,
        address asset,
        uint256 amount,
        uint64 windowStart,
        uint64 windowEnd
    ) external {
        if (msg.sender != REGISTRY) revert NotRegistry();
        Pool storage p = _pools[deedId];
        if (p.funded != 0) revert AlreadyFunded();
        p.asset = asset;
        p.publisher = publisher;
        p.fundedAt = uint64(block.timestamp);
        p.funded = amount;
        p.windowStart = windowStart;
        p.windowEnd = windowEnd;
        reserved[asset] += amount;
        if (IERC20(asset).balanceOf(address(this)) < reserved[asset]) revert Underfunded();
        emit Credited(deedId, asset, amount, windowStart, windowEnd);
    }

    /// Propose who is owed what. `manifestURI` points at the full allocation with the inputs it
    /// was computed from; `manifestHash` pins its content.
    function propose(
        uint256 deedId,
        bytes32 root,
        uint256 total,
        bytes32 manifestHash,
        string calldata manifestURI
    ) external {
        Pool storage p = _pools[deedId];
        if (p.funded == 0) revert NotFunded();
        if (msg.sender != p.publisher) revert NotPublisher();
        if (p.root != bytes32(0)) revert AlreadyProposed();
        if (root == bytes32(0) || total == 0 || total > p.funded) revert InvalidTotal();
        p.root = root;
        p.total = total;
        p.manifestHash = manifestHash;
        p.proposedAt = uint64(block.timestamp);
        emit Proposed(deedId, root, total, manifestHash, manifestURI);
    }

    /// Strike a proposed root during its review window, so a corrected one can be proposed. The
    /// pool stays with its publisher.
    function veto(uint256 deedId, string calldata reason) external onlyOwner {
        Pool storage p = _pools[deedId];
        if (p.root == bytes32(0)) revert NotProposed();
        if (block.timestamp >= uint256(p.proposedAt) + REVIEW_WINDOW) revert ReviewOver();
        bytes32 root = p.root;
        p.root = bytes32(0);
        p.total = 0;
        p.manifestHash = bytes32(0);
        emit Vetoed(deedId, root, reason);
    }

    function claim(uint256 deedId, address account, uint256 amount, bytes32[] calldata proof)
        external
        nonReentrant
    {
        _claim(deedId, account, amount, proof);
    }

    function claimMany(Claim[] calldata claims) external nonReentrant {
        for (uint256 i; i < claims.length; ++i) {
            Claim calldata c = claims[i];
            _claim(c.deedId, c.account, c.amount, c.proof);
        }
    }

    /// The publisher for pools funded from now on. Pools already funded keep theirs.
    function setPublisher(address publisher_) external onlyOwner {
        if (publisher_ == address(0)) revert ZeroAddress();
        if (publisher_ == owner()) revert OwnerCannotPublish();
        publisher = publisher_;
        emit PublisherSet(publisher_);
    }

    /// Hand a pool to another publisher once its own has gone silent: no root under review or
    /// active, and `REASSIGN_AFTER` since its last proposal, or since funding if it never
    /// proposed. A publisher that is still proposing keeps its pool, however often it is vetoed.
    function reassign(uint256 deedId, address publisher_) external onlyOwner {
        Pool storage p = _pools[deedId];
        if (p.funded == 0) revert NotFunded();
        if (isActive(deedId)) revert ActiveRoot();
        if (p.root != bytes32(0)) revert UnderReview();
        uint256 lastHeard = p.proposedAt > p.fundedAt ? p.proposedAt : p.fundedAt;
        if (block.timestamp < lastHeard + REASSIGN_AFTER) revert TooEarly();
        if (publisher_ == address(0)) revert ZeroAddress();
        if (publisher_ == owner()) revert OwnerCannotPublish();
        p.publisher = publisher_;
        emit Reassigned(deedId, publisher_);
    }

    /// The vault always has an owner. Without one no root could be vetoed, and every root the
    /// publisher proposed would pay out after its review unchecked.
    function renounceOwnership() public pure override {
        revert CannotRenounce();
    }

    function getPool(uint256 deedId) external view returns (Pool memory) {
        return _pools[deedId];
    }

    function isActive(uint256 deedId) public view returns (bool) {
        Pool storage p = _pools[deedId];
        return p.root != bytes32(0) && block.timestamp >= uint256(p.proposedAt) + REVIEW_WINDOW;
    }

    /// Double-hashed leaf over the chain, this vault and the deed, verified against sorted-pair
    /// keccak256 nodes (OpenZeppelin `MerkleProof`).
    function leafHash(uint256 deedId, address account, uint256 amount)
        public
        view
        returns (bytes32)
    {
        return keccak256(
            bytes.concat(
                keccak256(
                    abi.encode(
                        LEAF_TYPEHASH, block.chainid, address(this), deedId, account, amount
                    )
                )
            )
        );
    }

    function _claim(uint256 deedId, address account, uint256 amount, bytes32[] calldata proof)
        private
    {
        if (account == address(0) || account == address(this)) revert InvalidAccount();
        if (!isActive(deedId)) revert NotActive();
        if (claimed[deedId][account]) revert AlreadyClaimed();
        Pool storage p = _pools[deedId];
        if (!MerkleProof.verifyCalldata(proof, p.root, leafHash(deedId, account, amount))) {
            revert InvalidProof();
        }
        if (amount == 0 || amount > p.total - p.claimed) revert OverBudget();
        claimed[deedId][account] = true;
        p.claimed += amount;
        reserved[p.asset] -= amount;
        IERC20(p.asset).safeTransfer(account, amount);
        emit Claimed(deedId, account, amount);
    }
}
