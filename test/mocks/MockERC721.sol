// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ERC721 } from "@openzeppelin/contracts/token/ERC721/ERC721.sol";

/// A collection anyone can mint, for tests and local chains only.
contract MockERC721 is ERC721 {
    uint256 public totalSupply;
    /// Who deployed it, standing in for a real collection's owner.
    address public immutable owner = msg.sender;

    constructor(string memory name_, string memory symbol_) ERC721(name_, symbol_) { }

    function mint(address to) external returns (uint256 id) {
        id = ++totalSupply;
        _mint(to, id);
    }
}
