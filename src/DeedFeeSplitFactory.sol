// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { Clones } from "@openzeppelin/contracts/proxy/Clones.sol";
import { DeedFeeSplit } from "./DeedFeeSplit.sol";
import { Deed, IShippedDeeds, Status } from "./interfaces/IShipped.sol";

/// Makes the one fee split a deed may have, at an address anyone can predict from the deed id.
contract DeedFeeSplitFactory {
    address public immutable IMPLEMENTATION;
    IShippedDeeds public immutable REGISTRY;
    address public immutable WETH;

    mapping(uint256 deedId => address) public splitOf;

    event SplitCreated(
        uint256 indexed deedId, address indexed split, address indexed creator, uint16 deedBps
    );

    error NotCreator();
    error NotOpen();
    error InvalidBps();
    error SplitExists();
    error SplitIsARole();

    constructor(IShippedDeeds registry, address weth) {
        REGISTRY = registry;
        WETH = weth;
        IMPLEMENTATION = address(new DeedFeeSplit());
    }

    /// Callable by the deed's creator while the deed is open. A split's address is known before
    /// its deed exists, so a deed that named it as verifier, backup, panel or refund recipient
    /// never gets one: the creator would be holding a role through it.
    function create(uint256 deedId, uint16 deedBps) external returns (address split) {
        (address creator, Status status,,) = REGISTRY.core(deedId);
        if (creator != msg.sender) revert NotCreator();
        if (status != Status.Open) revert NotOpen();
        if (deedBps == 0 || deedBps > 10_000) revert InvalidBps();
        if (splitOf[deedId] != address(0)) revert SplitExists();
        address predicted = Clones.predictDeterministicAddress(IMPLEMENTATION, bytes32(deedId));
        Deed memory d = REGISTRY.getDeed(deedId);
        if (
            predicted == d.terms.verifier || predicted == d.terms.backupVerifier
                || predicted == d.terms.appealPanel || predicted == d.terms.refundTo
        ) revert SplitIsARole();
        split = Clones.cloneDeterministic(IMPLEMENTATION, bytes32(deedId));
        DeedFeeSplit(payable(split)).initialize(REGISTRY, WETH, deedId, deedBps, msg.sender);
        splitOf[deedId] = split;
        emit SplitCreated(deedId, split, msg.sender, deedBps);
    }

    function predict(uint256 deedId) external view returns (address) {
        return Clones.predictDeterministicAddress(IMPLEMENTATION, bytes32(deedId));
    }
}
