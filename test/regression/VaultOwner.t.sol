// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ShippedBase } from "../Base.t.sol";
import { RefundVault } from "../../src/RefundVault.sol";

/// Regression test. The registry and the RefundVault, where every refund side lands, have the
/// same owner, as they do on mainnet. The vault owner could once veto the
/// publisher's honest root, make itself the publisher with `setPublisher` and propose a root that
/// paid itself, final two days later. Each pool now keeps the publisher it was funded under, the
/// owner can never be the publisher, and the vault's NatSpec states who can do what with a refund.
/// The test replays the attack and asserts the holders' refund stays put.
contract VaultOwnerTest is ShippedBase {
    address internal sink = makeAddr("sink");

    function test_ownerCannotRedirectAHolderRefund() public {
        uint256 id = _create(_terms(), 3 ether);
        vm.warp(T0 + 14 days + 1);
        vm.prank(verifier);
        registry.rule(id, 0, "not shipped");
        assertEq(vault.getPool(id).funded, 3 ether, "the holders' refund is in the vault");

        // The publisher proposes the honest allocation (COIN: alice 600, bob 400).
        bytes32 a = vault.leafHash(id, alice, 1.8 ether);
        bytes32 b = vault.leafHash(id, bob, 1.2 ether);
        vm.prank(publisher);
        vault.propose(id, _hashPair(a, b), 3 ether, keccak256("manifest"), "https://api/m");

        // The owner strikes it and installs its own publisher and root, in one block.
        vm.startPrank(owner);
        vault.veto(id, "recomputing");
        try vault.setPublisher(sink) { } catch { }
        vm.stopPrank();
        bytes32 root = vault.leafHash(id, sink, 3 ether);
        vm.prank(sink);
        try vault.propose(id, root, 3 ether, bytes32(0), "") { } catch { }

        vm.warp(block.timestamp + 2 days);
        try vault.claim(id, sink, 3 ether, new bytes32[](0)) { } catch { }

        assertEq(weth.balanceOf(sink), 0, "the vault owner took the holders' refund");
    }
}
