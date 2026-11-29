// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ShippedBase } from "../Base.t.sol";
import { ShippedDeeds } from "../../src/ShippedDeeds.sol";
import { Deed, ProjectKind, Ruling, Status, Terms } from "../../src/interfaces/IShipped.sol";

/// The job flow in docs/integration.md: the worker opens a bond with its own stake, the client
/// funds the payment, and the reviewer accepts, rejects or stays silent.
contract JobTest is ShippedBase {
    uint256 internal constant PAYMENT = 100e6;
    uint256 internal constant STAKE = 5e6;
    uint128 internal constant REVIEW_FEE = 0.25e6;

    address internal worker = creator;
    address internal client = alice;
    address internal reviewer = verifier;

    function _jobTerms() internal view returns (Terms memory t) {
        t.title = "Landing page copy, three variants";
        t.milestone = string.concat(
            "Three variants of the landing page copy, delivered as a public document.",
            "\n\n[shipped-job:1 amount=100000000 bond=5000000]"
        );
        t.projectKind = ProjectKind.None;
        t.refundTo = client;
        t.asset = address(usd);
        t.deadline = uint64(block.timestamp + 3 days);
        t.verifier = reviewer;
        t.verifierGrace = 2 days;
        t.verifierFee = REVIEW_FEE;
        t.refundExcluded = new address[](0);
    }

    function _openAndFund() internal returns (uint256 id) {
        vm.prank(worker);
        id = registry.create(_jobTerms(), STAKE);
        vm.prank(client);
        registry.fund(id, PAYMENT);
        assertEq(_deed(id).balance, PAYMENT + STAKE);
    }

    function test_acceptedJobPaysTheWorker() public {
        uint256 id = _openAndFund();
        vm.prank(reviewer);
        registry.rule(id, 10_000, "Delivered: three variants at the linked document.");

        Deed memory d = _deed(id);
        assertEq(uint8(d.status), uint8(Status.Settled), "no panel: the ruling settles at once");
        assertEq(uint8(d.ruling), uint8(Ruling.Accepted));
        uint256 net = PAYMENT + STAKE - REVIEW_FEE;
        uint256 protocolFee = net * FEE_BPS / 10_000;
        assertEq(registry.owed(worker, address(usd)), net - protocolFee);
        assertEq(registry.owed(reviewer, address(usd)), REVIEW_FEE);
        assertEq(registry.owed(treasury, address(usd)), protocolFee);
        assertEq(registry.owed(client, address(usd)), 0);

        uint256 before = usd.balanceOf(worker);
        registry.withdrawFor(worker, address(usd));
        assertEq(usd.balanceOf(worker), before + net - protocolFee);
    }

    function test_rejectedJobRefundsTheClient() public {
        uint256 id = _openAndFund();
        vm.prank(reviewer);
        vm.expectRevert(ShippedDeeds.TooEarly.selector);
        registry.rule(id, 0, "Not delivered.");

        vm.warp(uint256(_deed(id).terms.deadline) + 1);
        vm.prank(reviewer);
        registry.rule(id, 0, "Not delivered.");

        assertEq(uint8(_deed(id).ruling), uint8(Ruling.Rejected));
        assertEq(registry.owed(client, address(usd)), PAYMENT + STAKE - REVIEW_FEE);
        assertEq(registry.owed(reviewer, address(usd)), REVIEW_FEE);
        assertEq(registry.owed(worker, address(usd)), 0);
        assertEq(registry.owed(treasury, address(usd)), 0, "no fee on a refund");
    }

    function test_silentReviewerRefundsTheClientInFull() public {
        uint256 id = _openAndFund();
        (,,, uint64 defaultAt,,) = registry.timeline(id);
        assertEq(defaultAt, _deed(id).terms.deadline + 2 days);

        vm.warp(defaultAt);
        vm.expectRevert(ShippedDeeds.TooEarly.selector);
        registry.settleDefault(id);

        vm.warp(uint256(defaultAt) + 1);
        vm.prank(makeAddr("anyone"));
        registry.settleDefault(id);

        assertEq(uint8(_deed(id).ruling), uint8(Ruling.Default));
        assertEq(registry.owed(client, address(usd)), PAYMENT + STAKE);
        assertEq(registry.owed(reviewer, address(usd)), 0, "silence earns no fee");
    }

    function test_reviewerWindowClosesAtTheGrace() public {
        uint256 id = _openAndFund();
        (, uint64 verifierEnd,,,,) = registry.timeline(id);
        vm.warp(uint256(verifierEnd) + 1);
        vm.prank(reviewer);
        vm.expectRevert(ShippedDeeds.WindowClosed.selector);
        registry.rule(id, 10_000, "Late.");
    }
}
