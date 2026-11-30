// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ShippedBase } from "./Base.t.sol";
import { DeedFeeSplit } from "../src/DeedFeeSplit.sol";
import { DeedFeeSplitFactory } from "../src/DeedFeeSplitFactory.sol";
import { IShippedDeeds, Terms } from "../src/interfaces/IShipped.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// The slice of a launchpad's fee hook a split deals with: a pull ledger and a recipient only the
/// current recipient can move.
contract MockHook {
    mapping(address token => mapping(address account => uint256)) public owed;
    mapping(bytes32 poolId => address) public recipientOf;

    function accrue(address token, address account, uint256 amount) external {
        owed[token][account] += amount;
    }

    function claimFor(address token, address account) external returns (uint256 amount) {
        amount = owed[token][account];
        owed[token][account] = 0;
        IERC20(token).transfer(account, amount);
    }

    function setRecipient(bytes32 poolId, address recipient) external {
        recipientOf[poolId] = recipient;
    }

    function setCreatorFeeRecipient(bytes32 poolId, address recipient) external {
        require(msg.sender == recipientOf[poolId], "NotCreator");
        recipientOf[poolId] = recipient;
    }
}

contract DeedFeeSplitTest is ShippedBase {
    uint256 internal id;
    DeedFeeSplit internal split;
    MockHook internal hook;
    bytes32 internal constant POOL = keccak256("pool");

    function setUp() public override {
        super.setUp();
        id = _create(_terms(), 0);
        vm.prank(creator);
        split = DeedFeeSplit(payable(splits.create(id, 4_000)));
        hook = new MockHook();
        hook.setRecipient(POOL, address(split));
        weth.mint(address(hook), 100 ether);
        // Minted test WETH has no ETH behind it; real WETH always does, so back it for withdraw.
        vm.deal(address(weth), 10_000 ether);
    }

    function test_createRules() public {
        assertEq(address(split), splits.predict(id));
        assertEq(splits.splitOf(id), address(split));
        assertEq(split.deedBps(), 4_000);
        assertEq(split.creator(), creator);
        vm.prank(creator);
        vm.expectRevert(DeedFeeSplitFactory.SplitExists.selector);
        splits.create(id, 1_000);
        uint256 other = _create(_terms(), 0);
        vm.prank(alice);
        vm.expectRevert(DeedFeeSplitFactory.NotCreator.selector);
        splits.create(other, 1_000);
        vm.prank(creator);
        vm.expectRevert(DeedFeeSplitFactory.InvalidBps.selector);
        splits.create(other, 0);
        vm.expectRevert(DeedFeeSplit.AlreadyInitialized.selector);
        split.initialize(IShippedDeeds(address(registry)), address(weth), id, 1, alice);
    }

    function test_settleBeforeDeadlineFundsTheDeed() public {
        hook.accrue(address(weth), address(split), 10 ether);
        hook.claimFor(address(weth), address(split));
        uint256 wethBefore = weth.balanceOf(creator);
        uint256 before = creator.balance;
        (uint256 toDeed, uint256 toCreator) = split.settle(address(weth));
        assertEq(toDeed, 4 ether);
        assertEq(toCreator, 6 ether);
        assertEq(_deed(id).balance, 4 ether);
        assertEq(creator.balance, before + 6 ether, "the creator's part arrives as ETH");
        assertEq(weth.balanceOf(creator), wethBefore);
        assertEq(weth.balanceOf(address(split)), 0);
        assertEq(address(split).balance, 0);
    }

    function test_nativeEthIsWrapped() public {
        vm.deal(address(this), 5 ether);
        (bool ok,) = address(split).call{ value: 5 ether }("");
        assertTrue(ok);
        (uint256 toDeed,) = split.settle(address(weth));
        assertEq(toDeed, 2 ether);
    }

    function test_afterDeadlineEverythingGoesToTheCreator() public {
        vm.warp(T0 + 14 days + 1);
        weth.mint(address(split), 10 ether);
        uint256 before = creator.balance;
        (uint256 toDeed, uint256 toCreator) = split.settle(address(weth));
        assertEq(toDeed, 0);
        assertEq(toCreator, 10 ether);
        assertEq(creator.balance, before + 10 ether);
    }

    function test_otherTokensGoToTheCreator() public {
        usd.mint(address(split), 1_000e6);
        (uint256 toDeed, uint256 toCreator) = split.settle(address(usd));
        assertEq(toDeed, 0);
        assertEq(toCreator, 1_000e6);
        vm.expectRevert(DeedFeeSplit.NothingToSplit.selector);
        split.settle(address(usd));
    }

    function test_executeOnlyOnceDecided() public {
        vm.prank(creator);
        vm.expectRevert(DeedFeeSplit.StillOpen.selector);
        split.execute(
            address(hook), 0, abi.encodeCall(MockHook.setCreatorFeeRecipient, (POOL, creator))
        );
        vm.prank(verifier);
        registry.rule(id, 10_000, "shipped");
        vm.prank(alice);
        vm.expectRevert(DeedFeeSplit.NotCreator.selector);
        split.execute(address(hook), 0, "");
        vm.prank(creator);
        split.execute(
            address(hook), 0, abi.encodeCall(MockHook.setCreatorFeeRecipient, (POOL, creator))
        );
        assertEq(hook.recipientOf(POOL), creator);
    }

    function test_executeNeverReachesTheRegistry() public {
        vm.prank(verifier);
        registry.rule(id, 10_000, "shipped");
        vm.prank(creator);
        vm.expectRevert(DeedFeeSplit.InvalidTarget.selector);
        split.execute(address(registry), 0, "");
    }

    function test_noSplitForADeedThatNamedIt() public {
        uint256 next = registry.deedCount() + 1;
        Terms memory t = _terms();
        t.verifier = splits.predict(next);
        uint256 other = _create(t, 0);
        vm.prank(creator);
        vm.expectRevert(DeedFeeSplitFactory.SplitIsARole.selector);
        splits.create(other, 1_000);
    }

    function test_wrappingIsBestEffort() public {
        // A WETH without deposit(): native ETH stays put and the token still splits.
        vm.mockCallRevert(address(weth), abi.encodeWithSignature("deposit()"), "no deposit");
        vm.deal(address(split), 1 ether);
        weth.mint(address(split), 1 ether);
        (uint256 toDeed,) = split.settle(address(weth));
        assertEq(toDeed, 0.4 ether);
        assertEq(address(split).balance, 1 ether);
    }

    function test_handOver() public {
        address next = makeAddr("next");
        vm.prank(alice);
        vm.expectRevert(DeedFeeSplit.NotCreator.selector);
        split.handOver(next);
        vm.prank(creator);
        split.handOver(next);
        weth.mint(address(split), 1 ether);
        split.settle(address(weth));
        assertEq(next.balance, 0.6 ether);
    }

    function test_roundingGoesToTheDeed() public {
        weth.mint(address(split), 3);
        (uint256 toDeed, uint256 toCreator) = split.settle(address(weth));
        assertEq(toDeed, 2);
        assertEq(toCreator, 1);
    }

    function test_aWalletThatRefusesEthIsPaidInWeth() public {
        address wallet = address(new Refuses());
        uint256 toCreator = _settleTo(wallet);
        assertEq(weth.balanceOf(wallet), toCreator);
        assertEq(wallet.balance, 0);
    }

    function test_aWalletThatBurnsGasIsPaidInWethAndTheDeedStillFunded() public {
        address wallet = address(new BurnsGas());
        (uint256 toCreator, uint256 used) = _settleToMeasured(wallet);
        assertLt(used, 260_000, "the wallet costs no more than the stipend");
        assertEq(weth.balanceOf(wallet), toCreator);
    }

    function test_aWalletThatReturnsHugeDataIsPaidInWeth() public {
        address wallet = address(new ReturnsHugeData());
        (uint256 toCreator, uint256 used) = _settleToMeasured(wallet);
        assertLt(used, 260_000, "no return data is copied");
        assertEq(weth.balanceOf(wallet), toCreator);
    }

    function test_aWalletThatReentersIsPaidInWeth() public {
        Reenters wallet = new Reenters(split);
        uint256 toCreator = _settleTo(address(wallet));
        assertEq(weth.balanceOf(address(wallet)), toCreator);
    }

    function test_aContractWalletTakesEth() public {
        address wallet = address(new LogsReceipt());
        uint256 toCreator = _settleTo(wallet);
        assertEq(wallet.balance, toCreator);
        assertEq(weth.balanceOf(wallet), 0);
    }

    function test_aWethWithoutWithdrawPaysWeth() public {
        vm.mockCallRevert(
            address(weth), abi.encodeWithSignature("withdraw(uint256)"), "no withdraw"
        );
        uint256 wethBefore = weth.balanceOf(creator);
        weth.mint(address(split), 1 ether);
        (, uint256 toCreator) = split.settle(address(weth));
        assertEq(weth.balanceOf(creator), wethBefore + toCreator);
    }

    function test_aWithdrawThatPaysNothingPaysWeth() public {
        vm.mockCall(address(weth), abi.encodeWithSignature("withdraw(uint256)"), "");
        uint256 wethBefore = weth.balanceOf(creator);
        weth.mint(address(split), 1 ether);
        (, uint256 toCreator) = split.settle(address(weth));
        assertEq(weth.balanceOf(creator), wethBefore + toCreator);
    }

    /// Whoever settles pays the gas, so a settlement that pledges to the deed and pays the creator
    /// in ETH stays within a fixed budget.
    function test_settleGas() public {
        uint256 before = creator.balance;
        (uint256 toCreator, uint256 used) = _settleToMeasured(creator);
        emit log_named_uint("settle, pledging, creator paid in ETH", used);
        assertEq(creator.balance, before + toCreator, "paid in ETH");
        assertLt(used, 250_000);
    }

    /// Hands the creator's part to `wallet`, settles 1 WETH before the deadline and checks the
    /// deed got its share whatever the wallet did.
    function _settleTo(address wallet) internal returns (uint256 toCreator) {
        (toCreator,) = _settleToMeasured(wallet);
    }

    function _settleToMeasured(address wallet) internal returns (uint256 toCreator, uint256 used) {
        vm.prank(creator);
        split.handOver(wallet);
        weth.mint(address(split), 1 ether);
        uint256 toDeed;
        uint256 gasBefore = gasleft();
        (toDeed, toCreator) = split.settle(address(weth));
        used = gasBefore - gasleft();
        assertEq(toDeed, 0.4 ether);
        assertEq(_deed(id).balance, 0.4 ether);
        assertEq(address(split).balance, 0);
        assertEq(weth.balanceOf(address(split)), 0);
    }
}

contract Refuses {
    receive() external payable {
        revert("no ETH");
    }
}

contract BurnsGas {
    receive() external payable {
        while (true) { }
    }
}

contract ReturnsHugeData {
    receive() external payable {
        assembly {
            revert(0, 1000000)
        }
    }
}

contract Reenters {
    DeedFeeSplit internal immutable SPLIT;

    constructor(DeedFeeSplit split_) {
        SPLIT = split_;
    }

    receive() external payable {
        SPLIT.settle(address(0));
    }
}

/// A contract wallet's receive: an event and a storage write, as a multisig's proxy and fallback
/// do.
contract LogsReceipt {
    uint256 internal received;

    event Received(address indexed from, uint256 amount);

    receive() external payable {
        received += msg.value;
        emit Received(msg.sender, msg.value);
    }
}
