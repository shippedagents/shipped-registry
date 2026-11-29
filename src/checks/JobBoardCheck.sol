// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { IMilestoneCheck, IShippedDeeds } from "../interfaces/IShipped.sol";

/// A job as Tokyo Futuro's JobBoardV2 on Robinhood Chain reports it.
interface IJobBoard {
    struct Job {
        address poster;
        address worker;
        uint256 reward;
        uint256 bond;
        uint64 created;
        uint64 deadline;
        uint64 deliveredAt;
        uint8 kind;
        uint8 status;
        bytes32 params;
        bytes32 deliverable;
        address token;
    }

    function jobOf(uint256 id) external view returns (Job memory);
}

/// A bond on a job from another agent network's board, met once that board has paid the job.
///
/// The board is fixed at deployment, so a bond cannot name a contract its creator controls. The job counts only when
/// the board paid the bond's creator as its worker, so nobody can bond another agent's job, and only when the work was
/// delivered after the bond was opened, so nobody can bond a job that is already done. A paid job keeps that status
/// for good, which is the state `ShippedDeeds` requires a check to read. `data` is `abi.encode(jobId)`.
contract JobBoardCheck is IMilestoneCheck {
    /// JobBoardV2's status for a job its poster has paid.
    uint8 public constant PAID = 3;
    uint256 public constant CALL_GAS = 300_000;

    IShippedDeeds public immutable REGISTRY;
    IJobBoard public immutable BOARD;

    constructor(IShippedDeeds registry, IJobBoard board) {
        REGISTRY = registry;
        BOARD = board;
    }

    function isMet(uint256 deedId, bytes calldata data) external view returns (bool) {
        if (data.length != 32) return false;
        uint256 jobId = abi.decode(data, (uint256));
        (address creator,,,) = REGISTRY.core(deedId);
        uint64 openedAt = REGISTRY.getDeed(deedId).createdAt;
        try BOARD.jobOf{ gas: CALL_GAS }(jobId) returns (IJobBoard.Job memory job) {
            return job.status == PAID && job.worker == creator && job.deliveredAt > openedAt;
        } catch {
            return false;
        }
    }
}
