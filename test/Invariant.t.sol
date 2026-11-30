// SPDX-License-Identifier: MIT
pragma solidity 0.8.36;

import { Test } from "forge-std/Test.sol";
import { ShippedBase } from "./Base.t.sol";
import { ShippedDeeds } from "../src/ShippedDeeds.sol";
import { RefundVault } from "../src/RefundVault.sol";
import { MockERC20 } from "./mocks/MockERC20.sol";
import { Deed, IMilestoneCheck, ProjectKind, Status, Terms } from "../src/interfaces/IShipped.sol";

struct Roles {
    ShippedDeeds registry;
    RefundVault vault;
    address weth;
    address usd;
    address coin;
    address owner;
    address treasury;
    address publisher;
    address verifier;
    address backup;
    address panel;
}

contract SwitchCheck is IMilestoneCheck {
    bool public met;

    function set(bool met_) external {
        met = met_;
    }

    function isMet(uint256, bytes calldata) external view returns (bool) {
        return met;
    }
}

/// Drives the registry and the vault through every way a deed can settle and a pool can pay:
/// two assets, holders' and named refunds, verifier, backup, check and panel rulings, lapsed
/// appeals, proposals, vetoes, reassignments and claims. Each step skips what its state doesn't
/// allow, so the run can fail on any revert.
contract Handler is Test {
    ShippedDeeds internal registry;
    RefundVault internal vault;
    SwitchCheck internal check;
    address internal owner;
    address internal coin;
    address internal verifier;
    address internal backup;
    address internal panel;
    address internal publisher;
    address internal relief = makeAddr("relief publisher");

    address[2] public assets;
    address[4] internal actors;
    address[8] public accounts;
    uint256[] internal ids;

    struct Leaf {
        address account;
        uint256 amount;
    }

    enum Want {
        Open,
        Verifier,
        Backup,
        Check,
        Marked,
        Ruled,
        Appealed,
        Unsettled
    }

    enum Stage {
        Unproposed,
        UnderReview,
        Quiet,
        Claimable
    }

    mapping(uint256 deedId => Leaf) internal proposed;

    constructor(Roles memory s) {
        registry = s.registry;
        vault = s.vault;
        owner = s.owner;
        coin = s.coin;
        verifier = s.verifier;
        backup = s.backup;
        panel = s.panel;
        publisher = s.publisher;
        assets = [s.weth, s.usd];
        check = new SwitchCheck();
        for (uint256 i; i < 4; ++i) {
            actors[i] = makeAddr(string.concat("actor", vm.toString(i)));
            accounts[i] = actors[i];
        }
        accounts[4] = verifier;
        accounts[5] = backup;
        accounts[6] = panel;
        accounts[7] = s.treasury;
        for (uint256 i; i < 4; ++i) {
            for (uint256 j; j < 2; ++j) {
                MockERC20(assets[j]).mint(actors[i], 1_000_000 * _unit(assets[j]));
                vm.prank(actors[i]);
                MockERC20(assets[j]).approve(address(registry), type(uint256).max);
            }
        }
    }

    function _unit(address asset) internal view returns (uint256) {
        return asset == assets[0] ? 1 ether : 1e6;
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % 4];
    }

    function _split(Deed memory d, uint16 bps) internal pure returns (uint16) {
        bps = uint16(bound(bps, 0, 10_000));
        if (!d.terms.allowPartial) bps = bps > 5_000 ? 10_000 : 0;
        return bps;
    }

    function _matches(Deed memory d, Want want) internal pure returns (bool) {
        if (want == Want.Unsettled) return d.status != Status.Settled;
        if (want == Want.Ruled) return d.status == Status.Ruled;
        if (want == Want.Appealed) return d.status == Status.Appealed;
        if (d.status != Status.Open) return false;
        if (want == Want.Verifier) return d.terms.verifier != address(0);
        if (want == Want.Backup) return d.terms.backupVerifier != address(0);
        if (want == Want.Check) return d.terms.check != address(0);
        if (want == Want.Marked) return d.checkMetAt != 0;
        return true;
    }

    /// A deed in the state a step needs, searched from a random one among the newest `span`, so
    /// that steps land on deeds whose windows are still open. Zero if there is none.
    function _find(uint256 seed, Want want, uint256 span)
        internal
        view
        returns (uint256 id, Deed memory d)
    {
        uint256 n = ids.length;
        if (span > n) span = n;
        for (uint256 i; i < span; ++i) {
            uint256 candidate = ids[n - 1 - (seed % span + i) % span];
            Deed memory c = registry.getDeed(candidate);
            if (_matches(c, want)) return (candidate, c);
        }
    }

    function _ready(uint256 id, Stage stage) internal view returns (bool) {
        RefundVault.Pool memory p = vault.getPool(id);
        if (p.funded == 0) return false;
        if (stage == Stage.Claimable) {
            return vault.isActive(id) && !vault.claimed(id, proposed[id].account);
        }
        if (stage == Stage.UnderReview) return p.root != bytes32(0) && !vault.isActive(id);
        if (p.root != bytes32(0)) return false;
        if (stage == Stage.Unproposed) return true;
        uint256 lastHeard = p.proposedAt > p.fundedAt ? p.proposedAt : p.fundedAt;
        return block.timestamp >= lastHeard + vault.REASSIGN_AFTER();
    }

    function _pool(uint256 seed, Stage stage) internal view returns (uint256) {
        uint256 n = ids.length;
        for (uint256 i; i < n; ++i) {
            uint256 id = ids[(seed % n + i) % n];
            if (_ready(id, stage)) return id;
        }
        return 0;
    }

    function open(uint256 seed, uint96 deposit, uint16 defaultBps) external {
        // The fuzzer favors small seeds; hashing spreads the shapes below evenly.
        uint256 r = uint256(keccak256(abi.encode(seed)));
        Terms memory t;
        t.title = "Invariant deed";
        t.milestone = "Something ships";
        t.asset = assets[r % 2];
        t.deadline = uint64(block.timestamp + 1 days);
        t.allowPartial = (r >> 1) % 2 == 0;
        t.defaultRemainderBps = uint16(bound(defaultBps, 0, 10_000));
        uint256 unit = _unit(t.asset);
        if ((r >> 2) % 3 == 0) {
            t.check = address(check);
        } else {
            t.verifier = verifier;
            t.verifierGrace = 1 days;
            t.verifierFee = uint128((r >> 4) % 3 == 0 ? unit / 100 : 0);
            if ((r >> 6) % 2 == 0) {
                t.backupVerifier = backup;
                t.backupGrace = 1 days;
            }
            if ((r >> 7) % 4 == 0) t.check = address(check);
        }
        if ((r >> 9) % 2 == 0) {
            t.appealPanel = panel;
            t.appealWindow = 1 days;
            t.panelWindow = 1 days;
            t.appealBond = uint128(unit / 20);
        }
        uint256 who = r >> 10;
        if ((r >> 12) % 3 == 0) {
            t.refundTo = _actor(who + 1);
        } else {
            t.project = coin;
            t.projectKind = ProjectKind.Token;
        }
        t.refundExcluded = new address[](0);
        vm.prank(_actor(who));
        ids.push(registry.create(t, bound(deposit, 0, 50 * unit)));
    }

    function fund(uint256 seed, uint96 amount) external {
        (uint256 id, Deed memory d) = _find(seed, Want.Open, 8);
        if (id == 0) return;
        vm.prank(_actor(seed >> 8));
        registry.fund(id, bound(amount, 1, 10 * _unit(d.terms.asset)));
    }

    function rule(uint256 seed, uint16 bps) external {
        (uint256 id, Deed memory d) = _find(seed, Want.Verifier, 8);
        if (id == 0) return;
        uint256 verifierEnd = uint256(d.terms.deadline) + d.terms.verifierGrace;
        if (block.timestamp > verifierEnd) return;
        bps = _split(d, bps);
        if (bps != 10_000 && block.timestamp <= d.terms.deadline) {
            vm.warp(uint256(d.terms.deadline) + 1);
        }
        vm.prank(verifier);
        registry.rule(id, bps, "");
    }

    function ruleByBackup(uint256 seed, uint16 bps) external {
        (uint256 id, Deed memory d) = _find(seed, Want.Backup, 8);
        if (id == 0) return;
        uint256 verifierEnd = uint256(d.terms.deadline) + d.terms.verifierGrace;
        if (block.timestamp > verifierEnd + d.terms.backupGrace) return;
        if (block.timestamp <= verifierEnd) vm.warp(verifierEnd + 1);
        vm.prank(backup);
        registry.rule(id, _split(d, bps), "");
    }

    function ruleInvalid(uint256 seed) external {
        (uint256 id, Deed memory d) = _find(seed, Want.Verifier, 8);
        if (id == 0) return;
        uint256 verifierEnd = uint256(d.terms.deadline) + d.terms.verifierGrace;
        address by = verifier;
        if (block.timestamp > verifierEnd) {
            if (block.timestamp > verifierEnd + d.terms.backupGrace) return;
            by = backup;
        } else if (block.timestamp <= d.terms.deadline) {
            vm.warp(uint256(d.terms.deadline) + 1);
        }
        vm.prank(by);
        registry.ruleInvalid(id, "");
    }

    function concede(uint256 seed) external {
        (uint256 id, Deed memory d) = _find(seed, Want.Open, 8);
        if (id == 0) return;
        vm.prank(d.creator);
        registry.concede(id, "");
    }

    /// Marks or re-samples a check. `then` 1 confirms it after the hold; `then` 2 lets it stop
    /// holding first, so the confirmation lapses it.
    function markCheck(uint256 seed, bool met, uint8 then) external {
        check.set(met);
        (uint256 id, Deed memory d) = _find(seed, Want.Check, 8);
        if (id == 0) return;
        if (d.checkMetAt == 0 && (!met || block.timestamp > d.terms.deadline)) return;
        registry.markCheck(id);
        if (!met || then % 3 == 0) return;
        vm.warp(block.timestamp + registry.CHECK_HOLD());
        check.set(then % 3 == 1);
        registry.confirmCheck(id);
    }

    function confirmCheck(uint256 seed) external {
        (uint256 id, Deed memory d) = _find(seed, Want.Marked, 8);
        if (id == 0) return;
        uint256 heldUntil = uint256(d.checkMetAt) + registry.CHECK_HOLD();
        if (block.timestamp < heldUntil) vm.warp(heldUntil);
        registry.confirmCheck(id);
    }

    /// Appeals a ruling. `then` 1 has the panel uphold it at once, `then` 2 overturn it; otherwise
    /// the appeal waits for a later decision or lapses.
    function appeal(uint256 seed, uint8 then, uint16 bps) external {
        (uint256 id, Deed memory d) = _find(seed, Want.Ruled, 8);
        if (id == 0) return;
        if (block.timestamp > uint256(d.ruledAt) + d.terms.appealWindow) return;
        vm.prank(_actor(seed >> 8));
        registry.appeal(id, "");
        if (then % 3 == 0) return;
        bool overturn = then % 3 == 2;
        vm.prank(panel);
        registry.decideAppeal(id, overturn, overturn ? _split(d, bps) : 0, "");
    }

    function decideAppeal(uint256 seed, bool overturn, uint16 bps) external {
        (uint256 id, Deed memory d) = _find(seed, Want.Appealed, 8);
        if (id == 0) return;
        if (block.timestamp > uint256(d.appealedAt) + d.terms.panelWindow) return;
        vm.prank(panel);
        registry.decideAppeal(id, overturn, overturn ? _split(d, bps) : 0, "");
    }

    /// Lets the next window run out: a default on an open deed, a finalized ruling, or an appeal
    /// the panel left unanswered.
    function settleLater(uint256 seed) external {
        (uint256 id, Deed memory d) = _find(seed, Want.Unsettled, ids.length);
        if (id == 0) return;
        (,,, uint64 defaultAt, uint64 appealEnd, uint64 panelEnd) = registry.timeline(id);
        if (d.status == Status.Open) {
            if (block.timestamp <= defaultAt) vm.warp(uint256(defaultAt) + 1);
            registry.settleDefault(id);
        } else if (d.status == Status.Ruled) {
            if (block.timestamp <= appealEnd) vm.warp(uint256(appealEnd) + 1);
            registry.finalize(id);
        } else {
            if (block.timestamp <= panelEnd) vm.warp(uint256(panelEnd) + 1);
            registry.finalize(id);
        }
    }

    function wait(uint256 time) external {
        vm.warp(block.timestamp + bound(time, 1 hours, 15 days));
    }

    function withdraw(uint256 seed) external {
        address who = accounts[seed % 8];
        address asset = assets[(seed >> 8) % 2];
        if (registry.owed(who, asset) == 0) return;
        registry.withdrawFor(who, asset);
    }

    function propose(uint256 seed, uint256 amount) external {
        uint256 id = _pool(seed, Stage.Unproposed);
        if (id == 0) return;
        RefundVault.Pool memory p = vault.getPool(id);
        Leaf memory leaf = Leaf(_actor(seed >> 8), bound(amount, 1, p.funded));
        proposed[id] = leaf;
        bytes32 root = vault.leafHash(id, leaf.account, leaf.amount);
        vm.prank(p.publisher);
        vault.propose(id, root, leaf.amount, bytes32(seed), "");
    }

    function veto(uint256 seed) external {
        uint256 id = _pool(seed, Stage.UnderReview);
        if (id == 0) return;
        vm.prank(owner);
        vault.veto(id, "");
    }

    function reassign(uint256 seed) external {
        uint256 id = _pool(seed, Stage.Quiet);
        if (id == 0) return;
        address current = vault.getPool(id).publisher;
        vm.prank(owner);
        vault.reassign(id, current == publisher ? relief : publisher);
    }

    function claim(uint256 seed) external {
        uint256 id = _pool(seed, Stage.Claimable);
        if (id == 0) return;
        Leaf memory leaf = proposed[id];
        vault.claim(id, leaf.account, leaf.amount, new bytes32[](0));
    }
}

