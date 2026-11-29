// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import { IShippedDeeds, Status } from "./interfaces/IShipped.sol";

interface IWETH {
    function deposit() external payable;
    function withdraw(uint256 amount) external;
}

/// A fee stream, pledged to a deed.
///
/// A launchpad pays a creator's fee to one address. Point it here and, until the deed's deadline,
/// `deedBps` of everything in the deed's asset that is settled goes into the deed's escrow and the
/// rest goes straight on to the creator. After the deadline, or once the deed is decided, all of
/// it goes to the creator. The creator's part of a WETH settlement is paid as native ETH, the way
/// an ETH launchpad paid the fee; a wallet that won't take ETH within the stipend gets WETH. The pledge covers what is settled before the deadline, not what accrued
/// before it: a fee the launchpad still owes, or one held here unsettled, goes to the creator in
/// full once the deadline passes. Shipped's keeper claims and settles each split shortly before
/// its deed's deadline for that reason.
///
/// While the deed is open this contract has no way to repoint the stream: the launchpad only
/// listens to its current recipient, and nothing here can call it. That is what makes the pledge
/// hold. Once the deed is decided the creator may call out through `execute`, for example to
/// point the launchpad's fee back at their own wallet.
contract DeedFeeSplit is ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint16 public constant BPS = 10_000;
    /// Gas the creator's wallet gets to accept native ETH: enough for a plain account or a Safe.
    /// A wallet that needs more, reverts or burns it is paid in WETH instead, so it can never
    /// block a settlement and with it the deed's share.
    uint256 public constant ETH_STIPEND = 30_000;

    address public factory;
    IShippedDeeds public registry;
    address public weth;
    uint256 public deedId;
    uint16 public deedBps;
    /// Where the creator's part goes. Only this address can change it, through `handOver`.
    address public creator;

    event Split(address indexed token, uint256 toDeed, uint256 toCreator);
    event CreatorHandedOver(address indexed from, address indexed to);
    event Executed(address indexed target, uint256 value, bytes data);

    error AlreadyInitialized();
    error NotCreator();
    error ZeroAddress();
    error NothingToSplit();
    error StillOpen();
    error InvalidTarget();
    error CallFailed(bytes reason);

    constructor() {
        // The implementation behind the clones is never a split itself.
        factory = address(1);
    }

    function initialize(
        IShippedDeeds registry_,
        address weth_,
        uint256 deedId_,
        uint16 deedBps_,
        address creator_
    ) external {
        if (factory != address(0)) revert AlreadyInitialized();
        factory = msg.sender;
        registry = registry_;
        weth = weth_;
        deedId = deedId_;
        deedBps = deedBps_;
        creator = creator_;
    }

    receive() external payable { }

    /// Divide everything held in `token`. Anyone may call it, since the shares can only go to the
    /// deed and to `creator`. Native ETH is wrapped first when `token` is WETH. Rounding goes to
    /// the deed.
    function settle(address token) external nonReentrant returns (uint256 toDeed, uint256 toCreator) {
        // Wrapping is best effort: a WETH without `deposit` (a test network's faucet token) leaves
        // the native balance here for the creator to move once the deed is decided.
        if (token == weth && address(this).balance > 0) {
            try IWETH(weth).deposit{ value: address(this).balance }() { } catch { }
        }
        IERC20 asset = IERC20(token);
        uint256 amount = asset.balanceOf(address(this));
        if (amount == 0) revert NothingToSplit();
        if (pledging(token)) {
            toDeed = amount - (amount * (BPS - deedBps)) / BPS;
            asset.forceApprove(address(registry), toDeed);
            registry.fund(deedId, toDeed);
            asset.forceApprove(address(registry), 0);
        }
        toCreator = asset.balanceOf(address(this));
        if (toCreator > 0) _payCreator(asset, toCreator);
        emit Split(token, toDeed, toCreator);
    }

    /// Whether a settlement of `token` right now would pass a share to the deed.
    function pledging(address token) public view returns (bool) {
        (, Status status, address asset, uint64 deadline) = registry.core(deedId);
        return token == asset && status == Status.Open && block.timestamp <= deadline;
    }

    function handOver(address to) external {
        if (msg.sender != creator) revert NotCreator();
        if (to == address(0)) revert ZeroAddress();
        emit CreatorHandedOver(creator, to);
        creator = to;
    }

    /// WETH goes out as native ETH when the token unwraps and the creator's wallet takes it; any
    /// other token, or a refusal, goes out as the token itself.
    function _payCreator(IERC20 asset, uint256 amount) private {
        address to = creator;
        if (address(asset) == weth) {
            uint256 held = address(this).balance;
            try IWETH(weth).withdraw(amount) {
                // A token that took the call without paying out is treated like one that refused.
                if (address(this).balance >= held + amount) {
                    bool sent;
                    // No return data is copied, so the wallet can't make this call cost more
                    // than the stipend.
                    assembly ("memory-safe") {
                        sent := call(ETH_STIPEND, to, amount, 0, 0, 0, 0)
                    }
                    if (sent) return;
                    IWETH(weth).deposit{ value: amount }();
                }
            } catch { }
        }
        asset.safeTransfer(to, amount);
    }

    /// Once the deed is decided, the creator may act as this contract, for example to repoint the
    /// launchpad fee it receives. Never while the deed is open, and never on the registry, so a
    /// split can never stand in for a role on any deed.
    function execute(address target, uint256 value, bytes calldata data)
        external
        nonReentrant
        returns (bytes memory result)
    {
        if (msg.sender != creator) revert NotCreator();
        (, Status status,,) = registry.core(deedId);
        if (status == Status.Open) revert StillOpen();
        if (target == address(this) || target == address(0) || target == address(registry)) {
            revert InvalidTarget();
        }
        bool ok;
        (ok, result) = target.call{ value: value }(data);
        if (!ok) revert CallFailed(result);
        emit Executed(target, value, data);
    }
}
