// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ShippedBase } from "./Base.t.sol";
import { RefundVault } from "../src/RefundVault.sol";
import { Terms } from "../src/interfaces/IShipped.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";

contract RefundVaultTest is ShippedBase {
    uint256 internal id;
    address internal carol = makeAddr("carol");

    function setUp() public override {
        super.setUp();
        id = _create(_terms(), 3 ether);
        vm.warp(T0 + 14 days + 1);
        vm.prank(verifier);
        registry.rule(id, 0, "not shipped");
    }

    /// A three-leaf tree built the way the publisher builds it: leaves paired in order, an odd
    /// leaf paired with itself.
    function _tree(uint256[3] memory amounts)
        internal
        view
        returns (bytes32 root, bytes32[3] memory leaves, bytes32 h01, bytes32 h22)
    {
        leaves[0] = vault.leafHash(id, alice, amounts[0]);
        leaves[1] = vault.leafHash(id, bob, amounts[1]);
        leaves[2] = vault.leafHash(id, carol, amounts[2]);
        h01 = _hashPair(leaves[0], leaves[1]);
        h22 = _hashPair(leaves[2], leaves[2]);
        root = _hashPair(h01, h22);
    }

    function _proposeAndActivate(uint256[3] memory amounts) internal returns (bytes32 root) {
        (root,,,) = _tree(amounts);
        vm.prank(publisher);
        vault.propose(
            id, root, amounts[0] + amounts[1] + amounts[2], keccak256("manifest"), "https://api/m"
        );
        vm.warp(block.timestamp + 2 days);
    }

    function test_fundedByTheRegistry() public view {
        RefundVault.Pool memory p = vault.getPool(id);
        assertEq(p.asset, address(weth));
        assertEq(p.funded, 3 ether);
        assertEq(vault.reserved(address(weth)), 3 ether);
        assertFalse(vault.isActive(id));
    }

    function test_onlyRegistryCredits() public {
        vm.expectRevert(RefundVault.NotRegistry.selector);
        vault.credit(9, address(weth), 1, 0, 0);
    }

    function test_proposeRules() public {
        (bytes32 root,,,) = _tree([uint256(1 ether), 1 ether, 1 ether]);
        vm.expectRevert(RefundVault.NotPublisher.selector);
        vault.propose(id, root, 3 ether, 0, "");
        vm.startPrank(publisher);
        vm.expectRevert(RefundVault.NotFunded.selector);
        vault.propose(id + 1, root, 1, 0, "");
        vm.expectRevert(RefundVault.InvalidTotal.selector);
        vault.propose(id, root, 3 ether + 1, 0, "");
        vm.expectRevert(RefundVault.InvalidTotal.selector);
        vault.propose(id, bytes32(0), 1, 0, "");
        vault.propose(id, root, 3 ether, 0, "");
        vm.expectRevert(RefundVault.AlreadyProposed.selector);
        vault.propose(id, root, 3 ether, 0, "");
        vm.stopPrank();
    }

    function test_claimAfterReview() public {
        uint256[3] memory amounts = [uint256(1.5 ether), 1 ether, 0.5 ether];
        (bytes32 root, bytes32[3] memory leaves, bytes32 h01, bytes32 h22) = _tree(amounts);
        vm.prank(publisher);
        vault.propose(id, root, 3 ether, keccak256("m"), "uri");
        bytes32[] memory proofA = new bytes32[](2);
        proofA[0] = leaves[1];
        proofA[1] = h22;
        vm.expectRevert(RefundVault.NotActive.selector);
        vault.claim(id, alice, amounts[0], proofA);
        vm.warp(block.timestamp + 2 days);
        assertTrue(vault.isActive(id));

        uint256 before = weth.balanceOf(alice);
        vm.prank(funder);
        vault.claim(id, alice, amounts[0], proofA);
        assertEq(weth.balanceOf(alice), before + 1.5 ether, "paid to the account, not the caller");
        vm.expectRevert(RefundVault.AlreadyClaimed.selector);
        vault.claim(id, alice, amounts[0], proofA);

        bytes32[] memory proofC = new bytes32[](2);
        proofC[0] = leaves[2];
        proofC[1] = h01;
        vm.expectRevert(RefundVault.InvalidProof.selector);
        vault.claim(id, carol, 0.6 ether, proofC);

        RefundVault.Claim[] memory batch = new RefundVault.Claim[](2);
        bytes32[] memory proofB = new bytes32[](2);
        proofB[0] = leaves[0];
        proofB[1] = h22;
        batch[0] = RefundVault.Claim(id, bob, amounts[1], proofB);
        batch[1] = RefundVault.Claim(id, carol, amounts[2], proofC);
        vault.claimMany(batch);
        assertEq(weth.balanceOf(carol), 0.5 ether);
        assertEq(vault.getPool(id).claimed, 3 ether);
        assertEq(vault.reserved(address(weth)), 0);
        assertEq(weth.balanceOf(address(vault)), 0);
    }

    function test_vetoDuringReviewOnly() public {
        (bytes32 root,,,) = _tree([uint256(1 ether), 1 ether, 1 ether]);
        vm.prank(publisher);
        vault.propose(id, root, 3 ether, 0, "");
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.veto(id, "no");
        vm.prank(owner);
        vault.veto(id, "wrong exclusions");
        assertEq(vault.getPool(id).root, bytes32(0));
        vm.prank(publisher);
        vault.propose(id, root, 3 ether, 0, "");
        vm.warp(block.timestamp + 2 days);
        vm.prank(owner);
        vm.expectRevert(RefundVault.ReviewOver.selector);
        vault.veto(id, "too late");
    }

    function test_budgetCannotBeExceeded() public {
        // A root whose leaves sum past its total can only pay out up to the total.
        uint256[3] memory amounts = [uint256(2 ether), 2 ether, 0.5 ether];
        (bytes32 root, bytes32[3] memory leaves,, bytes32 h22) = _tree(amounts);
        vm.prank(publisher);
        vault.propose(id, root, 3 ether, 0, "");
        vm.warp(block.timestamp + 2 days);
        bytes32[] memory proofA = new bytes32[](2);
        proofA[0] = leaves[1];
        proofA[1] = h22;
        vault.claim(id, alice, 2 ether, proofA);
        bytes32[] memory proofB = new bytes32[](2);
        proofB[0] = leaves[0];
        proofB[1] = h22;
        vm.expectRevert(RefundVault.OverBudget.selector);
        vault.claim(id, bob, 2 ether, proofB);
    }

    function test_publisherIsPinnedPerPool() public {
        address fresh = makeAddr("fresh");
        vm.prank(owner);
        vault.setPublisher(fresh);
        (bytes32 root,,,) = _tree([uint256(1 ether), 1 ether, 1 ether]);
        vm.prank(fresh);
        vm.expectRevert(RefundVault.NotPublisher.selector);
        vault.propose(id, root, 3 ether, 0, "");
        vm.prank(publisher);
        vault.propose(id, root, 3 ether, 0, "");
    }

    function test_reassignOnlyAQuietPool() public {
        address fresh = makeAddr("fresh");
        vm.prank(owner);
        vm.expectRevert(RefundVault.TooEarly.selector);
        vault.reassign(id, fresh);
        vm.warp(block.timestamp + 14 days);
        vm.prank(owner);
        vm.expectRevert(RefundVault.OwnerCannotPublish.selector);
        vault.reassign(id, owner);
        (bytes32 root,,,) = _tree([uint256(1 ether), 1 ether, 1 ether]);
        vm.prank(publisher);
        vault.propose(id, root, 3 ether, 0, "");
        vm.prank(owner);
        vm.expectRevert(RefundVault.UnderReview.selector);
        vault.reassign(id, fresh);
        vm.warp(block.timestamp + 2 days);
        vm.prank(owner);
        vm.expectRevert(RefundVault.ActiveRoot.selector);
        vault.reassign(id, fresh);
        assertEq(vault.getPool(id).publisher, publisher);
    }

    function test_reassignAPoolNeverProposedOn() public {
        address fresh = makeAddr("fresh");
        uint256 fundedAt = vault.getPool(id).fundedAt;
        vm.warp(fundedAt + 14 days - 1);
        vm.prank(owner);
        vm.expectRevert(RefundVault.TooEarly.selector);
        vault.reassign(id, fresh);
        vm.warp(fundedAt + 14 days);
        vm.prank(owner);
        vault.reassign(id, fresh);
        assertEq(vault.getPool(id).publisher, fresh);
        (bytes32 root,,,) = _tree([uint256(1 ether), 1 ether, 1 ether]);
        vm.prank(publisher);
        vm.expectRevert(RefundVault.NotPublisher.selector);
        vault.propose(id, root, 3 ether, 0, "");
        vm.prank(fresh);
        vault.propose(id, root, 3 ether, 0, "");
    }

    function test_reassignAPublisherSilentSinceItsLastProposal() public {
        address fresh = makeAddr("fresh");
        uint256 fundedAt = vault.getPool(id).fundedAt;
        (bytes32 root,,,) = _tree([uint256(1 ether), 1 ether, 1 ether]);
        vm.warp(fundedAt + 3 days);
        vm.prank(publisher);
        vault.propose(id, root, 3 ether, 0, "");
        uint256 proposedAt = block.timestamp;
        vm.warp(block.timestamp + 1 days);
        vm.prank(owner);
        vault.veto(id, "wrong exclusions");
        assertEq(vault.getPool(id).proposedAt, proposedAt, "a veto keeps the time of the proposal");

        // Two weeks after funding is not enough: the publisher was heard from since.
        vm.warp(fundedAt + 14 days);
        vm.prank(owner);
        vm.expectRevert(RefundVault.TooEarly.selector);
        vault.reassign(id, fresh);
        vm.warp(proposedAt + 14 days - 1);
        vm.prank(owner);
        vm.expectRevert(RefundVault.TooEarly.selector);
        vault.reassign(id, fresh);
        vm.warp(proposedAt + 14 days);
        vm.prank(owner);
        vault.reassign(id, fresh);
        assertEq(vault.getPool(id).publisher, fresh);
    }

    /// Vetoes alone never move a pool: the owner cannot strike every root for two weeks and then
    /// hand the pool to an address of its own.
    function test_aPublisherThatKeepsProposingKeepsThePool() public {
        address puppet = makeAddr("puppet");
        bytes32 a = vault.leafHash(id, alice, 1.8 ether);
        bytes32 b = vault.leafHash(id, bob, 1.2 ether);
        bytes32 honest = _hashPair(a, b);
        uint256 fundedAt = block.timestamp;
        // The publisher proposes every day; the owner vetoes each root inside its review.
        while (block.timestamp < fundedAt + 14 days) {
            vm.prank(publisher);
            vault.propose(id, honest, 3 ether, keccak256("m"), "u");
            vm.warp(block.timestamp + 1 days);
            vm.prank(owner);
            vault.veto(id, "recomputing");
        }
        vm.prank(publisher);
        vault.propose(id, honest, 3 ether, keccak256("m"), "u");
        vm.prank(owner);
        vm.expectRevert(RefundVault.UnderReview.selector);
        vault.reassign(id, puppet);
        vm.prank(owner);
        vault.veto(id, "recomputing");
        vm.prank(owner);
        vm.expectRevert(RefundVault.TooEarly.selector);
        vault.reassign(id, puppet);
        bytes32 rogue = vault.leafHash(id, puppet, 3 ether);
        vm.prank(puppet);
        vm.expectRevert(RefundVault.NotPublisher.selector);
        vault.propose(id, rogue, 3 ether, bytes32(0), "");

        // The next root is left alone, becomes final, and pays the holders.
        vm.prank(publisher);
        vault.propose(id, honest, 3 ether, keccak256("m"), "u");
        vm.warp(block.timestamp + 2 days);
        bytes32[] memory proof = new bytes32[](1);
        proof[0] = b;
        uint256 before = weth.balanceOf(alice);
        vault.claim(id, alice, 1.8 ether, proof);
        proof[0] = a;
        vault.claim(id, bob, 1.2 ether, proof);
        assertEq(weth.balanceOf(alice), before + 1.8 ether);
        assertEq(weth.balanceOf(puppet), 0);
        vm.prank(owner);
        vm.expectRevert(RefundVault.ActiveRoot.selector);
        vault.reassign(id, puppet);
    }

    function test_ownershipCannotBeRenounced() public {
        vm.prank(owner);
        vm.expectRevert(RefundVault.CannotRenounce.selector);
        vault.renounceOwnership();
        assertEq(vault.owner(), owner);
    }

    function test_setPublisher() public {
        vm.prank(owner);
        vault.setPublisher(alice);
        assertEq(vault.publisher(), alice);
        vm.prank(owner);
        vm.expectRevert(RefundVault.ZeroAddress.selector);
        vault.setPublisher(address(0));
    }
}
