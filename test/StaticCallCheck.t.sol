// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { Test } from "forge-std/Test.sol";
import { StaticCallCheck } from "../src/checks/StaticCallCheck.sol";
import { MockERC721 } from "./mocks/MockERC721.sol";

contract Reverter {
    function boom() external pure returns (uint256) {
        revert("boom");
    }
}

contract StaticCallCheckTest is Test {
    StaticCallCheck internal check = new StaticCallCheck();
    MockERC721 internal nft = new MockERC721("Collection", "COL");

    function _met(address target, bytes memory callData, StaticCallCheck.Op op, uint256 threshold)
        internal
        view
        returns (bool)
    {
        return check.isMet(1, abi.encode(target, callData, op, threshold));
    }

    function test_comparisons() public {
        bytes memory supply = abi.encodeWithSignature("totalSupply()");
        nft.mint(address(this));
        nft.mint(address(this));
        assertTrue(_met(address(nft), supply, StaticCallCheck.Op.Gte, 2));
        assertFalse(_met(address(nft), supply, StaticCallCheck.Op.Gt, 2));
        assertTrue(_met(address(nft), supply, StaticCallCheck.Op.Lte, 2));
        assertFalse(_met(address(nft), supply, StaticCallCheck.Op.Lt, 2));
        assertTrue(_met(address(nft), supply, StaticCallCheck.Op.Eq, 2));
        assertTrue(_met(address(nft), supply, StaticCallCheck.Op.Neq, 3));
    }

    function test_codeExists() public {
        assertTrue(_met(address(nft), "", StaticCallCheck.Op.CodeExists, 0));
        assertFalse(_met(makeAddr("empty"), "", StaticCallCheck.Op.CodeExists, 0));
    }

    function test_failuresAreNotMet() public {
        Reverter r = new Reverter();
        assertFalse(_met(address(r), abi.encodeWithSignature("boom()"), StaticCallCheck.Op.Gte, 0));
        assertFalse(
            _met(makeAddr("empty"), abi.encodeWithSignature("x()"), StaticCallCheck.Op.Gte, 0)
        );
    }

    function test_encodeMatches() public view {
        bytes memory supply = abi.encodeWithSignature("totalSupply()");
        assertEq(
            check.encode(address(nft), supply, StaticCallCheck.Op.Gte, 5),
            abi.encode(address(nft), supply, StaticCallCheck.Op.Gte, 5)
        );
    }
}
