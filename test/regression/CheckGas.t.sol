// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ShippedBase } from "../Base.t.sol";
import { ShippedDeeds } from "../../src/ShippedDeeds.sol";
import { StaticCallCheck } from "../../src/checks/StaticCallCheck.sol";
import { Deed, IMilestoneCheck, Ruling, Status, Terms } from "../../src/interfaces/IShipped.sol";

/// A target whose view is honest but not cheap, like a vault's `totalAssets()` walking its
/// strategies: about 300k gas, inside StaticCallCheck's 500k and the registry's 1M budget.
contract HeavyTarget {
    function score() external pure returns (uint256 acc) {
        for (uint256 i; i < 1_300; ++i) {
            acc = uint256(keccak256(abi.encode(acc, i)));
        }
        acc = acc % 1_000 + 2_000; // always at least 2,000
    }
}

/// An honest custom check that is expensive: it always holds, and costs close to the whole budget
/// the registry gives a check.
contract HeavyCheck is IMilestoneCheck {
    uint256 public immutable ROUNDS;

    constructor(uint256 rounds) {
        ROUNDS = rounds;
    }

    function isMet(uint256, bytes calldata) external view returns (bool) {
        uint256 acc;
        for (uint256 i; i < ROUNDS; ++i) {
            acc = uint256(keccak256(abi.encode(acc, i)));
        }
        return acc != 1;
    }
}

/// Regression tests. `_checkMet` treats any failure of the check call as
/// "not met", including an out-of-gas the caller causes by sending `confirmCheck` with a tight gas
/// limit (EIP-150 keeps 1/64 back, enough to write `checkMetAt = 0`). A mark set in the last day
/// before the deadline could not be set again, so the deed settled at its default split, here a
/// full refund, although the check held the whole time. A guard in the catch would not have been
/// enough: StaticCallCheck swallows its target's out-of-gas and returns false. `_checkMet` now
/// refuses to run unless the check can have its full budget (`InsufficientGas`).
contract CheckGasTest is ShippedBase {
    function test_metCheckCannotBeLapsedByStarvingItsGas() public {
        HeavyTarget heavy = new HeavyTarget();
        Terms memory t = _terms();
        t.verifier = address(0);
        t.verifierGrace = 0;
        t.check = address(staticCheck);
        t.checkData = abi.encode(
            address(heavy), abi.encodeWithSignature("score()"), StaticCallCheck.Op.Gte, 2_000
        );
        uint256 id = _create(t, 10 ether);

        // The milestone is met and marked at the deadline, the last moment a mark can be set.
        vm.warp(t.deadline);
        registry.markCheck(id);
        vm.warp(block.timestamp + 1 hours);
        assertTrue(registry.checkMet(id), "the check holds");

        // A holder who prefers the refund sends confirmCheck with a tight gas limit.
        for (uint256 g = 150_000; g <= 600_000; g += 10_000) {
            vm.prank(bob);
            (bool ok,) =
                address(registry).call{ gas: g }(abi.encodeCall(ShippedDeeds.confirmCheck, (id)));
            if (ok) break;
        }

        // The creator (or a keeper) then confirms with ample gas.
        vm.prank(creator);
        try registry.confirmCheck(id) { } catch { }

        Deed memory d = registry.getDeed(id);
        if (d.status == Status.Open) {
            assertTrue(registry.checkMet(id), "the check still holds");
            vm.expectRevert(ShippedDeeds.WindowClosed.selector);
            registry.markCheck(id);
            (,,, uint64 defaultAt,,) = registry.timeline(id);
            vm.warp(defaultAt + 1);
            registry.settleDefault(id);
        }
        assertEq(
            uint8(registry.getDeed(id).ruling),
            uint8(Ruling.CheckMet),
            "a met check was lapsed by a caller who starved it of gas"
        );
    }

    /// The guard used to run before the check's data was read from storage, so with 1,024 bytes
    /// of `checkData` (33 cold slots) the check got about 70k gas less than the guard measured.
    /// An honest check that needs more than what was left could be lapsed by a tight gas limit.
    function test_metCheckWithFullCheckDataCannotBeLapsedByStarvingItsGas() public {
        HeavyCheck heavy = new HeavyCheck(3_550);
        Terms memory t = _terms();
        t.verifier = address(0);
        t.verifierGrace = 0;
        t.check = address(heavy);
        t.checkData = new bytes(registry.MAX_CHECK_DATA());
        for (uint256 i; i < t.checkData.length; ++i) {
            t.checkData[i] = 0x11;
        }
        uint256 id = _create(t, 10 ether);
        uint256 before = gasleft();
        assertTrue(heavy.isMet(id, t.checkData));
        uint256 cost = before - gasleft();
        assertGt(cost, 940_000, "more than the check got before the fix");
        assertLt(cost, registry.CHECK_GAS(), "inside the budget the registry promises");

        vm.warp(block.timestamp + 1 days);
        registry.markCheck(id);
        vm.warp(block.timestamp + 1 hours);

        // A holder who prefers the refund sends confirmCheck with the least gas the guard lets
        // through.
        bool through;
        for (uint256 g = 1_000_000; g <= 2_000_000 && !through; g += 2_000) {
            vm.prank(bob);
            (through,) =
                address(registry).call{ gas: g }(abi.encodeCall(ShippedDeeds.confirmCheck, (id)));
        }
        assertTrue(through, "some gas limit gets past the guard");
        assertEq(
            uint8(registry.getDeed(id).ruling),
            uint8(Ruling.CheckMet),
            "the first call the guard let through lapsed a met check"
        );
    }
}
