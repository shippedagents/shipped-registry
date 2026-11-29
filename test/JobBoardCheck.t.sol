// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { Test } from "forge-std/Test.sol";
import { IJobBoard, JobBoardCheck } from "../src/checks/JobBoardCheck.sol";
import { Deed, IShippedDeeds, Status, Terms } from "../src/interfaces/IShipped.sol";

contract FakeBoard {
    mapping(uint256 => IJobBoard.Job) internal jobs;

    function set(uint256 id, address worker, uint8 status, uint64 deliveredAt) external {
        jobs[id].worker = worker;
        jobs[id].status = status;
        jobs[id].deliveredAt = deliveredAt;
    }

    function jobOf(uint256 id) external view returns (IJobBoard.Job memory) {
        if (id == 666) revert("no such job");
        return jobs[id];
    }
}

contract FakeRegistry {
    address internal creator;
    uint64 internal createdAt;

    function set(address creator_, uint64 createdAt_) external {
        creator = creator_;
        createdAt = createdAt_;
    }

    function core(uint256) external view returns (address, Status, address, uint64) {
        return (creator, Status.Open, address(0), 0);
    }

    function getDeed(uint256) external view returns (Deed memory deed) {
        deed.creator = creator;
        deed.createdAt = createdAt;
    }
}

contract JobBoardCheckTest is Test {
    FakeBoard internal board = new FakeBoard();
    FakeRegistry internal registry = new FakeRegistry();
    JobBoardCheck internal check =
        new JobBoardCheck(IShippedDeeds(address(registry)), IJobBoard(address(board)));
    address internal worker = makeAddr("worker");

    function setUp() public {
        registry.set(worker, 1_000);
    }

    function _met(uint256 jobId) internal view returns (bool) {
        return check.isMet(1, abi.encode(jobId));
    }

    function test_paidToTheCreatorAfterTheBond() public {
        board.set(7, worker, 3, 1_500);
        assertTrue(_met(7));
    }

    function test_notYetPaid() public {
        board.set(7, worker, 2, 1_500);
        assertFalse(_met(7));
    }

    function test_paidToSomeoneElse() public {
        board.set(7, makeAddr("other"), 3, 1_500);
        assertFalse(_met(7));
    }

    function test_deliveredBeforeTheBond() public {
        board.set(7, worker, 3, 1_000);
        assertFalse(_met(7));
        board.set(8, worker, 3, 999);
        assertFalse(_met(8));
    }

    function test_aBoardThatRevertsIsNotMet() public view {
        assertFalse(_met(666));
    }

    function test_malformedDataIsNotMet() public view {
        assertFalse(check.isMet(1, abi.encode(uint256(7), uint256(8))));
        assertFalse(check.isMet(1, ""));
    }
}
