// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { ERC721 } from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import { IDeedRenderer, IShippedDeeds } from "./interfaces/IShipped.sol";

/// The track record: one token per settled deed, minted to its creator whatever the outcome.
///
/// A record cannot be moved or burned, so a creator's wallet shows every promise it made and how
/// each one ended. The token id is the deed id; the deed itself stays readable in the registry.
contract ShippedRecords is ERC721 {
    address public immutable REGISTRY;

    error NotRegistry();
    error Soulbound();

    constructor(address registry) ERC721("Shipped Records", "SHIPPED") {
        REGISTRY = registry;
    }

    function mint(address to, uint256 deedId) external {
        if (msg.sender != REGISTRY) revert NotRegistry();
        _mint(to, deedId);
    }

    function tokenURI(uint256 deedId) public view override returns (string memory) {
        _requireOwned(deedId);
        address renderer = IShippedDeeds(REGISTRY).renderer();
        return renderer == address(0) ? "" : IDeedRenderer(renderer).recordURI(deedId);
    }

    function _update(address to, uint256 tokenId, address auth)
        internal
        override
        returns (address)
    {
        if (_ownerOf(tokenId) != address(0)) revert Soulbound();
        return super._update(to, tokenId, auth);
    }
}
