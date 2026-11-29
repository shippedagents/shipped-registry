// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ShippedBase } from "./Base.t.sol";
import { ShippedDeeds } from "../src/ShippedDeeds.sol";
import { ShippedRecords } from "../src/ShippedRecords.sol";
import { StaticCallCheck } from "../src/checks/StaticCallCheck.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";
import { Deed, ProjectKind, Ruling, Status, Terms } from "../src/interfaces/IShipped.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";

contract ShippedDeedsTest is ShippedBase {
    function test_create_locksDepositAndMintsBothSides() public {
        uint256 before = weth.balanceOf(creator);
        uint256 id = _create(_terms(), 2 ether);
        assertEq(id, 1);
        assertEq(registry.deedCount(), 1);
        assertEq(weth.balanceOf(creator), before - 2 ether);
        assertEq(weth.balanceOf(address(registry)), 2 ether);
        assertEq(registry.liabilities(address(weth)), 2 ether);
        assertEq(registry.ownerOf(2), creator, "remainder to creator");
        assertEq(registry.ownerOf(3), address(vault), "reversion to vault");
        Deed memory d = _deed(id);
        assertEq(uint8(d.status), uint8(Status.Open));
        assertEq(d.balance, 2 ether);
        assertEq(d.creator, creator);
        assertEq(d.feeBps, FEE_BPS);
        assertEq(d.createdAt, T0);
        assertEq(d.terms.title, "Mainnet v2 live with limit orders");
    }

    function test_create_withoutDepositAndFundedByAnyone() public {
        uint256 id = _create(_terms(), 0);
        vm.prank(funder);
        registry.fund(id, 1 ether);
        vm.prank(creator);
        registry.fund(id, 0.5 ether);
        assertEq(_deed(id).balance, 1.5 ether);
    }

    function test_create_refundToNamedAddress() public {
        Terms memory t = _terms();
        t.project = address(0);
        t.projectKind = ProjectKind.None;
        t.refundTo = funder;
        uint256 id = _create(t, 1 ether);
        assertEq(registry.ownerOf(id * 2 + 1), funder);
    }

    /// Neither contract could ever spend a refund paid to it.
    function test_create_refundToCannotBeTheRegistryOrTheRecords() public {
        Terms memory t = _terms();
        t.project = address(0);
        t.projectKind = ProjectKind.None;
        t.refundTo = address(registry);
        _expectCreateRevert(t, ShippedDeeds.InvalidRefund.selector);
        t.refundTo = address(records);
        _expectCreateRevert(t, ShippedDeeds.InvalidRefund.selector);
    }

    function test_create_storesExclusions() public {
        Terms memory t = _terms();
        t.refundExcluded = new address[](2);
        t.refundExcluded[0] = alice;
        t.refundExcluded[1] = bob;
        uint256 id = _create(t, 1 ether);
        assertEq(_deed(id).terms.refundExcluded.length, 2);
        assertEq(_deed(id).terms.refundExcluded[1], bob);
    }

    function test_create_rejectsBadTerms() public {
        Terms memory t;

        t = _terms();
        t.title = "";
        _expectCreateRevert(t, ShippedDeeds.InvalidTitle.selector);
        t = _terms();
        t.title = string(new bytes(97));
        _expectCreateRevert(t, ShippedDeeds.InvalidTitle.selector);
        t = _terms();
        t.milestone = "";
        _expectCreateRevert(t, ShippedDeeds.InvalidMilestone.selector);
        t = _terms();
        t.milestone = string(new bytes(2049));
        _expectCreateRevert(t, ShippedDeeds.InvalidMilestone.selector);
        t = _terms();
        t.deadline = uint64(block.timestamp + 5 minutes);
        _expectCreateRevert(t, ShippedDeeds.InvalidDeadline.selector);
        t = _terms();
        t.deadline = uint64(block.timestamp + 4 * 365 days);
        _expectCreateRevert(t, ShippedDeeds.InvalidDeadline.selector);
        t = _terms();
        t.asset = address(coin);
        _expectCreateRevert(t, ShippedDeeds.AssetNotAllowed.selector);
        t = _terms();
        t.verifier = creator;
        _expectCreateRevert(t, ShippedDeeds.InvalidVerifier.selector);
        t = _terms();
        t.verifier = address(0);
        t.verifierGrace = 0;
        _expectCreateRevert(t, ShippedDeeds.InvalidVerifier.selector);
        t = _terms();
        t.verifierGrace = 30 minutes;
        _expectCreateRevert(t, ShippedDeeds.InvalidWindow.selector);
        t = _withBackup(_terms());
        t.backupVerifier = verifier;
        _expectCreateRevert(t, ShippedDeeds.InvalidVerifier.selector);
        t = _withBackup(_terms());
        t.backupVerifier = creator;
        _expectCreateRevert(t, ShippedDeeds.InvalidVerifier.selector);
        t = _terms();
        t.backupGrace = 1 days;
        _expectCreateRevert(t, ShippedDeeds.InvalidWindow.selector);
        t = _withPanel(_terms());
        t.appealPanel = creator;
        _expectCreateRevert(t, ShippedDeeds.InvalidAppeal.selector);
        t = _withPanel(_terms());
        t.appealPanel = verifier;
        _expectCreateRevert(t, ShippedDeeds.InvalidAppeal.selector);
        t = _withPanel(_terms());
        t.appealBond = 0;
        _expectCreateRevert(t, ShippedDeeds.InvalidAppeal.selector);
        t = _terms();
        t.appealWindow = 1 days;
        _expectCreateRevert(t, ShippedDeeds.InvalidAppeal.selector);
        t = _terms();
        t.projectKind = ProjectKind.None;
        _expectCreateRevert(t, ShippedDeeds.InvalidProject.selector);
        t = _terms();
        t.project = makeAddr("eoa");
        _expectCreateRevert(t, ShippedDeeds.InvalidProject.selector);
        t = _terms();
        t.project = address(0);
        t.projectKind = ProjectKind.None;
        _expectCreateRevert(t, ShippedDeeds.InvalidRefund.selector);
        t = _terms();
        t.refundTo = creator;
        _expectCreateRevert(t, ShippedDeeds.InvalidRefund.selector);
        t = _terms();
        t.refundTo = funder;
        t.refundCapBps = 100;
        _expectCreateRevert(t, ShippedDeeds.InvalidRefund.selector);
        t = _terms();
        t.refundTo = address(vault);
        _expectCreateRevert(t, ShippedDeeds.InvalidRefund.selector);
        t = _terms();
        t.refundExcluded = new address[](33);
        _expectCreateRevert(t, ShippedDeeds.InvalidRefund.selector);
        t = _terms();
        t.defaultRemainderBps = 10_001;
        _expectCreateRevert(t, ShippedDeeds.InvalidSplit.selector);
        t = _terms();
        t.check = makeAddr("nocode");
        _expectCreateRevert(t, ShippedDeeds.InvalidCheck.selector);
        t = _terms();
        t.checkData = hex"01";
        _expectCreateRevert(t, ShippedDeeds.InvalidCheck.selector);
        t = _terms();
        t.verifier = address(0);
        t.verifierGrace = 0;
        t.check = address(staticCheck);
        t.verifierFee = 1;
        _expectCreateRevert(t, ShippedDeeds.InvalidVerifier.selector);
    }

    function test_create_pausedByOwner() public {
        vm.prank(owner);
        registry.setCreationPaused(true);
        _expectCreateRevert(_terms(), ShippedDeeds.CreationIsPaused.selector);
        vm.prank(owner);
        registry.setCreationPaused(false);
        _create(_terms(), 1 ether);
    }

    function _expectCreateRevert(Terms memory t, bytes4 selector) internal {
        vm.prank(creator);
        vm.expectRevert(selector);
        registry.create(t, 1 ether);
    }

    function test_accept_beforeDeadline_settlesAtOnceWithoutPanel() public {
        Terms memory t = _terms();
        t.verifierFee = 0.05 ether;
        uint256 id = _create(t, 2 ether);
        vm.warp(T0 + 3 days);
        vm.prank(verifier);
        registry.rule(id, 10_000, "Shipped: tx 0xabc");
        Deed memory d = _deed(id);
        assertEq(uint8(d.status), uint8(Status.Settled));
        assertEq(uint8(d.ruling), uint8(Ruling.Accepted));
        assertEq(d.ruledBy, verifier);
        assertEq(d.windowEnd, T0 + 3 days);
        assertEq(d.balance, 2 ether, "balance kept as the settled amount");
        // 2 ETH - 0.05 fee = 1.95 net; protocol 1% of 1.95 = 0.0195
        assertEq(registry.owed(verifier, address(weth)), 0.05 ether);
        assertEq(registry.owed(treasury, address(weth)), 0.0195 ether);
        assertEq(registry.owed(creator, address(weth)), 1.9305 ether);
        assertEq(records.ownerOf(id), creator);
        vm.expectRevert();
        registry.ownerOf(id * 2);
        assertEq(registry.settledCount(), 1);
        assertEq(registry.settledByRulingCount(), 1);
        assertEq(registry.deliveredCount(), 1);
        _withdrawAll();
        assertEq(weth.balanceOf(address(registry)), 0);
        assertEq(registry.liabilities(address(weth)), 0);
    }

    function test_reject_onlyAfterDeadline_refundGoesToVault() public {
        uint256 id = _create(_terms(), 2 ether);
        vm.prank(verifier);
        vm.expectRevert(ShippedDeeds.TooEarly.selector);
        registry.rule(id, 0, "no");
        vm.warp(T0 + 14 days + 1);
        vm.prank(verifier);
        registry.rule(id, 0, "Not live");
        Deed memory d = _deed(id);
        assertEq(uint8(d.ruling), uint8(Ruling.Rejected));
        assertEq(d.windowEnd, T0 + 14 days, "window ends at the deadline");
        assertEq(weth.balanceOf(address(vault)), 2 ether);
        assertEq(vault.getPool(id).funded, 2 ether);
        assertEq(vault.getPool(id).windowStart, T0);
        assertEq(vault.getPool(id).windowEnd, T0 + 14 days);
        assertEq(registry.owed(treasury, address(weth)), 0, "no fee on a refund");
        assertEq(registry.deliveredCount(), 0);
    }

    function test_partial_needsAllowPartial() public {
        uint256 id = _create(_terms(), 1 ether);
        vm.warp(T0 + 15 days);
        vm.prank(verifier);
        vm.expectRevert(ShippedDeeds.PartialNotAllowed.selector);
        registry.rule(id, 6_000, "most of it");

        Terms memory t = _terms();
        t.allowPartial = true;
        t.deadline = uint64(block.timestamp + 1 days);
        uint256 id2 = _create(t, 1 ether);
        vm.warp(block.timestamp + 1 days + 1);
        vm.prank(verifier);
        registry.rule(id2, 6_000, "most of it");
        // 0.6 to remainder minus 1% fee, 0.4 to the vault
        assertEq(registry.owed(creator, address(weth)), 0.594 ether);
        assertEq(registry.owed(treasury, address(weth)), 0.006 ether);
        assertEq(vault.getPool(id2).funded, 0.4 ether);
        assertEq(uint8(_deed(id2).ruling), uint8(Ruling.Partial));
    }

    function test_verifierWindow_thenBackupWindow() public {
        uint256 id = _create(_withBackup(_terms()), 1 ether);
        vm.warp(T0 + 14 days + 3 days + 1);
        vm.prank(verifier);
        vm.expectRevert(ShippedDeeds.WindowClosed.selector);
        registry.rule(id, 10_000, "late");
        vm.warp(T0 + 14 days + 1);
        vm.prank(backup);
        vm.expectRevert(ShippedDeeds.TooEarly.selector);
        registry.rule(id, 10_000, "early");
        vm.warp(T0 + 14 days + 6 days + 1);
        vm.prank(backup);
        vm.expectRevert(ShippedDeeds.WindowClosed.selector);
        registry.rule(id, 10_000, "late");
        vm.warp(T0 + 14 days + 4 days);
        vm.prank(backup);
        registry.rule(id, 10_000, "backup accepts");
        assertEq(_deed(id).ruledBy, backup);
        assertEq(uint8(_deed(id).status), uint8(Status.Settled));
    }

    function test_strangerCannotRule() public {
        uint256 id = _create(_terms(), 1 ether);
        vm.prank(alice);
        vm.expectRevert(ShippedDeeds.NotVerifier.selector);
        registry.rule(id, 10_000, "");
        vm.prank(creator);
        vm.expectRevert(ShippedDeeds.NotVerifier.selector);
        registry.rule(id, 10_000, "");
    }

    function test_invalid_settlesAtDefaultAndPaysVerifier() public {
        Terms memory t = _terms();
        t.defaultRemainderBps = 2_500;
        t.verifierFee = 0.1 ether;
        uint256 id = _create(t, 1 ether);
        vm.prank(verifier);
        vm.expectRevert(ShippedDeeds.TooEarly.selector);
        registry.ruleInvalid(id, "early");
        vm.warp(T0 + 14 days + 1);
        vm.prank(verifier);
        registry.ruleInvalid(id, "The API it measured was shut down");
        assertEq(registry.deliveredCount(), 0, "a voided milestone is not a delivery");
        Deed memory d = _deed(id);
        assertEq(uint8(d.ruling), uint8(Ruling.Invalid));
        assertEq(d.remainderBps, 2_500);
        assertEq(registry.owed(verifier, address(weth)), 0.1 ether);
        // net 0.9: 0.225 to remainder less 1%, 0.675 to vault
        assertEq(registry.owed(creator, address(weth)), 0.22275 ether);
        assertEq(vault.getPool(id).funded, 0.675 ether);
    }

    function test_concede_refundsEverythingAtOnce() public {
        Terms memory t = _withPanel(_terms());
        t.verifierFee = 0.1 ether;
        uint256 id = _create(t, 1 ether);
        vm.warp(T0 + 2 days);
        vm.prank(alice);
        vm.expectRevert(ShippedDeeds.NotCreator.selector);
        registry.concede(id, "");
        vm.prank(creator);
        registry.concede(id, "We are not shipping this");
        Deed memory d = _deed(id);
        assertEq(uint8(d.status), uint8(Status.Settled), "no appeal window for a concession");
        assertEq(uint8(d.ruling), uint8(Ruling.Conceded));
        assertEq(d.windowEnd, T0 + 2 days);
        assertEq(registry.owed(verifier, address(weth)), 0, "no verifier fee");
        assertEq(vault.getPool(id).funded, 1 ether);
    }

    function test_settleDefault_afterAllWindows() public {
        Terms memory t = _withBackup(_terms());
        t.verifierFee = 0.1 ether;
        uint256 id = _create(t, 1 ether);
        (,,, uint64 defaultAt,,) = registry.timeline(id);
        assertEq(defaultAt, T0 + 14 days + 3 days + 3 days);
        vm.warp(defaultAt);
        vm.expectRevert(ShippedDeeds.TooEarly.selector);
        registry.settleDefault(id);
        vm.warp(defaultAt + 1);
        vm.prank(alice);
        registry.settleDefault(id);
        Deed memory d = _deed(id);
        assertEq(uint8(d.ruling), uint8(Ruling.Default));
        assertEq(d.ruledBy, address(0));
        assertEq(registry.owed(verifier, address(weth)), 0, "silence earns nothing");
        assertEq(vault.getPool(id).funded, 1 ether);
        assertEq(registry.settledByRulingCount(), 0);
    }

    function test_settleDefault_canPayTheCreator() public {
        Terms memory t = _terms();
        t.defaultRemainderBps = 10_000;
        uint256 id = _create(t, 1 ether);
        vm.warp(T0 + 17 days + 1);
        registry.settleDefault(id);
        assertEq(registry.owed(creator, address(weth)), 0.99 ether);
        assertEq(registry.deliveredCount(), 0, "silence never counts as delivered");
        (,,,, uint64 appealEnd,) = registry.timeline(id);
        assertEq(appealEnd, 0, "no appeal window after silence");
    }

    function test_ruledDeedCannotBeFundedOrRuledAgain() public {
        uint256 id = _create(_withPanel(_terms()), 1 ether);
        vm.prank(verifier);
        registry.rule(id, 10_000, "ok");
        assertEq(uint8(_deed(id).status), uint8(Status.Ruled));
        vm.prank(funder);
        vm.expectRevert(ShippedDeeds.NotOpen.selector);
        registry.fund(id, 1 ether);
        vm.prank(verifier);
        vm.expectRevert(ShippedDeeds.NotOpen.selector);
        registry.rule(id, 0, "changed my mind");
        vm.prank(creator);
        vm.expectRevert(ShippedDeeds.NotOpen.selector);
        registry.concede(id, "");
    }

    function test_unknownDeed() public {
        vm.expectRevert(ShippedDeeds.UnknownDeed.selector);
        registry.getDeed(1);
        vm.expectRevert(ShippedDeeds.UnknownDeed.selector);
        registry.fund(7, 1);
    }

    function test_evidence_byPartiesOnly() public {
        uint256 id = _create(_withPanel(_withBackup(_terms())), 1 ether);
        vm.prank(creator);
        registry.postEvidence(id, "https://example.xyz/release", keccak256("release"));
        vm.prank(verifier);
        registry.postEvidence(id, "ipfs://note", bytes32(0));
        vm.prank(panel);
        registry.postEvidence(id, "ipfs://panel", bytes32(0));
        vm.prank(alice);
        vm.expectRevert(ShippedDeeds.NotPoster.selector);
        registry.postEvidence(id, "ipfs://x", bytes32(0));
        vm.prank(creator);
        vm.expectRevert(ShippedDeeds.InvalidEvidence.selector);
        registry.postEvidence(id, "", bytes32(0));
    }

    function _checkTerms(uint256 threshold) internal view returns (Terms memory t) {
        t = _terms();
        t.verifier = address(0);
        t.verifierGrace = 0;
        t.check = address(staticCheck);
        t.checkData = abi.encode(
            address(nft),
            abi.encodeWithSignature("totalSupply()"),
            StaticCallCheck.Op.Gte,
            threshold
        );
    }

    function test_check_markHoldConfirm() public {
        uint256 id = _create(_checkTerms(3), 1 ether);
        assertFalse(registry.checkMet(id));
        vm.expectRevert(ShippedDeeds.CheckNotMet.selector);
        registry.markCheck(id);
        nft.mint(alice);
        nft.mint(alice);
        nft.mint(bob);
        assertTrue(registry.checkMet(id));
        registry.markCheck(id);
        uint64 markedAt = _deed(id).checkMetAt;
        vm.warp(block.timestamp + 20 minutes);
        registry.markCheck(id); // a sample while the check holds leaves the mark alone
        assertEq(_deed(id).checkMetAt, markedAt);
        vm.expectRevert(ShippedDeeds.TooEarly.selector);
        registry.confirmCheck(id);
        vm.warp(markedAt);
        vm.warp(block.timestamp + 1 hours);
        assertTrue(registry.confirmCheck(id));
        Deed memory d = _deed(id);
        assertEq(uint8(d.ruling), uint8(Ruling.CheckMet));
        assertEq(d.ruledBy, address(staticCheck));
        assertEq(uint8(d.status), uint8(Status.Settled));
        assertEq(registry.owed(creator, address(weth)), 0.99 ether);
    }

    function test_check_lapsesWhenNoLongerMet() public {
        uint256 id = _create(_checkTerms(1), 1 ether);
        nft.mint(alice);
        registry.markCheck(id);
        // A check that stops holding lapses; a new mark can be set before the deadline.
        vm.mockCall(address(nft), abi.encodeWithSignature("totalSupply()"), abi.encode(0));
        vm.warp(block.timestamp + 2 hours);
        assertFalse(registry.confirmCheck(id));
        assertEq(_deed(id).checkMetAt, 0);
        vm.clearMockedCalls();
        registry.markCheck(id);
        vm.warp(block.timestamp + 1 hours + 1 days + 1);
        assertFalse(registry.confirmCheck(id), "confirmation window passed");
    }

    function test_check_anyoneCanLapseAMarkThatStopsHolding() public {
        uint256 id = _create(_checkTerms(1), 1 ether);
        nft.mint(alice);
        registry.markCheck(id);
        vm.mockCall(address(nft), abi.encodeWithSignature("totalSupply()"), abi.encode(0));
        vm.prank(bob);
        registry.markCheck(id);
        assertEq(_deed(id).checkMetAt, 0, "a sample that reads false clears the mark");
        vm.clearMockedCalls();
        vm.warp(block.timestamp + 1 hours);
        vm.expectRevert(ShippedDeeds.NotMarked.selector);
        registry.confirmCheck(id);
    }

    function test_check_refusesToRunOnStarvedGas() public {
        uint256 id = _create(_checkTerms(1), 1 ether);
        nft.mint(alice);
        registry.markCheck(id);
        vm.warp(block.timestamp + 1 hours);
        (bool ok,) = address(registry).call{ gas: 400_000 }(
            abi.encodeCall(ShippedDeeds.confirmCheck, (id))
        );
        assertFalse(ok, "a starved confirmation reverts instead of lapsing the mark");
        assertGt(_deed(id).checkMetAt, 0);
        assertTrue(registry.confirmCheck(id));
    }

    function test_check_cannotBeMarkedAfterDeadline_defaultAfterConfirmWindow() public {
        uint256 id = _create(_checkTerms(1), 1 ether);
        vm.warp(T0 + 14 days + 1);
        nft.mint(alice);
        vm.expectRevert(ShippedDeeds.WindowClosed.selector);
        registry.markCheck(id);
        (,,, uint64 defaultAt,,) = registry.timeline(id);
        assertEq(defaultAt, T0 + 14 days + 1 hours + 1 days);
        vm.warp(defaultAt + 1);
        registry.settleDefault(id);
        assertEq(vault.getPool(id).funded, 1 ether);
    }

    function test_check_markedAtDeadlineConfirmsAfter() public {
        uint256 id = _create(_checkTerms(1), 1 ether);
        nft.mint(alice);
        vm.warp(T0 + 14 days);
        registry.markCheck(id);
        vm.warp(T0 + 14 days + 1 hours);
        assertTrue(registry.confirmCheck(id));
    }

    function test_appeal_overturnReturnsBondAndResplits() public {
        Terms memory t = _withPanel(_terms());
        t.verifierFee = 0.1 ether;
        uint256 id = _create(t, 1 ether);
        vm.prank(verifier);
        registry.rule(id, 10_000, "looks shipped");
        vm.prank(panel);
        vm.expectRevert(ShippedDeeds.PanelCannotAppeal.selector);
        registry.appeal(id, "");
        uint256 aliceBefore = weth.balanceOf(alice);
        vm.prank(alice);
        registry.appeal(id, "The app is a mockup");
        assertEq(weth.balanceOf(alice), aliceBefore - 0.1 ether);
        assertEq(uint8(_deed(id).status), uint8(Status.Appealed));
        vm.prank(verifier);
        vm.expectRevert(ShippedDeeds.NotPanel.selector);
        registry.decideAppeal(id, true, 0, "");
        vm.prank(panel);
        registry.decideAppeal(id, true, 0, "Not delivered");
        Deed memory d = _deed(id);
        assertTrue(d.overturned);
        assertEq(uint8(d.ruling), uint8(Ruling.Rejected));
        assertEq(registry.owed(alice, address(weth)), 0.1 ether, "bond back");
        assertEq(registry.owed(verifier, address(weth)), 0, "overturned ruling earns nothing");
        assertEq(vault.getPool(id).funded, 1 ether);
    }

    function test_appeal_upheldPaysPanel() public {
        uint256 id = _create(_withPanel(_terms()), 1 ether);
        vm.prank(verifier);
        registry.rule(id, 10_000, "ok");
        vm.prank(alice);
        registry.appeal(id, "disagree");
        vm.prank(panel);
        registry.decideAppeal(id, false, 0, "Delivery confirmed");
        assertEq(registry.owed(panel, address(weth)), 0.1 ether);
        assertEq(registry.owed(creator, address(weth)), 0.99 ether);
        assertFalse(_deed(id).overturned);
    }

    function test_appeal_silentPanelReturnsBondAndRulingStands() public {
        uint256 id = _create(_withPanel(_terms()), 1 ether);
        vm.prank(verifier);
        registry.rule(id, 10_000, "ok");
        vm.prank(alice);
        registry.appeal(id, "disagree");
        vm.warp(block.timestamp + 7 days);
        vm.expectRevert(ShippedDeeds.TooEarly.selector);
        registry.finalize(id);
        vm.warp(block.timestamp + 1);
        vm.prank(panel);
        vm.expectRevert(ShippedDeeds.WindowClosed.selector);
        registry.decideAppeal(id, true, 0, "late");
        registry.finalize(id);
        assertEq(registry.owed(alice, address(weth)), 0.1 ether);
        assertEq(registry.owed(creator, address(weth)), 0.99 ether);
    }

    function test_appeal_windowAndFinalize() public {
        uint256 id = _create(_withPanel(_terms()), 1 ether);
        vm.prank(verifier);
        registry.rule(id, 10_000, "ok");
        vm.expectRevert(ShippedDeeds.TooEarly.selector);
        registry.finalize(id);
        vm.warp(block.timestamp + 2 days + 1);
        vm.prank(alice);
        vm.expectRevert(ShippedDeeds.WindowClosed.selector);
        registry.appeal(id, "late");
        registry.finalize(id);
        assertEq(uint8(_deed(id).status), uint8(Status.Settled));
        vm.expectRevert(ShippedDeeds.NotRuled.selector);
        registry.finalize(id);
    }

    function test_appeal_overturnToPartialNeedsAllowPartial() public {
        uint256 id = _create(_withPanel(_terms()), 1 ether);
        vm.prank(verifier);
        registry.rule(id, 10_000, "ok");
        vm.prank(alice);
        registry.appeal(id, "only half");
        vm.prank(panel);
        vm.expectRevert(ShippedDeeds.PartialNotAllowed.selector);
        registry.decideAppeal(id, true, 5_000, "");
    }

    function test_withdraw_andWithdrawFor() public {
        uint256 id = _create(_terms(), 1 ether);
        vm.prank(verifier);
        registry.rule(id, 10_000, "ok");
        uint256 before = weth.balanceOf(creator);
        vm.prank(alice);
        registry.withdrawFor(creator, address(weth));
        assertEq(weth.balanceOf(creator), before + 0.99 ether);
        vm.expectRevert(ShippedDeeds.NothingOwed.selector);
        registry.withdrawFor(creator, address(weth));
        vm.prank(treasury);
        registry.withdraw(address(weth));
        assertEq(weth.balanceOf(treasury), 0.01 ether);
    }

    function test_tokensAreSoulbound() public {
        uint256 id = _create(_terms(), 1 ether);
        vm.prank(creator);
        vm.expectRevert(ShippedDeeds.Soulbound.selector);
        registry.transferFrom(creator, alice, id * 2);
        vm.prank(verifier);
        registry.rule(id, 10_000, "ok");
        vm.prank(creator);
        vm.expectRevert(ShippedRecords.Soulbound.selector);
        records.transferFrom(creator, alice, id);
    }

    function test_ownerPowers() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        registry.setFeeBps(10);
        vm.prank(owner);
        vm.expectRevert(ShippedDeeds.InvalidFee.selector);
        registry.setFeeBps(501);
        uint256 first = _create(_terms(), 1 ether);
        vm.prank(owner);
        registry.setFeeBps(300);
        uint256 second = _create(_terms(), 1 ether);
        assertEq(_deed(first).feeBps, FEE_BPS, "open deeds keep their fee");
        assertEq(_deed(second).feeBps, 300);
        vm.prank(owner);
        registry.setAssetAllowed(address(weth), false);
        vm.prank(verifier);
        registry.rule(first, 10_000, "ok");
        assertEq(uint8(_deed(first).status), uint8(Status.Settled), "delisting leaves deeds alone");
    }

    function test_usdEscrowWithSixDecimals() public {
        Terms memory t = _terms();
        t.asset = address(usd);
        uint256 id = _create(t, 2_500e6);
        vm.warp(T0 + 15 days);
        vm.prank(verifier);
        registry.rule(id, 0, "missed");
        assertEq(usd.balanceOf(address(vault)), 2_500e6);
    }

    function test_verifierFeeIsCappedAtTenPercent() public {
        Terms memory t = _terms();
        t.verifierFee = 5 ether;
        uint256 id = _create(t, 2 ether);
        vm.warp(T0 + 14 days + 1);
        vm.prank(verifier);
        registry.rule(id, 0, "not shipped");
        assertEq(registry.owed(verifier, address(weth)), 0.2 ether, "ten percent, not the escrow");
        assertEq(vault.getPool(id).funded, 1.8 ether, "the refund survives a greedy fee");
    }

    function testFuzz_settlementConservesEscrow(
        uint96 deposit,
        uint16 bps,
        uint16 fee,
        uint96 verifierFee
    ) public {
        deposit = uint96(bound(deposit, 1, 500 ether));
        bps = uint16(bound(bps, 0, 10_000));
        fee = uint16(bound(fee, 0, 500));
        vm.prank(owner);
        registry.setFeeBps(fee);
        Terms memory t = _terms();
        t.allowPartial = true;
        t.verifierFee = verifierFee;
        uint256 id = _create(t, deposit);
        vm.warp(T0 + 14 days + 1);
        vm.prank(verifier);
        registry.rule(id, bps, "fuzz");
        uint256 paid = registry.owed(creator, address(weth))
            + registry.owed(treasury, address(weth)) + registry.owed(verifier, address(weth))
            + vault.getPool(id).funded;
        assertEq(paid, deposit, "every wei accounted for");
        assertEq(weth.balanceOf(address(registry)), registry.liabilities(address(weth)));
    }

    function _withdrawAll() internal {
        address[4] memory who = [creator, treasury, verifier, alice];
        for (uint256 i; i < who.length; ++i) {
            if (registry.owed(who[i], address(weth)) > 0) {
                registry.withdrawFor(who[i], address(weth));
            }
        }
    }
}
