// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {
    ReentrancyGuardTransient
} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import { ShippedBase } from "../Base.t.sol";
import { ShippedDeeds } from "../../src/ShippedDeeds.sol";
import { AgentCouncil } from "../../src/council/AgentCouncil.sol";
import { Deed, ProjectKind, Ruling, Status, Terms } from "../../src/interfaces/IShipped.sol";

/// An ERC-20 that calls back into a target once, on its next transfer, and keeps what came back.
/// The registry only lists plain tokens; this one stands in for the worst a listed token could do.
contract CallbackToken is ERC20 {
    address public target;
    bytes public payload;
    bool public armed;
    bool public called;
    bool public callbackOk;
    bytes public callbackError;

    constructor() ERC20("Callback", "CB") { }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function arm(address target_, bytes calldata payload_) external {
        target = target_;
        payload = payload_;
        armed = true;
    }

    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);
        if (!armed) return;
        armed = false;
        called = true;
        (callbackOk, callbackError) = target.call(payload);
    }
}

contract AgentCouncilTest is ShippedBase {
    AgentCouncil internal council;
    address internal alpha = makeAddr("member-a");
    address internal beta = makeAddr("member-b");
    address internal gamma = makeAddr("member-c");
    address internal stranger = makeAddr("stranger");

    AgentCouncil.Action internal constant RULE = AgentCouncil.Action.Rule;
    AgentCouncil.Action internal constant INVALID = AgentCouncil.Action.Invalid;
    AgentCouncil.Action internal constant UPHOLD = AgentCouncil.Action.Uphold;
    AgentCouncil.Action internal constant OVERTURN = AgentCouncil.Action.Overturn;

    function setUp() public override {
        super.setUp();
        council = new AgentCouncil(registry, _members(), _labels(), treasury);
    }

    function _members() internal view returns (address[3] memory m) {
        m[0] = alpha;
        m[1] = beta;
        m[2] = gamma;
    }

    function _labels() internal pure returns (string[3] memory l) {
        l[0] = "Alpha";
        l[1] = "Beta";
        l[2] = "Gamma";
    }

    function _hash(address member, uint256 id, AgentCouncil.Action action, uint16 bps)
        internal
        view
        returns (bytes32)
    {
        return keccak256(abi.encode(member, id, action, bps, block.timestamp));
    }

    /// An opinion address in the form Shipped publishes one.
    function _uri(bytes32 hash) internal pure returns (string memory) {
        return string.concat("https://api.shipped.bond/v1/council/opinions/", vm.toString(hash));
    }

    function _vote(address member, uint256 id, AgentCouncil.Action action, uint16 bps)
        internal
        returns (bool)
    {
        bytes32 hash = _hash(member, id, action, bps);
        vm.prank(member);
        return council.vote(id, action, bps, hash, _uri(hash));
    }

    function _asVerifier(Terms memory t) internal view returns (Terms memory) {
        t.verifier = address(council);
        return t;
    }

    function _pastDeadline(uint256 id) internal {
        vm.warp(uint256(_deed(id).terms.deadline) + 1);
    }

    function _status(uint256 id) internal view returns (Status) {
        return _deed(id).status;
    }

    function test_twoMatchingVotesExecuteTheRuling() public {
        uint256 id = _create(_asVerifier(_terms()), 2 ether);
        assertFalse(_vote(alpha, id, RULE, 10_000), "one vote is not a ruling");
        assertEq(uint8(_status(id)), uint8(Status.Open));

        bytes32 h0 = _hash(alpha, id, RULE, 10_000);
        bytes32 h2 = _hash(gamma, id, RULE, 10_000);
        string memory reason =
            string.concat("Shipped AI council, 2 of 3. Alpha: ", _uri(h0), " Gamma: ", _uri(h2));
        vm.expectEmit(address(registry));
        emit ShippedDeeds.Ruled(id, address(council), Ruling.Accepted, 10_000, reason);
        vm.expectEmit(address(council));
        emit AgentCouncil.Executed(id, RULE, 10_000);
        assertTrue(_vote(gamma, id, RULE, 10_000), "the second matching vote executes");

        Deed memory d = _deed(id);
        assertEq(uint8(d.status), uint8(Status.Settled), "no panel: settles at once");
        assertEq(uint8(d.ruling), uint8(Ruling.Accepted));
        assertEq(d.ruledBy, address(council));
        assertEq(registry.deliveredCount(), 1);
    }

    function test_aSingleVoteNeverRules() public {
        uint256 id = _create(_asVerifier(_terms()), 2 ether);
        _vote(alpha, id, RULE, 10_000);
        _vote(alpha, id, RULE, 10_000);
        vm.warp(uint256(_deed(id).terms.deadline) + 3 days);
        assertEq(uint8(_status(id)), uint8(Status.Open), "the same member twice is still one vote");
    }

    function test_differentSplitsDoNotRuleUntilTwoAgree() public {
        Terms memory t = _asVerifier(_terms());
        t.allowPartial = true;
        uint256 id = _create(t, 2 ether);
        _pastDeadline(id);
        assertFalse(_vote(alpha, id, RULE, 5_000));
        assertFalse(_vote(beta, id, RULE, 0));
        assertEq(uint8(_status(id)), uint8(Status.Open), "two different splits are no ruling");
        assertTrue(_vote(gamma, id, RULE, 5_000), "the third member sides with the first");
        Deed memory d = _deed(id);
        assertEq(uint8(d.ruling), uint8(Ruling.Partial));
        assertEq(d.remainderBps, 5_000);
    }

    function test_allThreeDifferNothingHappens() public {
        Terms memory t = _asVerifier(_terms());
        t.allowPartial = true;
        uint256 id = _create(t, 2 ether);
        _pastDeadline(id);
        assertFalse(_vote(alpha, id, RULE, 10_000));
        assertFalse(_vote(beta, id, RULE, 0));
        assertFalse(_vote(gamma, id, RULE, 2_500));
        assertEq(uint8(_status(id)), uint8(Status.Open));
    }

    function test_aMemberChangesItsVoteBeforeQuorum() public {
        uint256 id = _create(_asVerifier(_terms()), 2 ether);
        _pastDeadline(id);
        _vote(alpha, id, RULE, 0);
        _vote(alpha, id, RULE, 10_000);
        (, AgentCouncil.Ballot[3] memory b) = council.ballots(id);
        assertTrue(b[0].voted);
        assertEq(b[0].remainderBps, 10_000, "the later vote replaced the earlier one");
        assertEq(b[0].opinionHash, _hash(alpha, id, RULE, 10_000));

        assertFalse(_vote(beta, id, RULE, 0), "the replaced vote no longer counts");
        assertEq(uint8(_status(id)), uint8(Status.Open));
        assertTrue(_vote(gamma, id, RULE, 10_000));
        assertEq(uint8(_deed(id).ruling), uint8(Ruling.Accepted));
    }

    function test_afterExecutionTheRoundIsClosed() public {
        uint256 id = _create(_withPanel(_asVerifier(_terms())), 2 ether);
        _vote(alpha, id, RULE, 10_000);
        _vote(beta, id, RULE, 10_000);
        assertEq(
            uint8(_status(id)), uint8(Status.Ruled), "a panel's deed waits out the appeal window"
        );
        bytes32 hash = _hash(gamma, id, RULE, 0);
        vm.prank(gamma);
        vm.expectRevert(AgentCouncil.NotOpen.selector);
        council.vote(id, RULE, 0, hash, _uri(hash));
    }

    function test_anEarlyRejectionIsRefusedByTheRegistryAndNeverCountsLater() public {
        uint256 id = _create(_asVerifier(_terms()), 2 ether);
        assertFalse(_vote(alpha, id, RULE, 0), "recorded, but it can never execute");
        bytes32 hash = _hash(beta, id, RULE, 0);
        vm.prank(beta);
        vm.expectRevert(ShippedDeeds.TooEarly.selector);
        council.vote(id, RULE, 0, hash, _uri(hash));
        assertEq(uint8(_status(id)), uint8(Status.Open));

        // After the deadline the early rejection is from an earlier round.
        _pastDeadline(id);
        assertFalse(_vote(beta, id, RULE, 0), "the early vote does not count after the deadline");
        (, AgentCouncil.Ballot[3] memory b) = council.ballots(id);
        assertFalse(b[0].voted, "the early vote is not in this round");
        assertTrue(b[1].voted);
        assertTrue(_vote(gamma, id, RULE, 0));
        assertEq(uint8(_deed(id).ruling), uint8(Ruling.Rejected));
    }

    function test_anEarlyAcceptanceDoesNotCarryPastTheDeadline() public {
        uint256 id = _create(_asVerifier(_terms()), 2 ether);
        _vote(alpha, id, RULE, 10_000);
        bytes32 before = council.currentRound(id);
        _pastDeadline(id);
        assertTrue(council.currentRound(id) != before, "the deadline opens a new round");
        assertFalse(_vote(beta, id, RULE, 10_000), "a stale vote never counts");
        assertTrue(_vote(alpha, id, RULE, 10_000), "the member votes again in the new round");
        assertEq(uint8(_deed(id).ruling), uint8(Ruling.Accepted));
    }

    function test_partialNeedsTheTermsToAllowIt() public {
        uint256 id = _create(_asVerifier(_terms()), 2 ether);
        _pastDeadline(id);
        _vote(alpha, id, RULE, 5_000);
        bytes32 hash = _hash(beta, id, RULE, 5_000);
        vm.prank(beta);
        vm.expectRevert(ShippedDeeds.PartialNotAllowed.selector);
        council.vote(id, RULE, 5_000, hash, _uri(hash));
    }

    function test_theVerifiersWindowCloses() public {
        uint256 id = _create(_asVerifier(_terms()), 2 ether);
        vm.warp(uint256(_deed(id).terms.deadline) + 3 days + 1);
        _vote(alpha, id, RULE, 0);
        bytes32 hash = _hash(beta, id, RULE, 0);
        vm.prank(beta);
        vm.expectRevert(ShippedDeeds.WindowClosed.selector);
        council.vote(id, RULE, 0, hash, _uri(hash));
    }

    function test_asBackupTheCouncilRulesOnlyInItsWindow() public {
        Terms memory t = _withBackup(_terms());
        t.backupVerifier = address(council);
        uint256 id = _create(t, 2 ether);
        _pastDeadline(id);
        _vote(alpha, id, RULE, 0);
        bytes32 hash = _hash(beta, id, RULE, 0);
        vm.prank(beta);
        vm.expectRevert(ShippedDeeds.TooEarly.selector);
        council.vote(id, RULE, 0, hash, _uri(hash));

        vm.warp(uint256(t.deadline) + 3 days + 1);
        assertTrue(_vote(beta, id, RULE, 0));
        Deed memory d = _deed(id);
        assertEq(uint8(d.ruling), uint8(Ruling.Rejected));
        assertEq(d.ruledBy, address(council));
    }

    function test_voidRulesInvalidAtTheDefaultSplit() public {
        Terms memory t = _asVerifier(_terms());
        t.defaultRemainderBps = 2_000;
        uint256 id = _create(t, 2 ether);
        _pastDeadline(id);
        assertFalse(_vote(alpha, id, INVALID, 0));
        assertTrue(_vote(gamma, id, INVALID, 7_777), "an invalid ruling has no split of its own");
        Deed memory d = _deed(id);
        assertEq(uint8(d.ruling), uint8(Ruling.Invalid));
        assertEq(d.remainderBps, 2_000);
    }

    function test_earlyVoidIsRefusedByTheRegistry() public {
        uint256 id = _create(_asVerifier(_terms()), 2 ether);
        _vote(alpha, id, INVALID, 0);
        bytes32 hash = _hash(gamma, id, INVALID, 0);
        vm.prank(gamma);
        vm.expectRevert(ShippedDeeds.TooEarly.selector);
        council.vote(id, INVALID, 0, hash, _uri(hash));
    }

    function _appealedToTheCouncil() internal returns (uint256 id) {
        Terms memory t = _withPanel(_terms());
        t.appealPanel = address(council);
        id = _create(t, 4 ether);
        _pastDeadline(id);
        vm.prank(verifier);
        registry.rule(id, 0, "Nothing at the named address.");
        vm.prank(alice);
        registry.appeal(id, "The vault is live; the verifier checked the wrong chain.");
    }

    function test_theCouncilUpholdsAnAppealAndKeepsTheBondForTheTreasury() public {
        uint256 id = _appealedToTheCouncil();
        assertFalse(_vote(alpha, id, UPHOLD, 0));
        assertTrue(_vote(beta, id, UPHOLD, 4_000), "an uphold carries no split of its own");
        Deed memory d = _deed(id);
        assertEq(uint8(d.status), uint8(Status.Settled));
        assertEq(uint8(d.ruling), uint8(Ruling.Rejected));
        assertFalse(d.overturned);
        assertEq(registry.owed(address(council), address(weth)), 0.1 ether, "the panel's share");

        uint256 before = weth.balanceOf(treasury);
        vm.prank(gamma);
        assertEq(council.withdraw(address(weth)), 0.1 ether);
        assertEq(weth.balanceOf(treasury), before + 0.1 ether);
        assertEq(weth.balanceOf(address(council)), 0);
    }

    function test_theCouncilOverturnsAnAppeal() public {
        uint256 id = _appealedToTheCouncil();
        assertFalse(_vote(gamma, id, OVERTURN, 10_000));
        assertFalse(_vote(alpha, id, UPHOLD, 0), "an uphold does not match an overturn");
        assertTrue(_vote(beta, id, OVERTURN, 10_000));
        Deed memory d = _deed(id);
        assertTrue(d.overturned);
        assertEq(uint8(d.ruling), uint8(Ruling.Accepted));
        assertEq(registry.owed(alice, address(weth)), 0.1 ether, "the appellant's bond comes back");
        assertEq(registry.owed(address(council), address(weth)), 0);
    }

    function test_appealVotesWaitForAnAppeal() public {
        Terms memory t = _withPanel(_terms());
        t.appealPanel = address(council);
        uint256 id = _create(t, 4 ether);
        bytes32 hash = _hash(alpha, id, UPHOLD, 0);
        vm.prank(alpha);
        vm.expectRevert(AgentCouncil.NotAppealed.selector);
        council.vote(id, UPHOLD, 0, hash, _uri(hash));
        // A ruling vote from the panel reaches the registry, which knows the council is not the
        // verifier.
        _pastDeadline(id);
        _vote(alpha, id, RULE, 0);
        hash = _hash(gamma, id, RULE, 0);
        vm.prank(gamma);
        vm.expectRevert(ShippedDeeds.NotVerifier.selector);
        council.vote(id, RULE, 0, hash, _uri(hash));
    }

    function test_appealWindowCloses() public {
        uint256 id = _appealedToTheCouncil();
        _vote(alpha, id, UPHOLD, 0);
        vm.warp(block.timestamp + 7 days + 1);
        bytes32 hash = _hash(gamma, id, UPHOLD, 0);
        vm.prank(gamma);
        vm.expectRevert(ShippedDeeds.WindowClosed.selector);
        council.vote(id, UPHOLD, 0, hash, _uri(hash));
    }

    function test_aNonMemberIsRefused() public {
        uint256 id = _create(_asVerifier(_terms()), 2 ether);
        bytes32 hash = keccak256("stranger");
        vm.prank(stranger);
        vm.expectRevert(AgentCouncil.NotMember.selector);
        council.vote(id, RULE, 10_000, hash, _uri(hash));
        vm.prank(verifier);
        vm.expectRevert(AgentCouncil.NotMember.selector);
        council.vote(id, RULE, 10_000, hash, _uri(hash));
    }

    function test_malformedVotesAreRefused() public {
        uint256 id = _create(_asVerifier(_terms()), 2 ether);
        bytes32 hash = keccak256("opinion");
        vm.startPrank(alpha);
        vm.expectRevert(AgentCouncil.InvalidOpinion.selector);
        council.vote(id, RULE, 10_000, bytes32(0), _uri(hash));
        vm.expectRevert(AgentCouncil.InvalidOpinion.selector);
        council.vote(id, RULE, 10_000, hash, "");
        bytes memory long = new bytes(257);
        for (uint256 i; i < long.length; ++i) {
            long[i] = "a";
        }
        vm.expectRevert(AgentCouncil.InvalidOpinion.selector);
        council.vote(id, RULE, 10_000, hash, string(long));
        vm.expectRevert(AgentCouncil.InvalidSplit.selector);
        council.vote(id, RULE, 10_001, hash, _uri(hash));
        vm.expectRevert(AgentCouncil.InvalidAction.selector);
        council.vote(id, AgentCouncil.Action.None, 0, hash, _uri(hash));
        vm.expectRevert(AgentCouncil.UnknownDeed.selector);
        council.vote(id + 1, RULE, 10_000, hash, _uri(hash));
        vm.expectRevert(AgentCouncil.NotAppealed.selector);
        council.vote(id, OVERTURN, 10_000, hash, _uri(hash));
        vm.stopPrank();
    }

    function test_constructorRefusesABrokenCouncil() public {
        address[3] memory m = _members();
        string[3] memory l = _labels();
        vm.expectRevert(AgentCouncil.ZeroAddress.selector);
        new AgentCouncil(registry, m, l, address(0));
        vm.expectRevert(AgentCouncil.InvalidRegistry.selector);
        new AgentCouncil(ShippedDeeds(makeAddr("no code")), m, l, treasury);
        m[2] = m[0];
        vm.expectRevert(AgentCouncil.InvalidMembers.selector);
        new AgentCouncil(registry, m, l, treasury);
        m = _members();
        m[1] = address(0);
        vm.expectRevert(AgentCouncil.InvalidMembers.selector);
        new AgentCouncil(registry, m, l, treasury);
        m = _members();
        l[1] = "";
        vm.expectRevert(AgentCouncil.InvalidLabel.selector);
        new AgentCouncil(registry, m, l, treasury);
        l[1] = "A label well over thirty-one bytes";
        vm.expectRevert(AgentCouncil.InvalidLabel.selector);
        new AgentCouncil(registry, m, l, treasury);
    }

    function test_membersAndLabelsAreFixed() public view {
        (address[3] memory m, string[3] memory l) = council.members();
        assertEq(m[0], alpha);
        assertEq(m[1], beta);
        assertEq(m[2], gamma);
        assertEq(l[0], "Alpha");
        assertEq(l[1], "Beta");
        assertEq(l[2], "Gamma");
        assertTrue(council.isMember(gamma));
        assertFalse(council.isMember(stranger));
        assertEq(address(council.REGISTRY()), address(registry));
        assertEq(council.BENEFICIARY(), treasury);
        assertEq(council.THRESHOLD(), 2);
    }

    function test_ballotsShowTheCurrentRound() public {
        uint256 id = _create(_asVerifier(_terms()), 2 ether);
        _pastDeadline(id);
        _vote(beta, id, RULE, 0);
        (bytes32 round, AgentCouncil.Ballot[3] memory b) = council.ballots(id);
        assertEq(round, council.currentRound(id));
        assertEq(b[1].member, beta);
        assertEq(b[1].label, "Beta");
        assertTrue(b[1].voted);
        assertEq(uint8(b[1].action), uint8(RULE));
        assertEq(b[1].remainderBps, 0);
        assertEq(b[1].opinionURI, _uri(_hash(beta, id, RULE, 0)));
        assertEq(b[1].castAt, block.timestamp);
        assertFalse(b[0].voted);
        assertFalse(b[2].voted);
    }

    function test_withdrawSendsVerifierFeesAndPushedPayoutsToTheBeneficiary() public {
        Terms memory t = _asVerifier(_terms());
        t.verifierFee = 0.05 ether;
        uint256 id = _create(t, 2 ether);
        _vote(alpha, id, RULE, 10_000);
        _vote(beta, id, RULE, 10_000);
        assertEq(registry.owed(address(council), address(weth)), 0.05 ether);

        // A keeper pushes the payout to the council itself.
        registry.withdrawFor(address(council), address(weth));
        assertEq(weth.balanceOf(address(council)), 0.05 ether);
        uint256 before = weth.balanceOf(treasury);
        vm.prank(stranger);
        assertEq(council.withdraw(address(weth)), 0.05 ether, "anyone may send it on");
        assertEq(weth.balanceOf(treasury), before + 0.05 ether);

        vm.expectRevert(AgentCouncil.NothingToWithdraw.selector);
        council.withdraw(address(weth));
    }

    function _callbackDeed(CallbackToken token) internal returns (uint256 id) {
        vm.prank(owner);
        registry.setAssetAllowed(address(token), true);
        token.mint(creator, 10 ether);
        vm.prank(creator);
        token.approve(address(registry), type(uint256).max);
        Terms memory t = _asVerifier(_terms());
        t.asset = address(token);
        id = _create(t, 2 ether);
    }

    function test_aTokenCannotReenterTheCouncilWhileItRules() public {
        CallbackToken token = new CallbackToken();
        uint256 id = _callbackDeed(token);
        _pastDeadline(id);
        _vote(alpha, id, RULE, 0);
        // Settling a rejection moves the refund side to the vault: the token calls back then.
        bytes32 hash = keccak256("reentry");
        token.arm(
            address(council), abi.encodeCall(AgentCouncil.vote, (id, RULE, 0, hash, _uri(hash)))
        );
        assertTrue(_vote(gamma, id, RULE, 0));
        assertTrue(token.called());
        assertFalse(token.callbackOk());
        assertEq(
            bytes4(token.callbackError()),
            ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector
        );
        assertEq(uint8(_deed(id).ruling), uint8(Ruling.Rejected));
    }

    function test_aTokenCannotReenterTheCouncilWhileItWithdraws() public {
        CallbackToken token = new CallbackToken();
        Terms memory t = _asVerifier(_terms());
        vm.prank(owner);
        registry.setAssetAllowed(address(token), true);
        token.mint(creator, 10 ether);
        vm.prank(creator);
        token.approve(address(registry), type(uint256).max);
        t.asset = address(token);
        t.verifierFee = 0.05 ether;
        uint256 id = _create(t, 2 ether);
        _vote(alpha, id, RULE, 10_000);
        _vote(beta, id, RULE, 10_000);

        token.arm(address(council), abi.encodeCall(AgentCouncil.withdraw, (address(token))));
        council.withdraw(address(token));
        assertTrue(token.called());
        assertFalse(token.callbackOk());
        assertEq(
            bytes4(token.callbackError()),
            ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector
        );
        assertEq(token.balanceOf(treasury), 0.05 ether, "paid once, to the beneficiary");
    }

    function _cool() internal {
        vm.cool(address(council));
        vm.cool(address(registry));
        vm.cool(address(vault));
        vm.cool(address(records));
        vm.cool(address(weth));
    }

    /// Execution gas as `vm.lastFrameGas` reports it, with every contract's storage cooled first,
    /// so each vote pays for cold reads the way it would in a transaction of its own.
    function test_gas_voteAndExecutingVote() public {
        uint256 id = _create(_asVerifier(_terms()), 2 ether);
        _pastDeadline(id);
        _cool();
        _vote(alpha, id, RULE, 0);
        uint256 first = vm.lastFrameGas().gasTotalUsed;
        _cool();
        _vote(beta, id, RULE, 10_000);
        uint256 changed = vm.lastFrameGas().gasTotalUsed;
        _cool();
        _vote(gamma, id, RULE, 0);
        uint256 executing = vm.lastFrameGas().gasTotalUsed;
        emit log_named_uint("first vote", first);
        emit log_named_uint("a vote that does not match", changed);
        emit log_named_uint("second vote, settles a rejection into the vault", executing);

        uint256 ruled = _create(_withPanel(_asVerifier(_terms())), 2 ether);
        _pastDeadline(ruled);
        _vote(alpha, ruled, RULE, 0);
        _cool();
        _vote(gamma, ruled, RULE, 0);
        uint256 executingWithPanel = vm.lastFrameGas().gasTotalUsed;
        emit log_named_uint("second vote, rules a deed that has a panel", executingWithPanel);

        assertLt(first, 240_000, "a vote");
        assertLt(changed, 240_000, "a vote that does not match");
        assertLt(executing, 450_000, "the executing vote with settlement");
        assertLt(executingWithPanel, 160_000, "the executing vote without settlement");
    }

    function testFuzz_twoMembersAgreeOnAnySplit(uint16 bps, uint8 pair) public {
        bps = uint16(bound(bps, 0, 10_000));
        Terms memory t = _asVerifier(_terms());
        t.allowPartial = true;
        uint256 id = _create(t, 3 ether);
        _pastDeadline(id);
        address[3] memory m = _members();
        uint256 a = pair % 3;
        uint256 b = (a + 1 + (pair / 3) % 2) % 3;
        assertFalse(_vote(m[a], id, RULE, bps));
        assertTrue(_vote(m[b], id, RULE, bps));
        Deed memory d = _deed(id);
        assertEq(d.remainderBps, bps);
        Ruling expected =
            bps == 10_000 ? Ruling.Accepted : bps == 0 ? Ruling.Rejected : Ruling.Partial;
        assertEq(uint8(d.ruling), uint8(expected));
        assertEq(uint8(d.status), uint8(Status.Settled));
    }

    function testFuzz_differentSplitsNeverRule(uint16 x, uint16 y, uint16 z) public {
        x = uint16(bound(x, 0, 10_000));
        y = uint16(bound(y, 0, 10_000));
        z = uint16(bound(z, 0, 10_000));
        vm.assume(x != y && y != z && x != z);
        Terms memory t = _asVerifier(_terms());
        t.allowPartial = true;
        uint256 id = _create(t, 3 ether);
        _pastDeadline(id);
        assertFalse(_vote(alpha, id, RULE, x));
        assertFalse(_vote(beta, id, RULE, y));
        assertFalse(_vote(gamma, id, RULE, z));
        assertEq(uint8(_status(id)), uint8(Status.Open));
    }

    function testFuzz_splitsAboveOneHundredPercentAreRefused(uint16 bps) public {
        bps = uint16(bound(bps, 10_001, type(uint16).max));
        uint256 id = _create(_asVerifier(_terms()), 2 ether);
        bytes32 hash = keccak256("over");
        vm.prank(alpha);
        vm.expectRevert(AgentCouncil.InvalidSplit.selector);
        council.vote(id, RULE, bps, hash, _uri(hash));
    }

    /// Projects with no token can still be judged by the council, with the refund to an address.
    function test_aDeedWithNoProjectWorksTheSame() public {
        Terms memory t = _asVerifier(_terms());
        t.project = address(0);
        t.projectKind = ProjectKind.None;
        t.refundTo = funder;
        uint256 id = _create(t, 1 ether);
        _pastDeadline(id);
        _vote(alpha, id, RULE, 0);
        _vote(beta, id, RULE, 0);
        assertEq(registry.owed(funder, address(weth)), 1 ether);
    }
}
