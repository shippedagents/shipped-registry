// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ShippedBase } from "../Base.t.sol";
import {
    LedgerTreasury,
    ILedgerCollection,
    ILedgerRegistry
} from "../../src/ledger/LedgerTreasury.sol";
import { Deed, Ruling, Status, Terms } from "../../src/interfaces/IShipped.sol";

/// A Ledger stand-in: pieces numbered 1.. in mint order, a fixed supply, an optional end.
contract MockLedger is ILedgerCollection {
    uint256 public immutable MAX_SUPPLY;
    uint64 public immutable END_TIME;
    uint256 public totalSupply;
    mapping(uint256 => address) internal _owners;

    constructor(uint256 maxSupply, uint64 endTime) {
        MAX_SUPPLY = maxSupply;
        END_TIME = endTime;
    }

    function mint(address to, uint256 qty) external {
        require(totalSupply + qty <= MAX_SUPPLY, "supply");
        for (uint256 i; i < qty; ++i) {
            _owners[++totalSupply] = to;
        }
    }

    function transfer(uint256 id, address to) external {
        require(_owners[id] != address(0), "none");
        _owners[id] = to;
    }

    function ownerOf(uint256 id) external view returns (address owner) {
        owner = _owners[id];
        require(owner != address(0), "none");
    }
}

