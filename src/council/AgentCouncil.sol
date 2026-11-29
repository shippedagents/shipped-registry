// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {
    ReentrancyGuardTransient
} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import { ShortString, ShortStrings } from "@openzeppelin/contracts/utils/ShortStrings.sol";
import { ShippedDeeds } from "../ShippedDeeds.sol";
import { Status } from "../interfaces/IShipped.sol";

/// A judge made of three members that rules only when two of them agree.
///
/// Each member is the signing key of an AI agent backed by a different vendor's model, named by
/// its label (for example "OpenAI", "Anthropic", "xAI"). A deed can name the council as its
/// verifier, its backup verifier or its appeal panel, like any other address; the registry sees one
/// judge and applies its own rules to it unchanged.
///
/// A member votes an action and a split, with the hash and the address of the opinion it was
/// formed from. The second matching vote in the same round sends the call to the registry in the
/// same transaction, with a reason that names the council and links both opinions. A member's
/// later vote in a round replaces its earlier one, so an agent can change its mind until two
/// members agree; once they do, the deed moves on and the round is closed.
///
/// The council forwards only what the registry allows its role: before the deadline a verifier can
/// only accept, a backup rules only inside its own window, a panel only answers an appeal. Those
/// rules are the registry's; a vote that would break one is refused by the registry when it
/// executes, with the registry's own error. The council refuses early only what could never
/// execute: a vote from outside the council, an action for a deed that is not in the state the
/// action needs, a split above 100%, an opinion with no hash or with an empty or oversized URI.
///
/// There is no owner. The registry, the members, their labels, the threshold and the beneficiary
/// are fixed at deployment, and nothing can upgrade the contract. A new set of members is a new
/// council deployment, which only deeds opened afterwards can name; deeds that named this council
/// keep it for good.
contract AgentCouncil is ReentrancyGuardTransient {
    using SafeERC20 for IERC20;

    /// What a vote asks the registry to do.
    ///
    /// `Rule` is `rule(deedId, remainderBps, reason)` and `Invalid` is `ruleInvalid(deedId,
    /// reason)`, for a council named as the verifier or the backup. `Uphold` and `Overturn` are
    /// `decideAppeal(deedId, overturn, remainderBps, reason)`, for a council named as the panel.
    /// `Invalid` and `Uphold` carry no split: their votes are counted with a split of zero.
    enum Action {
        None,
        Rule,
        Invalid,
        Uphold,
        Overturn
    }

    /// A member's latest vote on a deed that no other member has matched yet. It counts only in
    /// the round it was cast in.
    struct Vote {
        bytes32 round;
        bytes32 opinionHash;
        Action action;
        uint16 remainderBps;
        uint64 castAt;
        string opinionURI;
    }

    /// A member's vote as `ballots` reports it for the current round.
    struct Ballot {
        address member;
        string label;
        bool voted;
        Action action;
        uint16 remainderBps;
        bytes32 opinionHash;
        string opinionURI;
        uint64 castAt;
    }

    uint256 public constant SIZE = 3;
    uint256 public constant THRESHOLD = 2;
    uint16 public constant BPS = 10_000;
    /// The longest opinion address a vote may carry.
    uint256 public constant MAX_URI = 256;
    string public constant NAME = "Shipped AI council";

    ShippedDeeds public immutable REGISTRY;
    /// Where everything the registry credits the council is sent: appeal bonds it keeps as the
    /// panel, and verifier fees.
    address public immutable BENEFICIARY;

    address private immutable MEMBER_0;
    address private immutable MEMBER_1;
    address private immutable MEMBER_2;
    ShortString private immutable LABEL_0;
    ShortString private immutable LABEL_1;
    ShortString private immutable LABEL_2;

    mapping(uint256 deedId => Vote[SIZE]) private _votes;

    event Voted(
        uint256 indexed deedId,
        address indexed member,
        Action action,
        uint16 remainderBps,
        bytes32 opinionHash,
        string opinionURI
    );
    event Executed(uint256 indexed deedId, Action action, uint16 remainderBps);
    event Withdrawn(address indexed asset, address indexed to, uint256 amount);

    error NotMember();
    error InvalidRegistry();
    error InvalidMembers();
    error InvalidLabel();
    error ZeroAddress();
    error InvalidAction();
    error InvalidSplit();
    error InvalidOpinion();
    error UnknownDeed();
    error NotOpen();
    error NotAppealed();
    error NothingToWithdraw();

    constructor(
        ShippedDeeds registry,
        address[3] memory members_,
        string[3] memory labels_,
        address beneficiary
    ) {
        if (address(registry).code.length == 0) revert InvalidRegistry();
        if (beneficiary == address(0)) revert ZeroAddress();
        for (uint256 i; i < SIZE; ++i) {
            address member_ = members_[i];
            if (member_ == address(0) || member_ == address(this)) revert InvalidMembers();
            for (uint256 j; j < i; ++j) {
                if (members_[j] == member_) revert InvalidMembers();
            }
            uint256 length = bytes(labels_[i]).length;
            if (length == 0 || length > 31) revert InvalidLabel();
        }
        REGISTRY = registry;
        BENEFICIARY = beneficiary;
        MEMBER_0 = members_[0];
        MEMBER_1 = members_[1];
        MEMBER_2 = members_[2];
        LABEL_0 = ShortStrings.toShortString(labels_[0]);
        LABEL_1 = ShortStrings.toShortString(labels_[1]);
        LABEL_2 = ShortStrings.toShortString(labels_[2]);
    }

    /// Vote on a deed in its current round. The second member to vote the same action and split
    /// in the round executes it in this transaction; the registry's error comes back unchanged if
    /// the registry refuses it.
    ///
    /// @return executed Whether this vote reached the threshold and the registry accepted the call.
    function vote(
        uint256 deedId,
        Action action,
        uint16 remainderBps,
        bytes32 opinionHash,
        string calldata opinionURI
    ) external nonReentrant returns (bool executed) {
        uint256 seat = _seatOf(msg.sender);
        uint256 uriLength = bytes(opinionURI).length;
        if (opinionHash == bytes32(0) || uriLength == 0 || uriLength > MAX_URI) {
            revert InvalidOpinion();
        }
        if (remainderBps > BPS) revert InvalidSplit();
        // Neither action has a split of its own; counting both at zero makes two such votes match.
        if (action == Action.Invalid || action == Action.Uphold) remainderBps = 0;
        bytes32 round = _roundFor(deedId, action);
        emit Voted(deedId, msg.sender, action, remainderBps, opinionHash, opinionURI);

        for (uint256 other; other < SIZE; ++other) {
            if (other == seat) continue;
            Vote storage theirs = _votes[deedId][other];
            if (
                theirs.round == round && theirs.action == action
                    && theirs.remainderBps == remainderBps
            ) {
                // The ruling closes the round, so the vote that completes it is not stored.
                _execute(deedId, action, remainderBps, seat, opinionURI, other);
                return true;
            }
        }

        Vote storage mine = _votes[deedId][seat];
        mine.round = round;
        mine.opinionHash = opinionHash;
        mine.action = action;
        mine.remainderBps = remainderBps;
        mine.castAt = uint64(block.timestamp);
        mine.opinionURI = opinionURI;
    }

    /// Send what the registry owes the council, and anything already sent to it, in `asset` to the
    /// beneficiary. Anyone may call it; the money only ever goes to `BENEFICIARY`.
    function withdraw(address asset) external nonReentrant returns (uint256 amount) {
        if (REGISTRY.owed(address(this), asset) != 0) REGISTRY.withdraw(asset);
        amount = IERC20(asset).balanceOf(address(this));
        if (amount == 0) revert NothingToWithdraw();
        IERC20(asset).safeTransfer(BENEFICIARY, amount);
        emit Withdrawn(asset, BENEFICIARY, amount);
    }

    /// The three members and their labels, in seat order.
    function members()
        external
        view
        returns (address[3] memory members_, string[3] memory labels_)
    {
        for (uint256 i; i < SIZE; ++i) {
            members_[i] = _member(i);
            labels_[i] = _label(i);
        }
    }

    function isMember(address account) external view returns (bool) {
        return account == MEMBER_0 || account == MEMBER_1 || account == MEMBER_2;
    }

    /// The round a vote on this deed would be cast in now. It changes whenever what the council
    /// may decide changes: at the deadline, and when the deed is ruled, appealed or settled. A vote
    /// only ever counts in the round it was cast in.
    function currentRound(uint256 deedId) public view returns (bytes32 round) {
        (, Status status,, uint64 deadline) = REGISTRY.core(deedId);
        return _round(deedId, status, deadline);
    }

    /// Every member's vote in the current round. `voted` is false for a member that has not voted
    /// in it, whatever it voted in an earlier round.
    function ballots(uint256 deedId) external view returns (bytes32 round, Ballot[3] memory out) {
        round = currentRound(deedId);
        for (uint256 i; i < SIZE; ++i) {
            Vote storage v = _votes[deedId][i];
            out[i].member = _member(i);
            out[i].label = _label(i);
            if (v.round != round || v.action == Action.None) continue;
            out[i].voted = true;
            out[i].action = v.action;
            out[i].remainderBps = v.remainderBps;
            out[i].opinionHash = v.opinionHash;
            out[i].opinionURI = v.opinionURI;
            out[i].castAt = v.castAt;
        }
    }

    /// The round an action is voted in, once the deed is in the state the action needs: open for
    /// a ruling, appealed for an appeal. Anything else could never execute.
    function _roundFor(uint256 deedId, Action action) private view returns (bytes32) {
        (, Status status,, uint64 deadline) = REGISTRY.core(deedId);
        if (status == Status.None) revert UnknownDeed();
        if (action == Action.Rule || action == Action.Invalid) {
            if (status != Status.Open) revert NotOpen();
        } else if (action == Action.Uphold || action == Action.Overturn) {
            if (status != Status.Appealed) revert NotAppealed();
        } else {
            revert InvalidAction();
        }
        return _round(deedId, status, deadline);
    }

    /// An open deed has two rounds: before its deadline, when the registry lets a verifier only
    /// accept, and after it. A vote cast before the deadline, of whatever kind, never counts after
    /// it. An appealed deed has one, fixed by when its ruling and its appeal were made.
    function _round(uint256 deedId, Status status, uint64 deadline) private view returns (bytes32) {
        if (status == Status.Open) {
            return keccak256(abi.encode(status, block.timestamp > deadline));
        }
        if (status == Status.Appealed) {
            (,,,, uint64 appealEnd, uint64 panelEnd) = REGISTRY.timeline(deedId);
            return keccak256(abi.encode(status, appealEnd, panelEnd));
        }
        return keccak256(abi.encode(status));
    }

    /// Send the call two members agreed on. The reason names the council and links both opinions,
    /// in seat order.
    function _execute(
        uint256 deedId,
        Action action,
        uint16 remainderBps,
        uint256 seat,
        string calldata opinionURI,
        uint256 other
    ) private {
        string memory mine = opinionURI;
        string memory theirs = _votes[deedId][other].opinionURI;
        string memory reason =
            seat < other ? _reason(seat, mine, other, theirs) : _reason(other, theirs, seat, mine);
        if (action == Action.Rule) {
            REGISTRY.rule(deedId, remainderBps, reason);
        } else if (action == Action.Invalid) {
            REGISTRY.ruleInvalid(deedId, reason);
        } else {
            REGISTRY.decideAppeal(deedId, action == Action.Overturn, remainderBps, reason);
        }
        emit Executed(deedId, action, remainderBps);
    }

    function _reason(uint256 first, string memory firstURI, uint256 second, string memory secondURI)
        private
        view
        returns (string memory)
    {
        return string.concat(
            NAME, ", 2 of 3. ", _label(first), ": ", firstURI, " ", _label(second), ": ", secondURI
        );
    }

    function _seatOf(address account) private view returns (uint256) {
        if (account == MEMBER_0) return 0;
        if (account == MEMBER_1) return 1;
        if (account == MEMBER_2) return 2;
        revert NotMember();
    }

    function _member(uint256 seat) private view returns (address) {
        return seat == 0 ? MEMBER_0 : seat == 1 ? MEMBER_1 : MEMBER_2;
    }

    function _label(uint256 seat) private view returns (string memory) {
        return ShortStrings.toString(seat == 0 ? LABEL_0 : seat == 1 ? LABEL_1 : LABEL_2);
    }
}
