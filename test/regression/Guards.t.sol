// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ShippedBase } from "../Base.t.sol";
import { ShippedDeeds } from "../../src/ShippedDeeds.sol";
import { DeedFeeSplitFactory } from "../../src/DeedFeeSplitFactory.sol";
import { Terms } from "../../src/interfaces/IShipped.sol";

/// Regression tests for three guards added before deployment. Each replays the original attack
/// and asserts that it now fails.
contract GuardsTest is ShippedBase {
    /// A split's address is known before its deed exists (`predict(deedCount + 1)`), and
    /// `_validate` only compares roles with msg.sender. A creator could name its future split as
    /// the appeal panel, appeal the verifier's rejection and overturn it through `execute`. The
    /// factory now refuses a split whose address is one of the deed's roles or its `refundTo`, and
    /// `execute` refuses the registry as a target.
    function test_creatorCannotDecideItsOwnAppealThroughItsSplit() public {
        uint256 nextId = registry.deedCount() + 1;
        address futureSplit = splits.predict(nextId);
        Terms memory t = _withPanel(_terms());
        t.appealPanel = futureSplit;
        uint256 id = _create(t, 5 ether);
        assertEq(id, nextId);
        // Fixed at the source: the factory refuses a split whose address one of the deed's roles
        // names, so the creator can never hold the panel through it. (Separately, a split can no
        // longer call the registry at all: DeedFeeSplitTest.test_executeNeverReachesTheRegistry.)
        vm.prank(creator);
        vm.expectRevert(DeedFeeSplitFactory.SplitIsARole.selector);
        splits.create(id, 1);
        assertEq(futureSplit.code.length, 0, "no split exists at the named panel address");

        vm.warp(uint256(t.deadline) + 1);
        vm.prank(verifier);
        registry.rule(id, 0, "not shipped");
        vm.prank(creator);
        registry.appeal(id, "disagree");

        assertEq(
            registry.owed(creator, address(weth)),
            0,
            "the creator overturned the rejection of its own deed as its appeal panel"
        );
    }

    /// A title of stray UTF-8 continuation bytes used to make the line breaker underflow, so a
    /// creator could make its deed tokens and its record unrenderable (for example to keep a NOT
    /// SHIPPED stamp out of wallets). The renderer now makes every title well-formed UTF-8 before
    /// it breaks it into lines.
    function test_tokenURIRendersATitleWithStrayContinuationBytes() public {
        bytes memory title = new bytes(61);
        for (uint256 i; i < 61; ++i) {
            title[i] = i < 20 ? bytes1("a") : i == 20 ? bytes1(" ") : bytes1(0x80);
        }
        Terms memory t = _terms();
        t.title = string(title);
        uint256 id = _create(t, 1 ether);
        (bool ok,) = address(registry).call(abi.encodeCall(ShippedDeeds.tokenURI, (id * 2)));
        assertTrue(ok, "tokenURI reverts for this title");
    }

    /// `_jsonEscape` used to re-copy its whole output for every input byte, and a control
    /// character becomes six bytes, so a 2,048-byte milestone of control characters needed about
    /// 300M gas of memory. It now escapes into a buffer sized once, and the token URI fits a
    /// 30M-gas eth_call.
    function test_tokenURIRendersAControlCharacterMilestoneInAnEthCall() public {
        bytes memory milestone = new bytes(2_048);
        for (uint256 i; i < milestone.length; ++i) {
            milestone[i] = bytes1(0x01);
        }
        Terms memory t = _terms();
        t.milestone = string(milestone);
        uint256 id = _create(t, 1 ether);
        (bool ok,) = address(registry).call{ gas: 30_000_000 }(
            abi.encodeCall(ShippedDeeds.tokenURI, (id * 2))
        );
        assertTrue(ok, "tokenURI runs out of 30M gas for this milestone");
    }
}
