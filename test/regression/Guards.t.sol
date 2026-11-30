// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ShippedBase } from "../Base.t.sol";
import { ShippedDeeds } from "../../src/ShippedDeeds.sol";
import { DeedFeeSplitFactory } from "../../src/DeedFeeSplitFactory.sol";
import { Terms } from "../../src/interfaces/IShipped.sol";

/// Three guards in the deployed contracts, each run against the calls it refuses.
contract GuardsTest is ShippedBase {
    /// A split's address is known before its deed exists (`predict(deedCount + 1)`), and
    /// `_validate` compares roles only with msg.sender. The factory refuses a split whose address
    /// is one of the deed's roles or its `refundTo`, so a creator can't sit on its own appeal panel
    /// through its split, and `execute` refuses the registry as a target.
    function test_creatorCannotDecideItsOwnAppealThroughItsSplit() public {
        uint256 nextId = registry.deedCount() + 1;
        address futureSplit = splits.predict(nextId);
        Terms memory t = _withPanel(_terms());
        t.appealPanel = futureSplit;
        uint256 id = _create(t, 5 ether);
        assertEq(id, nextId);
        // The factory refuses the split, so nothing exists at the panel's address. A split can't
        // call the registry either: DeedFeeSplitTest.test_executeNeverReachesTheRegistry.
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

    /// The renderer makes every title well-formed UTF-8 before it breaks it into lines, so a title
    /// of stray continuation bytes still renders.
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

    /// A control character escapes to six bytes. `_jsonEscape` writes into a buffer sized once, so
    /// the token URI of a 2,048-byte milestone of control characters fits a 30M-gas eth_call.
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
