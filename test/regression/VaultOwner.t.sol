// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ShippedBase } from "../Base.t.sol";
import { RefundVault } from "../../src/RefundVault.sol";

/// The vault owner's rules over refund pools, as the README and the trust page state them. The
/// registry and the vault have the same owner, as on mainnet, and these contracts build to the
/// bytecode deployed there.
contract VaultOwnerTest is ShippedBase {
    address internal fresh = makeAddr("fresh");

    function _holdersRefund() internal returns (uint256 id) {
        id = _create(_terms(), 3 ether);
        vm.warp(T0 + 14 days + 1);
        vm.prank(verifier);
        registry.rule(id, 0, "not shipped");
        assertEq(vault.getPool(id).funded, 3 ether);
    }

    /// COIN is held 600 by alice and 400 by bob.
    function _proposeRoot(uint256 id) internal returns (bytes32 a, bytes32 b) {
        a = vault.leafHash(id, alice, 1.8 ether);
        b = vault.leafHash(id, bob, 1.2 ether);
        vm.prank(publisher);
        vault.propose(id, _hashPair(a, b), 3 ether, keccak256("manifest"), "https://api/m");
    }

    /// A veto and `setPublisher` leave a funded pool with the publisher it was funded under.
    function test_poolKeepsItsPublisherThroughAVetoAndSetPublisher() public {
        uint256 id = _holdersRefund();
        _proposeRoot(id);

        vm.startPrank(owner);
        vault.veto(id, "recomputing");
        vault.setPublisher(fresh);
        vm.expectRevert(RefundVault.TooEarly.selector);
        vault.reassign(id, fresh);
        vm.stopPrank();
        assertEq(vault.getPool(id).publisher, publisher);

        bytes32 root = vault.leafHash(id, fresh, 3 ether);
        vm.prank(fresh);
        vm.expectRevert(RefundVault.NotPublisher.selector);
        vault.propose(id, root, 3 ether, bytes32(0), "");

        vm.warp(block.timestamp + 2 days);
        vm.expectRevert(RefundVault.NotActive.selector);
        vault.claim(id, fresh, 3 ether, new bytes32[](0));
        assertEq(weth.balanceOf(fresh), 0);
        assertEq(weth.balanceOf(address(vault)), 3 ether);
    }

    function test_publisherCanBeAnyAddressExceptTheOwner() public {
        vm.startPrank(owner);
        vm.expectRevert(RefundVault.OwnerCannotPublish.selector);
        vault.setPublisher(owner);
        vault.setPublisher(fresh);
        vm.stopPrank();
        assertEq(vault.publisher(), fresh);
    }

    /// Each root can be vetoed during its review, however many came before it.
    function test_vetoHasNoLimit() public {
        uint256 id = _holdersRefund();
        uint256 fundedAt = block.timestamp;
        bytes32[] memory proof = new bytes32[](1);
        while (block.timestamp < fundedAt + 60 days) {
            (, proof[0]) = _proposeRoot(id);
            vm.warp(block.timestamp + 2 days - 1);
            vm.prank(owner);
            vault.veto(id, "recomputing");
            vm.warp(block.timestamp + 1);
            vm.expectRevert(RefundVault.NotActive.selector);
            vault.claim(id, alice, 1.8 ether, proof);
        }
        assertEq(vault.getPool(id).publisher, publisher);
        assertEq(weth.balanceOf(address(vault)), 3 ether);
    }

    /// `reassign` opens 14 days after the last proposal, and the new publisher's root becomes final
    /// after the usual review.
    function test_reassignNeedsFourteenDaysWithoutAProposal() public {
        uint256 id = _holdersRefund();
        _proposeRoot(id);
        uint256 proposedAt = block.timestamp;
        vm.prank(owner);
        vault.veto(id, "recomputing");

        vm.warp(proposedAt + 14 days - 1);
        vm.prank(owner);
        vm.expectRevert(RefundVault.TooEarly.selector);
        vault.reassign(id, fresh);
        vm.warp(proposedAt + 14 days);
        vm.prank(owner);
        vault.reassign(id, fresh);
        assertEq(vault.getPool(id).publisher, fresh);

        bytes32 root = vault.leafHash(id, fresh, 3 ether);
        vm.prank(fresh);
        vault.propose(id, root, 3 ether, bytes32(0), "");
        vm.warp(block.timestamp + 2 days);
        vault.claim(id, fresh, 3 ether, new bytes32[](0));

        assertEq(weth.balanceOf(fresh), 3 ether);
        assertEq(weth.balanceOf(alice), 1_000 ether);
        assertEq(weth.balanceOf(address(vault)), 0);
    }

    /// A pool takes the publisher in office when its bond settles, including a bond that was
    /// already open when the publisher was set.
    function test_setPublisherAppliesToPoolsFundedLater() public {
        uint256 id = _create(_terms(), 3 ether);
        vm.prank(owner);
        vault.setPublisher(fresh);
        vm.warp(T0 + 14 days + 1);
        vm.prank(verifier);
        registry.rule(id, 0, "not shipped");
        assertEq(vault.getPool(id).publisher, fresh);
    }
}
