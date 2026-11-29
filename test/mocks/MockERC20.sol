// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// An ERC-20 anyone can mint, for tests and local chains only.
contract MockERC20 is ERC20 {
    uint8 private immutable _decimals;
    /// Who deployed it, standing in for a real project's owner.
    address public immutable owner = msg.sender;

    constructor(string memory name_, string memory symbol_, uint8 decimals_) ERC20(name_, symbol_) {
        _decimals = decimals_;
    }

    function decimals() public view override returns (uint8) {
        return _decimals;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}
