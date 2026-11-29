// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// WETH9's surface on an OpenZeppelin ERC-20, for tests and local chains only.
contract MockWETH is ERC20 {
    constructor() ERC20("Wrapped Ether", "WETH") { }

    receive() external payable {
        _mint(msg.sender, msg.value);
    }

    function deposit() external payable {
        _mint(msg.sender, msg.value);
    }

    function withdraw(uint256 amount) external {
        _burn(msg.sender, amount);
        (bool ok,) = msg.sender.call{ value: amount }("");
        require(ok, "withdraw");
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}
