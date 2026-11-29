// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { IMilestoneCheck } from "../interfaces/IShipped.sol";

/// A milestone read straight from chain state: one view call compared with a threshold, or
/// whether code exists at an address.
///
/// `data` is `abi.encode(target, callData, op, threshold)`. The call's first return word is read
/// as a uint256, so a bool reads as 0 or 1. A call that fails or returns nothing is not met.
/// Examples: `totalSupply()` at least 1,000 on a collection with no burn; `launched()` equal to 1
/// on a contract that never unsets it. Each reads state that cannot be created and undone inside
/// one transaction, as `ShippedDeeds` requires of every check.
contract StaticCallCheck is IMilestoneCheck {
    enum Op {
        Gte,
        Gt,
        Lte,
        Lt,
        Eq,
        Neq,
        CodeExists
    }

    uint256 public constant CALL_GAS = 500_000;

    function isMet(uint256, bytes calldata data) external view returns (bool) {
        (address target, bytes memory callData, Op op, uint256 threshold) =
            abi.decode(data, (address, bytes, Op, uint256));
        if (op == Op.CodeExists) return target.code.length > 0;
        if (target.code.length == 0) return false;
        (bool ok, bytes memory ret) = target.staticcall{ gas: CALL_GAS }(callData);
        if (!ok || ret.length < 32) return false;
        uint256 value = abi.decode(ret, (uint256));
        if (op == Op.Gte) return value >= threshold;
        if (op == Op.Gt) return value > threshold;
        if (op == Op.Lte) return value <= threshold;
        if (op == Op.Lt) return value < threshold;
        if (op == Op.Eq) return value == threshold;
        return value != threshold;
    }

    function encode(address target, bytes calldata callData, Op op, uint256 threshold)
        external
        pure
        returns (bytes memory)
    {
        return abi.encode(target, callData, op, threshold);
    }
}
