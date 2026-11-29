// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { Test } from "forge-std/Test.sol";
import { ShippedDeeds } from "../src/ShippedDeeds.sol";
import { ShippedRecords } from "../src/ShippedRecords.sol";
import { RefundVault } from "../src/RefundVault.sol";
import { DeedFeeSplitFactory } from "../src/DeedFeeSplitFactory.sol";
import { StaticCallCheck } from "../src/checks/StaticCallCheck.sol";
import { DeedRenderer } from "../src/render/DeedRenderer.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";
import { MockERC721 } from "./mocks/MockERC721.sol";
import { MockWETH } from "./mocks/MockWETH.sol";
import {
    Deed,
    IRefundVault,
    IShippedDeeds,
    IShippedRecords,
    ProjectKind,
    Ruling,
    Status,
    Terms
} from "../src/interfaces/IShipped.sol";

abstract contract ShippedBase is Test {
    uint256 internal constant T0 = 1_800_000_000;
    uint16 internal constant FEE_BPS = 100;

    ShippedDeeds internal registry;
    ShippedRecords internal records;
    RefundVault internal vault;
    DeedRenderer internal renderer;
    DeedFeeSplitFactory internal splits;
    StaticCallCheck internal staticCheck;

    MockWETH internal weth;
    MockERC20 internal usd;
    MockERC20 internal coin;
    MockERC721 internal nft;

    address internal owner = makeAddr("owner");
    address internal treasury = makeAddr("treasury");
    address internal publisher = makeAddr("publisher");
    address internal creator = makeAddr("creator");
    address internal verifier = makeAddr("verifier");
    address internal backup = makeAddr("backup");
    address internal panel = makeAddr("panel");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal funder = makeAddr("funder");

    function setUp() public virtual {
        vm.warp(T0);
        weth = new MockWETH();
        usd = new MockERC20("Test Dollar", "USDG", 6);
        coin = new MockERC20("Project Coin", "COIN", 18);
        nft = new MockERC721("Project Collection", "PCOL");

        uint64 nonce = vm.getNonce(address(this));
        address predicted = vm.computeCreateAddress(address(this), nonce + 2);
        vault = new RefundVault(owner, predicted, publisher);
        records = new ShippedRecords(predicted);
        registry = new ShippedDeeds(
            owner,
            treasury,
            IRefundVault(address(vault)),
            IShippedRecords(address(records)),
            FEE_BPS
        );
        assertEq(address(registry), predicted, "registry address");
        renderer = new DeedRenderer(IShippedDeeds(address(registry)), 1);
        splits = new DeedFeeSplitFactory(IShippedDeeds(address(registry)), address(weth));
        staticCheck = new StaticCallCheck();

        vm.startPrank(owner);
        registry.setRenderer(address(renderer));
        registry.setAssetAllowed(address(weth), true);
        registry.setAssetAllowed(address(usd), true);
        vm.stopPrank();

        address[7] memory people = [creator, verifier, backup, panel, alice, bob, funder];
        for (uint256 i; i < people.length; ++i) {
            weth.mint(people[i], 1_000 ether);
            usd.mint(people[i], 1_000_000e6);
            vm.startPrank(people[i]);
            weth.approve(address(registry), type(uint256).max);
            usd.approve(address(registry), type(uint256).max);
            vm.stopPrank();
        }
        coin.mint(alice, 600 ether);
        coin.mint(bob, 400 ether);
    }

    function _terms() internal view returns (Terms memory t) {
        t.title = "Mainnet v2 live with limit orders";
        t.milestone =
        "Limit orders are live on mainnet at app.example.xyz and a public order has filled.";
        t.project = address(coin);
        t.projectKind = ProjectKind.Token;
        t.asset = address(weth);
        t.deadline = uint64(block.timestamp + 14 days);
        t.verifier = verifier;
        t.verifierGrace = 3 days;
        t.refundExcluded = new address[](0);
    }

    function _withBackup(Terms memory t) internal view returns (Terms memory) {
        t.backupVerifier = backup;
        t.backupGrace = 3 days;
        return t;
    }

    function _withPanel(Terms memory t) internal view returns (Terms memory) {
        t.appealPanel = panel;
        t.appealWindow = 2 days;
        t.panelWindow = 7 days;
        t.appealBond = 0.1 ether;
        return t;
    }

    function _create(Terms memory t, uint256 deposit) internal returns (uint256 id) {
        vm.prank(creator);
        id = registry.create(t, deposit);
    }

    function _deed(uint256 id) internal view returns (Deed memory) {
        return registry.getDeed(id);
    }

    function _hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }
}
