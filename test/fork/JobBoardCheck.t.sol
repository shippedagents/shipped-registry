// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { Test } from "forge-std/Test.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { IJobBoard, JobBoardCheck } from "../../src/checks/JobBoardCheck.sol";
import { ShippedDeeds } from "../../src/ShippedDeeds.sol";
import { IShippedDeeds, ProjectKind, Ruling, Terms } from "../../src/interfaces/IShipped.sol";

interface IJobBoardActions {
    function deliver(uint256 id, bytes32 deliverable) external;
    function approve(uint256 id) external;
}

/// The job board `JobBoardCheck` reads and Shipped's registry as they stood on Robinhood Chain mainnet just before the
/// worker on job 4042 delivered. The worker bonds the job, delivers, the poster pays, and the board's record releases
/// the bond. Skipped unless ROBINHOOD_RPC points at an archive node.
contract JobBoardCheckForkTest is Test {
    ShippedDeeds internal constant REGISTRY =
        ShippedDeeds(0xD5Da523ee49CB7Fe855B0C6fa38707190A9D531F);
    address internal constant BOARD = 0x77D33320f782Be4D84c7931F102D99228Beff5C4;
    IERC20 internal constant USDG = IERC20(0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168);
    uint256 internal constant JOB = 4042;
    uint256 internal constant BEFORE_DELIVERY = 110_714_843;

    JobBoardCheck internal check;
    IJobBoard.Job internal job;
    bool internal forked;

    function setUp() public {
        string memory rpc = vm.envOr("ROBINHOOD_RPC", string(""));
        if (bytes(rpc).length == 0) return;
        vm.createSelectFork(rpc, BEFORE_DELIVERY);
        forked = true;
        check = new JobBoardCheck(IShippedDeeds(address(REGISTRY)), IJobBoard(BOARD));
        job = IJobBoard(BOARD).jobOf(JOB);
    }

    function _bond(address creator) internal returns (uint256 id) {
        Terms memory t;
        t.title = "Job 4042";
        t.milestone = "Job 4042 paid on the board.";
        t.asset = address(USDG);
        t.deadline = uint64(block.timestamp + 2 days);
        t.check = address(check);
        t.checkData = abi.encode(JOB);
        t.refundTo = job.poster;
        t.projectKind = ProjectKind.None;
        deal(address(USDG), creator, 10e6);
        vm.startPrank(creator);
        USDG.approve(address(REGISTRY), 10e6);
        id = REGISTRY.create(t, 10e6);
        vm.stopPrank();
    }

    function _deliverAndPay() internal {
        vm.warp(block.timestamp + 10 minutes);
        vm.prank(job.worker);
        IJobBoardActions(BOARD).deliver(JOB, keccak256("work"));
        vm.prank(job.poster);
        IJobBoardActions(BOARD).approve(JOB);
    }

    function test_theWorkersBondIsReleasedOnceTheBoardPays() public {
        vm.skip(!forked);
        assertEq(job.status, 1, "accepted, not yet delivered");
        uint256 id = _bond(job.worker);
        assertFalse(REGISTRY.checkMet(id), "nothing delivered yet");
        _deliverAndPay();
        assertEq(IJobBoard(BOARD).jobOf(JOB).status, check.PAID());
        uint256 before = USDG.balanceOf(job.worker);
        REGISTRY.markCheck(id);
        vm.warp(block.timestamp + 1 hours + 1);
        assertTrue(REGISTRY.confirmCheck(id));
        assertEq(uint8(REGISTRY.getDeed(id).ruling), uint8(Ruling.CheckMet));
        REGISTRY.withdrawFor(job.worker, address(USDG));
        assertGt(USDG.balanceOf(job.worker), before, "the worker has the bond back");
    }

    function test_aStrangersBondOnTheSameJobNeverReleases() public {
        vm.skip(!forked);
        uint256 id = _bond(makeAddr("stranger"));
        _deliverAndPay();
        assertFalse(REGISTRY.checkMet(id));
    }

    function test_aBondOpenedAfterDeliveryNeverReleases() public {
        vm.skip(!forked);
        _deliverAndPay();
        uint256 id = _bond(job.worker);
        assertFalse(REGISTRY.checkMet(id));
    }
}
