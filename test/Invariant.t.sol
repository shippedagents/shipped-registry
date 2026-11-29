// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { Test } from "forge-std/Test.sol";
import { ShippedBase } from "./Base.t.sol";
import { ShippedDeeds } from "../src/ShippedDeeds.sol";
import { RefundVault } from "../src/RefundVault.sol";
import { MockWETH } from "./mocks/MockWETH.sol";
import { Deed, Status, Terms, ProjectKind } from "../src/interfaces/IShipped.sol";

/// Drives the registry through random opens, fundings, rulings, appeals and withdrawals.
contract Handler is Test {
    ShippedDeeds internal registry;
    MockWETH internal weth;
    address internal coin;
    address[4] internal actors;
    address internal verifier;
    address internal panel;
    uint256[] public ids;

    constructor(
        ShippedDeeds registry_,
        MockWETH weth_,
        address coin_,
        address verifier_,
        address panel_
    ) {
        registry = registry_;
        weth = weth_;
        coin = coin_;
        verifier = verifier_;
        panel = panel_;
        for (uint256 i; i < 4; ++i) {
            actors[i] = makeAddr(string.concat("actor", vm.toString(i)));
            weth.mint(actors[i], 10_000 ether);
            vm.prank(actors[i]);
            weth.approve(address(registry), type(uint256).max);
        }
        weth.mint(panel, 10_000 ether);
        vm.prank(panel);
        weth.approve(address(registry), type(uint256).max);
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % 4];
    }

    function _id(uint256 seed) internal view returns (uint256) {
        return ids.length == 0 ? 0 : ids[seed % ids.length];
    }

    function open(uint256 seed, uint96 deposit, bool withPanel, bool allowPartial) external {
        Terms memory t;
        t.title = "Invariant deed";
        t.milestone = "Something ships";
        t.project = coin;
        t.projectKind = ProjectKind.Token;
        t.asset = address(weth);
        t.deadline = uint64(block.timestamp + 1 days);
        t.verifier = verifier;
        t.verifierGrace = 1 days;
        t.allowPartial = allowPartial;
        t.verifierFee = uint128(seed % 3 == 0 ? 0.01 ether : 0);
        if (withPanel) {
            t.appealPanel = panel;
            t.appealWindow = 1 days;
            t.panelWindow = 1 days;
            t.appealBond = 0.05 ether;
        }
        t.refundExcluded = new address[](0);
        vm.prank(_actor(seed));
        ids.push(registry.create(t, bound(deposit, 0, 50 ether)));
    }

    function fund(uint256 seed, uint96 amount) external {
        uint256 id = _id(seed);
        if (id == 0) return;
        (, Status status,,) = registry.core(id);
        if (status != Status.Open) return;
        vm.prank(_actor(seed >> 8));
        registry.fund(id, bound(amount, 1, 10 ether));
    }

    function rule(uint256 seed, uint16 bps) external {
        uint256 id = _id(seed);
        if (id == 0) return;
        Deed memory d = registry.getDeed(id);
        if (d.status != Status.Open) return;
        vm.warp(uint256(d.terms.deadline) + 1);
        bps = uint16(bound(bps, 0, 10_000));
        if (!d.terms.allowPartial) bps = bps > 5_000 ? 10_000 : 0;
        vm.prank(verifier);
        registry.rule(id, bps, "");
    }

    function concede(uint256 seed) external {
        uint256 id = _id(seed);
        if (id == 0) return;
        Deed memory d = registry.getDeed(id);
        if (d.status != Status.Open) return;
        vm.prank(d.creator);
        registry.concede(id, "");
    }

    function appealAndDecide(uint256 seed, bool overturn) external {
        uint256 id = _id(seed);
        if (id == 0) return;
        Deed memory d = registry.getDeed(id);
        if (d.status != Status.Ruled) return;
        if (block.timestamp > uint256(d.ruledAt) + d.terms.appealWindow) return;
        vm.prank(_actor(seed >> 16));
        registry.appeal(id, "");
        vm.prank(panel);
        registry.decideAppeal(
            id, overturn, overturn ? (d.remainderBps == 10_000 ? 0 : 10_000) : 0, ""
        );
    }

    function settleLater(uint256 seed) external {
        uint256 id = _id(seed);
        if (id == 0) return;
        Deed memory d = registry.getDeed(id);
        if (d.status == Status.Open) {
            vm.warp(uint256(d.terms.deadline) + d.terms.verifierGrace + 1);
            registry.settleDefault(id);
        } else if (d.status == Status.Ruled) {
            vm.warp(uint256(d.ruledAt) + d.terms.appealWindow + 1);
            registry.finalize(id);
        }
    }

    function withdraw(uint256 seed) external {
        address who = seed % 5 == 4 ? panel : _actor(seed);
        if (registry.owed(who, address(weth)) == 0) return;
        registry.withdrawFor(who, address(weth));
    }

    function count() external view returns (uint256) {
        return ids.length;
    }
}

contract InvariantTest is ShippedBase {
    Handler internal handler;

    function setUp() public override {
        super.setUp();
        handler = new Handler(registry, weth, address(coin), verifier, panel);
        targetContract(address(handler));
    }

    /// The registry holds exactly what it owes: open escrow, bonds and withdrawable balances.
    function invariant_holdsExactlyWhatItOwes() public view {
        assertEq(weth.balanceOf(address(registry)), registry.liabilities(address(weth)));
    }

    /// The vault holds at least what its pools were funded with and not yet claimed.
    function invariant_vaultCoversItsPools() public view {
        assertGe(weth.balanceOf(address(vault)), vault.reserved(address(weth)));
    }

    /// Every settled deed has exactly one record and no live tokens.
    function invariant_settledDeedsHaveRecords() public view {
        uint256 n = registry.deedCount();
        uint256 settled;
        for (uint256 id = 1; id <= n; ++id) {
            Deed memory d = registry.getDeed(id);
            if (d.status == Status.Settled) {
                ++settled;
                assertEq(records.ownerOf(id), d.creator);
            }
        }
        assertEq(settled, registry.settledCount());
    }
}
