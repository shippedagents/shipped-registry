// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ShippedBase } from "../Base.t.sol";
import { ShippedDeeds } from "../../src/ShippedDeeds.sol";
import { StaticCallCheck } from "../../src/checks/StaticCallCheck.sol";
import { Ruling, Terms } from "../../src/interfaces/IShipped.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// A pool whose liquidity is whatever is deposited right now, so a floor on it can be met for one
/// transaction with borrowed money.
contract LiquidityPool {
    IERC20 public immutable token;
    uint256 public liquidity;
    mapping(address => uint256) public shares;

    constructor(IERC20 token_) {
        token = token_;
    }

    function add(uint256 amount) external {
        token.transferFrom(msg.sender, address(this), amount);
        shares[msg.sender] += amount;
        liquidity += amount;
    }

    function remove(uint256 amount) external {
        shares[msg.sender] -= amount;
        liquidity -= amount;
        token.transfer(msg.sender, amount);
    }
}

interface IFlashBorrower {
    function onFlash(IERC20 token, uint256 amount, bytes calldata data) external;
}

/// Lends for the length of one call, fee free, as a flash loan does.
contract FlashLender {
    function flash(IERC20 token, uint256 amount, bytes calldata data) external {
        uint256 before = token.balanceOf(address(this));
        token.transfer(msg.sender, amount);
        IFlashBorrower(msg.sender).onFlash(token, amount, data);
        require(token.balanceOf(address(this)) >= before, "not repaid");
    }
}

/// Meets the check with borrowed money for one call at a time.
contract FlashMarker is IFlashBorrower {
    ShippedDeeds internal immutable registry;
    LiquidityPool internal immutable pool;
    FlashLender internal immutable lender;

    constructor(ShippedDeeds registry_, LiquidityPool pool_, FlashLender lender_) {
        registry = registry_;
        pool = pool_;
        lender = lender_;
    }

    function run(uint256 id, uint256 amount, bool mark) external {
        lender.flash(pool.token(), amount, abi.encode(id, mark));
    }

    function onFlash(IERC20 token, uint256 amount, bytes calldata data) external {
        require(msg.sender == address(lender), "lender only");
        (uint256 id, bool mark) = abi.decode(data, (uint256, bool));
        token.approve(address(pool), amount);
        pool.add(amount);
        if (mark) registry.markCheck(id);
        else registry.confirmCheck(id);
        pool.remove(amount);
        token.transfer(address(lender), amount);
    }
}

/// Code that exists only inside the transaction that made it (EIP-6780, from Cancun).
contract Ephemeral {
    function vanish() external {
        selfdestruct(payable(msg.sender));
    }
}

contract Create2Marker {
    bytes32 internal constant SALT = keccak256("milestone contract");

    function predicted() public view returns (address) {
        bytes32 h = keccak256(
            abi.encodePacked(
                bytes1(0xff), address(this), SALT, keccak256(type(Ephemeral).creationCode)
            )
        );
        return address(uint160(uint256(h)));
    }

    function run(ShippedDeeds registry, uint256 id, bool mark) external {
        Ephemeral e = new Ephemeral{ salt: SALT }();
        if (mark) registry.markCheck(id);
        else registry.confirmCheck(id);
        e.vanish();
    }
}

/// Regression tests. CHECK_HOLD is meant to stop a check "met for one block
/// with borrowed money", but the check used to be sampled only inside `markCheck` and
/// `confirmCheck`, both sent by the attacker. A check met for one transaction at the mark and
/// again at the confirm an hour later accepted the deed, and nothing in between could void the
/// mark, so the creator took the escrow the terms owed holders. Now anyone can re-sample a pending
/// mark with `markCheck`, which lapses it when the check does not hold, and a keeper can sample
/// marked deeds through the hold. Each test replays the attack with a watcher sampling during the
/// hold and asserts the deed is not accepted.
contract CheckFlashTest is ShippedBase {
    LiquidityPool internal pool;
    FlashLender internal lender;
    FlashMarker internal marker;

    function setUp() public override {
        super.setUp();
        pool = new LiquidityPool(IERC20(address(weth)));
        lender = new FlashLender();
        weth.mint(address(lender), 5_000 ether);
        marker = new FlashMarker(registry, pool, lender);
        // Honest liquidity: 50 WETH, far below the 1,000 WETH floor.
        vm.startPrank(alice);
        weth.approve(address(pool), type(uint256).max);
        pool.add(50 ether);
        vm.stopPrank();
    }

    function _checkDeed(address target, bytes memory callData, StaticCallCheck.Op op, uint256 floor)
        internal
        returns (uint256 id)
    {
        Terms memory t = _terms();
        t.verifier = address(0);
        t.verifierGrace = 0;
        t.check = address(staticCheck);
        t.checkData = abi.encode(target, callData, op, floor);
        id = _create(t, 10 ether);
    }

    /// Between the attacker's two transactions a watcher samples the check through every entry
    /// point the registry offers, as a keeper does during a hold.
    function _watchTheHold(uint256 id, uint256 markedAt) internal {
        for (uint256 m = 1; m < 60; m += 7) {
            vm.warp(markedAt + m * 1 minutes);
            assertFalse(registry.checkMet(id), "not met outside the attacker's transactions");
            vm.startPrank(bob);
            (bool marked,) = address(registry).call(abi.encodeCall(ShippedDeeds.markCheck, (id)));
            (bool confirmed,) =
                address(registry).call(abi.encodeCall(ShippedDeeds.confirmCheck, (id)));
            vm.stopPrank();
            marked;
            confirmed;
        }
        vm.warp(markedAt + 1 hours);
    }

    function test_liquidityCheckMetOnlyWithBorrowedMoneyMustNotAccept() public {
        uint256 id = _checkDeed(
            address(pool),
            abi.encodeWithSignature("liquidity()"),
            StaticCallCheck.Op.Gte,
            1_000 ether
        );
        vm.warp(T0 + 3 days);

        marker.run(id, 1_000 ether, true); // one transaction: borrow, add, mark, remove, repay
        uint256 markedAt = registry.getDeed(id).checkMetAt;
        assertGt(markedAt, 0, "marked");
        assertEq(pool.liquidity(), 50 ether, "the pool is back to its honest 50 WETH");

        _watchTheHold(id, markedAt);
        try marker.run(id, 1_000 ether, false) { } catch { } // same trick for the confirm

        assertTrue(
            registry.getDeed(id).ruling != Ruling.CheckMet,
            "a check met only inside the attacker's own transactions accepted the deed"
        );
    }

    function test_codeExistsCheckMetOnlyForOneTransactionMustNotAccept() public {
        Create2Marker deployer = new Create2Marker();
        address predicted = deployer.predicted();
        uint256 id = _checkDeed(predicted, "", StaticCallCheck.Op.CodeExists, 0);
        vm.warp(T0 + 3 days);

        deployer.run(registry, id, true); // deploy at the predicted address, mark, self-destruct
        uint256 markedAt = registry.getDeed(id).checkMetAt;
        assertGt(markedAt, 0, "marked");
        assertEq(predicted.code.length, 0, "no code at the predicted address after the transaction");

        _watchTheHold(id, markedAt);
        try deployer.run(registry, id, false) { } catch { }

        assertTrue(
            registry.getDeed(id).ruling != Ruling.CheckMet,
            "code that existed only inside the attacker's transactions accepted the deed"
        );
    }
}