contract LedgerTreasuryTest is ShippedBase {
    MockLedger internal ledger;
    LedgerTreasury internal lt;
    address internal house = makeAddr("house");
    address internal unclaimed = makeAddr("unclaimed");
    address internal minter = makeAddr("minter");

    function setUp() public override {
        super.setUp();
        ledger = new MockLedger(5, 0);
        lt = _treasury(ledger, 5_000);
    }

    function _treasury(MockLedger l, uint16 share) internal returns (LedgerTreasury) {
        return new LedgerTreasury(
            ILedgerRegistry(address(registry)),
            ILedgerCollection(address(l)),
            share,
            house,
            unclaimed,
            1
        );
    }

    /// Name the treasury and activate it in one go, as the owner's batch does on mainnet.
    function _switchTo(LedgerTreasury t) internal {
        vm.prank(owner);
        registry.setTreasury(address(t));
        t.activate();
    }

    function _accepted(uint256 deposit, uint256 verifierFee) internal returns (uint256 id) {
        Terms memory t = _terms();
        t.verifierFee = uint128(verifierFee);
        id = _create(t, deposit);
        vm.warp(block.timestamp + 1 days);
        vm.prank(verifier);
        registry.rule(id, 10_000, "shipped");
    }

    function test_activate_onlyOnceTheRegistryNamesIt() public {
        vm.expectRevert(LedgerTreasury.NotTreasury.selector);
        lt.activate();
        _switchTo(lt);
        assertEq(lt.activatedAt(), block.timestamp);
        vm.expectRevert(LedgerTreasury.AlreadyActive.selector);
        lt.activate();
    }

    function test_retire_onlyOnceTheRegistryNamesAnother() public {
        vm.expectRevert(LedgerTreasury.NotActive.selector);
        lt.retire();
        _switchTo(lt);
        vm.expectRevert(LedgerTreasury.StillTreasury.selector);
        lt.retire();
        vm.prank(owner);
        registry.setTreasury(treasury);
        lt.retire();
        assertEq(lt.retiredAt(), block.timestamp);
        vm.expectRevert(LedgerTreasury.AlreadyRetired.selector);
        lt.retire();
    }

    function test_constructor_refusesZeroesAndAShareOverAll() public {
        vm.expectRevert(LedgerTreasury.ShareTooHigh.selector);
        _treasury(ledger, 10_001);
        vm.expectRevert(LedgerTreasury.ZeroAddress.selector);
        new LedgerTreasury(
            ILedgerRegistry(address(registry)),
            ILedgerCollection(address(0)),
            5_000,
            house,
            unclaimed,
            1
        );
        vm.expectRevert(LedgerTreasury.ZeroAddress.selector);
        new LedgerTreasury(
            ILedgerRegistry(address(registry)),
            ILedgerCollection(address(ledger)),
            5_000,
            address(0),
            unclaimed,
            1
        );
        vm.expectRevert(LedgerTreasury.ZeroAddress.selector);
        new LedgerTreasury(
            ILedgerRegistry(address(registry)),
            ILedgerCollection(address(ledger)),
            5_000,
            house,
            address(0),
            1
        );
        assertEq(lt.MAX_VERIFIER_SHARE_BPS(), registry.MAX_VERIFIER_SHARE_BPS());
    }

    function test_pay_delivered_halfToThePageHalfToTheHouse() public {
        _switchTo(lt);
        vm.warp(block.timestamp + 1);
        ledger.mint(alice, 1);
        uint256 id = _accepted(2 ether, 0.05 ether);
        // 2 ETH less the verifier's 0.05 is 1.95; the registry's 1% is 0.0195, credited here.
        assertEq(registry.owed(address(lt), address(weth)), 0.0195 ether);
        (address asset, uint256 fee) = lt.feeOf(id);
        assertEq(asset, address(weth));
        assertEq(fee, 0.0195 ether);
        assertTrue(lt.canPay(id));

        uint256 aliceBefore = weth.balanceOf(alice);
        vm.expectEmit(address(lt));
        emit LedgerTreasury.Paid(id, alice, address(weth), 0.00975 ether, 0.00975 ether);
        lt.pay(id);
        assertEq(weth.balanceOf(alice) - aliceBefore, 0.00975 ether);
        assertEq(weth.balanceOf(house), 0.00975 ether);
        assertEq(weth.balanceOf(address(lt)), 0, "nothing left behind");
        assertEq(registry.owed(address(lt), address(weth)), 0);
        assertTrue(lt.paid(id));
        assertFalse(lt.canPay(id));
        vm.expectRevert(LedgerTreasury.AlreadyPaid.selector);
        lt.pay(id);
    }

    function test_pay_toWhoeverHoldsThePageNow() public {
        _switchTo(lt);
        vm.warp(block.timestamp + 1);
        ledger.mint(alice, 1);
        uint256 id = _accepted(1 ether, 0);
        ledger.transfer(id, bob);
        lt.pay(id);
        assertEq(weth.balanceOf(bob) - 1_000 ether, 0.005 ether);
    }

    function test_pay_aCreatorHoldingTheirOwnPageGetsTheShareBack() public {
        _switchTo(lt);
        vm.warp(block.timestamp + 1);
        ledger.mint(creator, 1);
        uint256 before = weth.balanceOf(creator);
        uint256 id = _accepted(1 ether, 0);
        lt.pay(id);
        // The deposit left the wallet; the page share came back.
        assertEq(weth.balanceOf(creator) + 1 ether - before, 0.005 ether, "half the 1% back");
    }

    function test_pay_rejected_paysNothingAndClosesTheBond() public {
        _switchTo(lt);
        vm.warp(block.timestamp + 1);
        ledger.mint(alice, 1);
        uint256 id = _create(_terms(), 1 ether);
        vm.warp(block.timestamp + 15 days);
        vm.prank(verifier);
        registry.rule(id, 0, "not live");
        (, uint256 fee) = lt.feeOf(id);
        assertEq(fee, 0);
        vm.expectEmit(address(lt));
        emit LedgerTreasury.Paid(id, alice, address(weth), 0, 0);
        lt.pay(id);
        assertTrue(lt.paid(id));
    }

    function test_pay_partial() public {
        _switchTo(lt);
        vm.warp(block.timestamp + 1);
        ledger.mint(alice, 1);
        Terms memory t = _terms();
        t.allowPartial = true;
        uint256 id = _create(t, 1 ether);
        vm.warp(block.timestamp + 15 days);
        vm.prank(verifier);
        registry.rule(id, 6_000, "most of it");
        assertEq(registry.owed(address(lt), address(weth)), 0.006 ether);
        lt.pay(id);
        assertEq(weth.balanceOf(house), 0.003 ether);
    }

    function test_pay_overturnedOnAppeal_noVerifierFeeInTheFee() public {
        _switchTo(lt);
        vm.warp(block.timestamp + 1);
        ledger.mint(alice, 1);
        Terms memory t = _withPanel(_terms());
        t.verifierFee = 0.1 ether;
        uint256 id = _create(t, 1 ether);
        vm.warp(block.timestamp + 15 days);
        vm.prank(verifier);
        registry.rule(id, 0, "missed");
        vm.prank(creator);
        registry.appeal(id, "it shipped on time");
        vm.prank(panel);
        registry.decideAppeal(id, true, 10_000, "it shipped");
        Deed memory d = _deed(id);
        assertTrue(d.overturned);
        assertEq(uint8(d.status), uint8(Status.Settled));
        (, uint256 fee) = lt.feeOf(id);
        assertEq(fee, registry.owed(address(lt), address(weth)), "the registry's own figure");
        assertEq(fee, 0.01 ether);
        lt.pay(id);
        assertEq(weth.balanceOf(house), 0.005 ether);
    }

    function test_pay_defaultWithACreatorShare() public {
        _switchTo(lt);
        vm.warp(block.timestamp + 1);
        ledger.mint(alice, 1);
        Terms memory t = _terms();
        t.defaultRemainderBps = 2_500;
        uint256 id = _create(t, 1 ether);
        vm.warp(t.deadline + t.verifierGrace + 1);
        registry.settleDefault(id);
        assertEq(uint8(_deed(id).ruling), uint8(Ruling.Default));
        (, uint256 fee) = lt.feeOf(id);
        assertEq(fee, registry.owed(address(lt), address(weth)));
        assertEq(fee, 0.0025 ether);
        lt.pay(id);
    }

    function test_pay_conceded_paysNothing() public {
        _switchTo(lt);
        vm.warp(block.timestamp + 1);
        ledger.mint(alice, 1);
        uint256 id = _create(_terms(), 1 ether);
        vm.prank(creator);
        registry.concede(id, "");
        (, uint256 fee) = lt.feeOf(id);
        assertEq(fee, 0);
        lt.pay(id);
        assertEq(weth.balanceOf(house), 0);
    }

    function test_pay_inAnotherAsset() public {
        _switchTo(lt);
        vm.warp(block.timestamp + 1);
        ledger.mint(alice, 1);
        Terms memory t = _terms();
        t.asset = address(usd);
        uint256 id = _create(t, 1_000e6);
        vm.warp(block.timestamp + 1 days);
        vm.prank(verifier);
        registry.rule(id, 10_000, "shipped");
        uint256 before = usd.balanceOf(alice);
        lt.pay(id);
        assertEq(usd.balanceOf(alice) - before, 5e6);
        assertEq(usd.balanceOf(house), 5e6);
    }

    function test_pay_waitsForAPageStillToBeMinted() public {
        _switchTo(lt);
        vm.warp(block.timestamp + 1);
        uint256 id = _accepted(1 ether, 0);
        (address page, bool ready) = lt.pageOf(id);
        assertEq(page, address(0));
        assertFalse(ready);
        assertFalse(lt.canPay(id));
        vm.expectRevert(LedgerTreasury.PageNotMinted.selector);
        lt.pay(id);
        vm.prank(minter);
        ledger.mint(minter, 1);
        lt.pay(id);
        assertEq(
            weth.balanceOf(minter), 0.005 ether, "the page's minter is paid what it waited for"
        );
    }

    function test_pay_pastTheSupplyGoesUnclaimed() public {
        _switchTo(lt);
        vm.warp(block.timestamp + 1);
        ledger.mint(alice, 5);
        for (uint256 i; i < 5; ++i) {
            _accepted(1 ether, 0);
        }
        uint256 sixth = _accepted(1 ether, 0);
        assertEq(sixth, 6);
        (address page, bool ready) = lt.pageOf(sixth);
        assertEq(page, unclaimed);
        assertTrue(ready);
        lt.pay(sixth);
        assertEq(weth.balanceOf(unclaimed), 0.005 ether);
        assertEq(weth.balanceOf(house), 0.005 ether);
        (page, ready) = lt.pageOf(0);
        assertEq(page, unclaimed);
    }

    function test_pagesCountFromTheFirstBond() public {
        LedgerTreasury t = new LedgerTreasury(
            ILedgerRegistry(address(registry)),
            ILedgerCollection(address(ledger)),
            5_000,
            house,
            unclaimed,
            2
        );
        _switchTo(t);
        vm.warp(block.timestamp + 1);
        ledger.mint(alice, 5);
        uint256 test = _accepted(1 ether, 0);
        uint256 first = _accepted(1 ether, 0);
        (address page, bool ready) = t.pageOf(test);
        assertEq(page, unclaimed, "a test bond has no page");
        assertTrue(ready);
        (page,) = t.pageOf(first);
        assertEq(page, alice, "the first bond is piece 1");
        address buyer = makeAddr("buyer");
        ledger.transfer(1, buyer);
        t.pay(first);
        assertEq(weth.balanceOf(buyer), 0.005 ether, "whoever holds piece 1 is paid");
        t.pay(test);
        assertEq(weth.balanceOf(unclaimed), 0.005 ether);
        (page,) = t.pageOf(6);
        assertEq(page, alice, "bond 6 is piece 5, the last");
        (page,) = t.pageOf(7);
        assertEq(page, unclaimed, "bond 7 is past the supply");
    }

    function test_constructor_refusesAFirstBondOfZero() public {
        vm.expectRevert(LedgerTreasury.FirstBondZero.selector);
        new LedgerTreasury(
            ILedgerRegistry(address(registry)),
            ILedgerCollection(address(ledger)),
            5_000,
            house,
            unclaimed,
            0
        );
    }

    function test_pay_unmintedOnceMintingClosedGoesUnclaimed() public {
        MockLedger closing = new MockLedger(5, uint64(block.timestamp + 10 days));
        LedgerTreasury t = _treasury(closing, 5_000);
        _switchTo(t);
        vm.warp(block.timestamp + 1);
        uint256 id = _accepted(1 ether, 0);
        vm.expectRevert(LedgerTreasury.PageNotMinted.selector);
        t.pay(id);
        vm.warp(closing.END_TIME() + 1);
        t.pay(id);
        assertEq(weth.balanceOf(unclaimed), 0.005 ether);
    }

    function test_pay_refusesABondSettledBeforeActivation() public {
        ledger.mint(alice, 1);
        uint256 id = _accepted(1 ether, 0);
        assertEq(registry.owed(treasury, address(weth)), 0.01 ether, "the old treasury took it");
        vm.warp(block.timestamp + 1);
        _switchTo(lt);
        vm.expectRevert(LedgerTreasury.NotThisTreasury.selector);
        lt.pay(id);
        assertFalse(lt.canPay(id));
    }

    function test_pay_refusesABondSettledInTheSecondOfActivation() public {
        ledger.mint(alice, 1);
        Terms memory t = _terms();
        uint256 id = _create(t, 1 ether);
        vm.warp(block.timestamp + 1 days);
        _switchTo(lt);
        vm.prank(verifier);
        registry.rule(id, 10_000, "shipped");
        vm.expectRevert(LedgerTreasury.NotThisTreasury.selector);
        lt.pay(id);
    }

    function test_pay_afterRetirement_onlyBondsSettledBeforeIt() public {
        _switchTo(lt);
        vm.warp(block.timestamp + 1);
        ledger.mint(alice, 2);
        uint256 before = _accepted(1 ether, 0);
        Terms memory t = _terms();
        uint256 later = _create(t, 1 ether);
        vm.warp(block.timestamp + 1);
        vm.prank(owner);
        registry.setTreasury(treasury);
        lt.retire();
        vm.warp(block.timestamp + 1 days);
        vm.prank(verifier);
        registry.rule(later, 10_000, "shipped");
        lt.pay(before);
        assertEq(weth.balanceOf(alice) - 1_000 ether, 0.005 ether);
        vm.expectRevert(LedgerTreasury.NotThisTreasury.selector);
        lt.pay(later);
    }

    function test_pay_refusedWhileAnotherTreasuryIsNamedWithoutRetiring() public {
        _switchTo(lt);
        vm.warp(block.timestamp + 1);
        ledger.mint(alice, 1);
        uint256 id = _accepted(1 ether, 0);
        vm.warp(block.timestamp + 1);
        vm.prank(owner);
        registry.setTreasury(treasury);
        assertFalse(lt.canPay(id));
        vm.expectRevert(LedgerTreasury.NotTreasury.selector);
        lt.pay(id);
        lt.retire();
        lt.pay(id);
    }

    function test_pay_refusesAnOpenBond() public {
        _switchTo(lt);
        uint256 id = _create(_terms(), 1 ether);
        vm.expectRevert(LedgerTreasury.NotSettled.selector);
        lt.pay(id);
        vm.expectRevert(LedgerTreasury.NotSettled.selector);
        lt.feeOf(id);
    }

    function test_pay_refusedBeforeActivation() public {
        vm.expectRevert(LedgerTreasury.NotActive.selector);
        lt.pay(1);
    }

    /// Whatever the deposit, the verifier's fee, the ruling and the split, the fee the treasury
    /// recomputes is exactly what the registry credited it, and paying it moves exactly that.
    function testFuzz_feeIsWhatTheRegistryCredited(
        uint96 deposit,
        uint96 verifierFee,
        uint16 remainderBps,
        uint8 path,
        uint16 share
    ) public {
        deposit = uint96(bound(deposit, 1, 500 ether));
        verifierFee = uint96(bound(verifierFee, 0, deposit));
        remainderBps = uint16(bound(remainderBps, 0, 10_000));
        share = uint16(bound(share, 0, 10_000));
        path = uint8(bound(path, 0, 3));
        LedgerTreasury t = _treasury(ledger, share);
        _switchTo(t);
        vm.warp(block.timestamp + 1);
        ledger.mint(alice, 1);

        Terms memory terms = _terms();
        terms.verifierFee = verifierFee;
        terms.allowPartial = true;
        if (path == 2) terms = _withPanel(terms);
        if (path == 3) terms.defaultRemainderBps = remainderBps;
        uint256 id = _create(terms, deposit);
        vm.warp(terms.deadline + 1);
        if (path == 0 || path == 1) {
            vm.prank(verifier);
            registry.rule(id, path == 0 ? 10_000 : remainderBps, "ruled");
        } else if (path == 2) {
            vm.prank(verifier);
            registry.rule(id, 0, "missed");
            vm.prank(creator);
            registry.appeal(id, "shipped");
            vm.prank(panel);
            registry.decideAppeal(id, true, remainderBps, "overturned");
        } else {
            vm.warp(uint256(terms.deadline) + terms.verifierGrace + 1);
            registry.settleDefault(id);
        }
        assertEq(uint8(_deed(id).status), uint8(Status.Settled));

        uint256 credited = registry.owed(address(t), address(weth));
        (, uint256 fee) = t.feeOf(id);
        assertEq(fee, credited, "recomputed fee equals the registry's credit");

        uint256 aliceBefore = weth.balanceOf(alice);
        uint256 houseBefore = weth.balanceOf(house);
        t.pay(id);
        uint256 toPage = weth.balanceOf(alice) - aliceBefore;
        uint256 toHouse = weth.balanceOf(house) - houseBefore;
        assertEq(toPage + toHouse, fee, "all of the fee, no more");
        assertEq(toPage, fee * share / 10_000);
        assertEq(weth.balanceOf(address(t)), 0);
    }

    /// Many bonds settled in any order: the treasury never pays more than it was credited.
    function testFuzz_manyBondsNeverOverpay(uint8 count, uint256 seed) public {
        count = uint8(bound(count, 1, 12));
        _switchTo(lt);
        vm.warp(block.timestamp + 1);
        ledger.mint(alice, 5);
        uint256[] memory ids = new uint256[](count);
        uint256 credited;
        for (uint256 i; i < count; ++i) {
            uint256 amount = bound(uint256(keccak256(abi.encode(seed, i))), 1e9, 50 ether);
            uint16 bps = uint16(bound(uint256(keccak256(abi.encode(seed, i, 1))), 0, 10_000));
            Terms memory t = _terms();
            t.allowPartial = true;
            t.deadline = uint64(block.timestamp + 1 days);
            ids[i] = _create(t, amount);
            vm.warp(block.timestamp + 1 days + 1);
            vm.prank(verifier);
            registry.rule(ids[i], bps, "ruled");
        }
        credited = registry.owed(address(lt), address(weth));
        uint256 out;
        for (uint256 i; i < count; ++i) {
            uint256 j = count - 1 - i;
            (address page, bool ready) = lt.pageOf(ids[j]);
            page;
            if (!ready) continue;
            uint256 a = weth.balanceOf(alice) + weth.balanceOf(house) + weth.balanceOf(unclaimed);
            lt.pay(ids[j]);
            out += weth.balanceOf(alice) + weth.balanceOf(house) + weth.balanceOf(unclaimed) - a;
        }
        assertLe(out, credited, "never more than credited");
        assertEq(
            out + weth.balanceOf(address(lt)) + registry.owed(address(lt), address(weth)), credited
        );
    }
}