contract InvariantTest is ShippedBase {
    Handler internal handler;

    function setUp() public override {
        super.setUp();
        handler = new Handler(
            Roles({
                registry: registry,
                vault: vault,
                weth: address(weth),
                usd: address(usd),
                coin: address(coin),
                owner: owner,
                treasury: treasury,
                publisher: publisher,
                verifier: verifier,
                backup: backup,
                panel: panel
            })
        );
        bytes4[] memory steps = new bytes4[](17);
        steps[0] = Handler.open.selector;
        steps[1] = Handler.fund.selector;
        steps[2] = Handler.rule.selector;
        steps[3] = Handler.ruleByBackup.selector;
        steps[4] = Handler.ruleInvalid.selector;
        steps[5] = Handler.concede.selector;
        steps[6] = Handler.markCheck.selector;
        steps[7] = Handler.confirmCheck.selector;
        steps[8] = Handler.appeal.selector;
        steps[9] = Handler.decideAppeal.selector;
        steps[10] = Handler.settleLater.selector;
        steps[11] = Handler.withdraw.selector;
        steps[12] = Handler.propose.selector;
        steps[13] = Handler.veto.selector;
        steps[14] = Handler.reassign.selector;
        steps[15] = Handler.claim.selector;
        steps[16] = Handler.wait.selector;
        targetSelector(FuzzSelector({ addr: address(handler), selectors: steps }));
        targetContract(address(handler));
    }

    /// The registry holds exactly what it owes, in each asset.
    function invariant_holdsExactlyWhatItOwes() public view {
        for (uint256 i; i < 2; ++i) {
            address asset = handler.assets(i);
            assertEq(MockERC20(asset).balanceOf(address(registry)), registry.liabilities(asset));
        }
    }

    /// What it owes is the escrow of every unsettled deed, the appeal bonds posted and the
    /// balances waiting to be withdrawn: nothing is lost or counted twice along the way.
    function invariant_liabilitiesAreEscrowBondsAndBalances() public view {
        uint256 n = registry.deedCount();
        for (uint256 i; i < 2; ++i) {
            address asset = handler.assets(i);
            uint256 sum;
            for (uint256 id = 1; id <= n; ++id) {
                Deed memory d = registry.getDeed(id);
                if (d.terms.asset != asset || d.status == Status.Settled) continue;
                sum += d.balance;
                if (d.status == Status.Appealed) sum += d.terms.appealBond;
            }
            for (uint256 j; j < 8; ++j) {
                sum += registry.owed(handler.accounts(j), asset);
            }
            assertEq(sum, registry.liabilities(asset));
        }
    }

    /// The vault holds exactly what its pools were funded with and haven't paid out, and no pool
    /// pays more than its root's total or a root's total more than the pool was funded with.
    function invariant_vaultHoldsWhatItsPoolsAreOwed() public view {
        uint256 n = registry.deedCount();
        for (uint256 i; i < 2; ++i) {
            address asset = handler.assets(i);
            uint256 unpaid;
            for (uint256 id = 1; id <= n; ++id) {
                RefundVault.Pool memory p = vault.getPool(id);
                if (p.asset != asset) continue;
                assertLe(p.claimed, p.total);
                assertLe(p.total, p.funded);
                unpaid += p.funded - p.claimed;
            }
            assertEq(vault.reserved(asset), unpaid);
            assertEq(MockERC20(asset).balanceOf(address(vault)), unpaid);
        }
    }

    /// Every settled deed has exactly one record, and only unsettled deeds have live tokens.
    function invariant_settledDeedsHaveRecords() public view {
        uint256 n = registry.deedCount();
        uint256 settled;
        for (uint256 id = 1; id <= n; ++id) {
            Deed memory d = registry.getDeed(id);
            if (d.status == Status.Settled) {
                ++settled;
                assertEq(records.ownerOf(id), d.creator);
            }
        }
        assertEq(settled, registry.settledCount());
        uint256 live = registry.balanceOf(address(vault));
        for (uint256 j; j < 8; ++j) {
            live += registry.balanceOf(handler.accounts(j));
        }
        assertEq(live, 2 * (n - settled));
    }
}
