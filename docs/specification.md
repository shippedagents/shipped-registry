# Specification

This document describes what the deployed contracts do, for anyone building on them. Every rule
here is taken from the source in [`src/`](../src); where the two ever disagree, the source is
right. Function references point at [`src/ShippedDeeds.sol`](../src/ShippedDeeds.sol) unless
another file is named.

In the code a bond is a **deed** and a holders' payout is a **refund**. This document uses the
code's names.

## Terms

| Term | Meaning |
| --- | --- |
| Deed | Escrow in one ERC-20, locked behind a milestone and a deadline, with named judges. Identified by `deedId`, counting from 1. |
| Creator | The account that called `create`. It receives the remainder. |
| Remainder | The creator's side of a deed. Its share of the escrow is `remainderBps`, in basis points. |
| Reversion | The other side: whatever the remainder doesn't take. It goes to `terms.refundTo`, or to the `RefundVault` for the holders of `terms.project` when `refundTo` is zero. |
| Verifier | The account named to rule. Zero only when an on-chain check decides the deed alone. |
| Backup verifier | An optional second judge that may rule only after the verifier's window has passed. |
| Appeal panel | An optional account that hears appeals. Without one, rulings settle at once. |
| Check | An optional contract implementing `IMilestoneCheck` that proves delivery from chain state. |
| Default split | `terms.defaultRemainderBps`: the remainder's share when nobody rules in time or the milestone is ruled invalid. |
| Basis points (bps) | Parts of 10,000. 10,000 is 100%. |
| Owed | The registry's pull ledger, `owed(account, asset)`. Settlement credits it; `withdraw` pays it out. |
| Record | The `ShippedRecords` token minted to the creator when a deed settles. |

## Contracts

| Contract | Role |
| --- | --- |
| `ShippedDeeds` | The registry: escrow, terms, rulings, appeals, settlement, the owed ledger. ERC-721 "Shipped Deeds" (`DEED`) for the two sides of each deed. |
| `ShippedRecords` | ERC-721 "Shipped Records" (`SHIPPED`). Token id is the deed id. Minted by the registry only. |
| `RefundVault` | Holds reversions paid to holders, one pool per deed, and pays claims against a Merkle root. |
| `DeedFeeSplit`, `DeedFeeSplitFactory` | A per-deed contract that passes a share of an incoming fee stream into the deed's escrow until its deadline. |
| `StaticCallCheck`, `JobBoardCheck` | Two `IMilestoneCheck` implementations. |
| `AgentCouncil` | A three-member judge that acts when two members agree. |
| `DeedRenderer` | Token metadata and SVG images for deed tokens and records. |
| `LedgerTreasury` | The registry's current treasury: forwards protocol fees. |

Shared types (`Terms`, `Deed`, `Status`, `Ruling`, `ProjectKind`) and interfaces are in
[`src/interfaces/IShipped.sol`](../src/interfaces/IShipped.sol).

## Enums

| `Status` | Value | Meaning |
| --- | --- | --- |
| `None` | 0 | No such deed. |
| `Open` | 1 | Accepting funds, evidence, rulings and check marks. |
| `Ruled` | 2 | Ruled on a deed with an appeal panel; waiting out the appeal window. |
| `Appealed` | 3 | Appealed; waiting for the panel. |
| `Settled` | 4 | Paid out. Final. |

| `Ruling` | Value | How it comes about | Remainder share |
| --- | --- | --- | --- |
| `None` | 0 | Not ruled yet. | |
| `Accepted` | 1 | A ruling of 10,000 bps. | 100% |
| `Rejected` | 2 | A ruling of 0 bps. | 0% |
| `Partial` | 3 | A ruling strictly between 0 and 10,000 bps, only if `allowPartial`. | As ruled |
| `Invalid` | 4 | `ruleInvalid`: the milestone can no longer be judged. | Default split |
| `Conceded` | 5 | `concede` by the creator. | 0% |
| `Default` | 6 | `settleDefault`: nobody ruled in time. | Default split |
| `CheckMet` | 7 | `confirmCheck` accepted the deed. | 100% |

An overturned appeal replaces the ruling with `Accepted`, `Rejected` or `Partial` according to the
panel's split.

| `ProjectKind` | Value | Meaning |
| --- | --- | --- |
| `None` | 0 | No token or collection. The reversion must go to `refundTo`. |
| `Token` | 1 | `project` is an ERC-20 whose holders are refunded. |
| `Collection` | 2 | `project` is an ERC-721 whose holders are refunded. |

## Opening a deed

`create(Terms t, uint256 deposit) returns (uint256 deedId)`

The caller becomes the creator. If `deposit` is above zero the registry pulls it from the caller
(approve first) and counts only what arrives. The deed stores the protocol fee rate in force at
that moment (`feeBps`) and its creation time (`createdAt`). Two tokens are minted: id `2 * deedId`
to the creator and id `2 * deedId + 1` to `refundTo`, or to the vault when `refundTo` is zero.
Both are soulbound and burn at settlement.

`create` reverts with `CreationIsPaused` while the owner has paused creation, and checks the terms
(`_validate`, line 517):

| Rule | Error |
| --- | --- |
| `title` is 1 to 96 bytes; `milestone` is 1 to 2,048 bytes. | `InvalidTitle`, `InvalidMilestone` |
| `deadline` is at least 10 minutes and at most 3 × 365 days after the current block. | `InvalidDeadline` |
| `asset` is on the registry's asset list. | `AssetNotAllowed` |
| With no verifier: a check is set, there is no backup, `verifierFee` and `verifierGrace` are 0. | `InvalidVerifier`, `InvalidWindow` |
| With a verifier: it isn't the creator, and `verifierGrace` is 1 hour to 60 days. | `InvalidVerifier`, `InvalidWindow` |
| With a backup: it is neither the creator nor the verifier, and `backupGrace` is 1 hour to 60 days. Without one, `backupGrace` is 0. | `InvalidVerifier`, `InvalidWindow` |
| With a panel: it is none of the creator, verifier or backup; `appealWindow` and `panelWindow` are 1 hour to 60 days; `appealBond` is above 0. Without one, all three are 0. | `InvalidAppeal` |
| `projectKind` is `None` exactly when `project` is zero, and a nonzero `project` has code. | `InvalidProject` |
| With `refundTo` zero: `projectKind` isn't `None` and `refundExcluded` has at most 32 entries. | `InvalidRefund` |
| With `refundTo` set: it isn't the creator, the vault, the registry or the records contract, and `refundExcluded` and `refundCapBps` are empty and 0. | `InvalidRefund` |
| `refundCapBps` and `defaultRemainderBps` are at most 10,000. | `InvalidSplit` |
| With a check: it has code and `checkData` is at most 1,024 bytes. Without one, `checkData` is empty. | `InvalidCheck` |

`DeedCreated(deedId, creator, project, terms, deposit, feeBps)` records every term.

Nothing in `Terms` can change after `create`.

## Funding and evidence

`fund(uint256 deedId, uint256 amount)`: anyone may add to the escrow of an `Open` deed. The amount
must be above zero, and only what arrives is counted. Emits `Funded(deedId, from, amount, balance)`.

`postEvidence(uint256 deedId, string uri, bytes32 contentHash)`: the creator, the verifier, the
backup or the panel may post a link (1 to 2,048 bytes) and a hash of its content, at any time
before the deed settles. It only emits `EvidencePosted`; the content lives wherever the link
points.

## Timing

Every window is measured in `block.timestamp`, in seconds. With `D` the deadline:

| Moment | Value |
| --- | --- |
| `verifierEnd` | `D + verifierGrace` |
| `backupEnd` | `verifierEnd + backupGrace` |
| Last check mark | `D` |
| Last check confirmation | the mark + `CHECK_HOLD` (1 hour) + `CHECK_CONFIRM` (1 day), so at most `D + 25 hours` |
| `defaultAt` | `D + verifierGrace + backupGrace`, or `D + 25 hours` if the deed has a check and that is later |
| `appealEnd` | `ruledAt + appealWindow` |
| `panelEnd` | `appealedAt + panelWindow` |

`timeline(deedId)` returns `(deadline, verifierEnd, backupEnd, defaultAt, appealEnd, panelEnd)`.
A value is zero where the step doesn't apply: `verifierEnd` without a verifier, `backupEnd`
without a backup, `appealEnd` before a ruling, without a panel, or for a concession or a default,
and `panelEnd` before an appeal.

Comparisons are inclusive at the end of a window: a verifier may rule while
`block.timestamp <= verifierEnd`, and `settleDefault` needs `block.timestamp > defaultAt`.

## Rulings

`rule(uint256 deedId, uint16 remainderBps, string reason)` on an `Open` deed:

- The verifier may accept (10,000) from opening until `verifierEnd`. It may reject (0) or rule a
  partial split only after `D` and until `verifierEnd`.
- The backup may rule any split after `verifierEnd` and until `backupEnd`.
- Anyone else gets `NotVerifier`. Outside the windows the errors are `TooEarly` and `WindowClosed`.
- A split above 10,000 is `InvalidSplit`; a partial split on a deed without `allowPartial` is
  `PartialNotAllowed`.

`ruleInvalid(uint256 deedId, string reason)`: the milestone can't be judged. The verifier may call
it after `D` until `verifierEnd`, the backup in its own window. It sets the default split.

`concede(uint256 deedId, string reason)`: the creator gives up. Allowed at any time while the deed
is `Open`. The deed settles at once with nothing to the remainder, whether or not it has a panel.

Every ruling sets `ruling`, `remainderBps`, `ruledBy`, `ruledAt` and `windowEnd` (the earlier of
the ruling and `D`; holders are weighted over the deed's life up to this moment) and emits
`Ruled(deedId, by, ruling, remainderBps, reason)`. A deed without a panel, and any concession,
settles in the same call. Otherwise the deed moves to `Ruled`.

## On-chain checks

A check implements:

```solidity
interface IMilestoneCheck {
    function isMet(uint256 deedId, bytes calldata data) external view returns (bool);
}
```

The registry calls it with the deed's `checkData`, a budget of `CHECK_GAS` (1,000,000 gas), and
treats `false`, a revert or an out-of-gas as "not met". A check that returns anything other than an
ABI-encoded `bool` makes the registry's call revert instead. So that a caller can't starve the
check of gas, the registry refuses to make the call with less than `CHECK_GAS * 64 / 63 + 10,000`
gas left (`InsufficientGas`). Send `markCheck` and `confirmCheck` with a gas limit of at least
1,200,000.

`markCheck(uint256 deedId)`, callable by anyone on an `Open` deed with a check:

- With no mark: if the check is met and `block.timestamp <= D`, records `checkMetAt` and emits
  `CheckMarked`. Otherwise `CheckNotMet` or `WindowClosed`.
- With a mark: samples the check again, at any time. If it no longer holds, the mark is cleared
  (`CheckLapsed`). A sample reverts only with too little gas (`InsufficientGas`) or a malformed
  answer from the check.

`confirmCheck(uint256 deedId) returns (bool accepted)`, callable by anyone:

- `NotMarked` without a mark, `TooEarly` before `checkMetAt + CHECK_HOLD`.
- If the confirmation window (`CHECK_CONFIRM`, 1 day after the hold) has passed or the check no
  longer holds, the mark lapses and the call returns `false`.
- Otherwise the deed is ruled `CheckMet` at 10,000 bps, with the check as `ruledBy`.

A mark doesn't stop the verifier: a ruling made during the hold ends the deed's open state and with
it the mark. The hold exists so that a check met for one transaction, for example with borrowed
money, can be lapsed by anyone sampling in between. A check must read state that can't be created
and undone inside one transaction, such as a supply that only grows or a flag that is set once.

`checkMet(uint256 deedId) view returns (bool)` reports whether the check is met now.

### `StaticCallCheck`

`checkData = abi.encode(address target, bytes callData, Op op, uint256 threshold)`, with
`Op { Gte, Gt, Lte, Lt, Eq, Neq, CodeExists }` numbered 0 to 6. The check makes one `staticcall` to
`target` with `callData` and 500,000 gas, reads the first 32 bytes of the result as a `uint256`
and compares it with `threshold`. A failed call, or fewer than 32 bytes returned, is not met.
`CodeExists` ignores the call and is met when `target` has code. `encode(...)` builds the data.

### `JobBoardCheck`

Bound at deployment to one registry (`REGISTRY()`) and one external job board (`BOARD()`).
`checkData = abi.encode(uint256 jobId)`, exactly 32 bytes. Met when the board's `jobOf(jobId)`
reports the job as paid (status 3), with the deed's creator as its worker, delivered after the deed
was created. The board call gets 300,000 gas; a failure is not met. This check trusts the board's
record completely.

## Appeals

`appeal(uint256 deedId, string reason)` on a `Ruled` deed, until `appealEnd`. Anyone may appeal
except the panel (`PanelCannotAppeal`), including the creator and the verifier. The appellant pays
`appealBond` of the deed's asset (approve first; the full amount must arrive). One appeal per deed.
Rulings of every kind that reach `Ruled` can be appealed, `CheckMet` and `Invalid` included.

`decideAppeal(uint256 deedId, bool overturn, uint16 remainderBps, string reason)`, by the panel
only, until `panelEnd`:

- Overturn: the new split must pass the same rules as a ruling (partial only with `allowPartial`).
  The bond is credited back to the appellant and the verifier earns no fee.
- Uphold: the ruling stands, `remainderBps` is ignored, and the bond is credited to the panel.

Either way the deed settles. Emits `AppealDecided(deedId, panel, overturned, remainderBps, reason)`.

`finalize(uint256 deedId)`, by anyone:

- On a `Ruled` deed after `appealEnd`: settles at the ruling.
- On an `Appealed` deed after `panelEnd`: the panel didn't answer. The bond is credited back to
  the appellant (`AppealLapsed`) and the deed settles at the ruling.

## Nobody rules

`settleDefault(uint256 deedId)`, by anyone, on an `Open` deed once `block.timestamp > defaultAt`.
The deed is ruled `Default` at the default split, `windowEnd` is `D`, and it settles at once.
There is no appeal against a default.

## Settlement

`_settle` (line 660) pays the escrow, `total = balance`:

1. **Verifier fee.** Paid when the deed was ruled by its verifier or backup as `Accepted`,
   `Rejected`, `Partial` or `Invalid` and not overturned. It is `min(terms.verifierFee,
   total * 1,000 / 10,000)` and is credited to `ruledBy`.
2. `net = total - verifierFee`.
3. `toRemainder = net * remainderBps / 10,000`, rounded down.
4. `protocolFee = toRemainder * feeBps / 10,000`, rounded down, credited to `treasury()` as it
   stands at settlement.
5. `toRemainder - protocolFee` is credited to the holder of the remainder token, the creator.
6. `toReversion = net - toRemainder`. If the reversion token is held by the vault, the amount is
   transferred to the vault and credited to the deed's pool with the window `[createdAt,
   windowEnd)`. Otherwise it is credited to `refundTo`.

Both deed tokens burn, `ShippedRecords` mints token `deedId` to the creator, the counters advance,
and `Settled(deedId, ruling, remainderBps, toRemainder, toReversion, verifierFee, protocolFee)` is
emitted, where `toRemainder` is after the protocol fee. `balance` keeps the settled amount for the
record.

Counters: `deedCount`, `settledCount`, `settledByRulingCount` (every settlement except `Default`)
and `deliveredCount` (`Accepted` and `CheckMet` only). Anyone can raise them by opening and settling
empty deeds, so they measure nothing a creator couldn't produce alone.

## Withdrawals

`withdraw(address asset)` pays the caller everything it is owed in `asset`. `withdrawFor(address
account, address asset)` lets anyone push the payment, which still goes only to `account`. Both
revert `NothingOwed` when there is nothing to pay and emit `Withdrawn(account, asset, amount)`.
`liabilities(asset)` is everything the registry owes in an asset: open escrow, appeal bonds and
owed balances.

## Refund vault

When a deed settles with a reversion for holders, the registry transfers it to the vault and calls
`credit` (registry only). Each deed has one pool, which records the asset, the amount, the holding
window and the publisher in office at that moment.

- `propose(deedId, root, total, manifestHash, manifestURI)`: by the pool's publisher, while the
  pool has no root. `root` is nonzero and `0 < total <= funded`. Emits `Proposed`.
- Review: a root becomes active `REVIEW_WINDOW` (2 days) after it is proposed. Until then the
  owner may `veto(deedId, reason)` it, which clears the root and emits `Vetoed`; the publisher can
  then propose again. Any number of roots can be vetoed. An active root is final.
- `claim(deedId, account, amount, proof)` and `claimMany(Claim[])`: anyone may submit; the payment
  goes only to `account`. Each account claims once per deed; the amounts paid never exceed the
  root's `total`. Claims never expire and there is no sweep.
- `setPublisher(publisher)` (owner) sets the publisher for pools funded afterwards.
  `reassign(deedId, publisher)` (owner) moves one pool, only when it has no root under review or
  active and `REASSIGN_AFTER` (14 days) has passed since its last proposal, or since funding if
  there was none. Neither function accepts the owner's own address (`OwnerCannotPublish`); any
  other address is accepted. The owner can't renounce the vault (`CannotRenounce`).

Leaves are double-hashed and bound to the chain, the vault and the deed:

```solidity
leaf = keccak256(bytes.concat(keccak256(abi.encode(
    keccak256("ShippedRefund(uint256 chainId,address vault,uint256 deedId,address account,uint256 amount)"),
    block.chainid, vault, deedId, account, amount
))));
```

The tree uses sorted-pair keccak-256 nodes, as OpenZeppelin `MerkleProof` verifies them.
`leafHash(deedId, account, amount)` computes a leaf on chain, and `getPool(deedId)` and
`isActive(deedId)` expose the pool.

### How the publisher computes a root

The method isn't enforced on chain; it is the rule Shipped's publisher follows, version
`shipped-refund-v1`, and anyone can recompute a root from it during the review:

- Holdings of `terms.project` are replayed from its `Transfer` logs (ERC-20 amounts; one per piece
  for an ERC-721) through the last block with a timestamp before `windowEnd`.
- Excluded: the zero and `0x…dEaD` addresses, the Shipped contracts, the deed's fee split, its
  creator, verifier, backup and panel, `terms.refundExcluded`, and a short list of network-wide
  addresses that hold tokens on behalf of others, such as a DEX's pool manager.
- Weight is balance multiplied by seconds held over `[createdAt, windowEnd)`; for an empty window,
  balances at `createdAt`.
- With `refundCapBps` set, no account receives more than that share; the excess is redistributed
  pro rata, repeated until stable.
- Each amount is `floor(funded * weight / totalWeight)`, zeros dropped. If no holder has weight,
  the whole amount is one leaf to the treasury.
- The tree's leaves are sorted by hash and paired in order, each node hashing its two children in
  sorted order, and an odd node is paired with itself.
- The manifest is canonical JSON (sorted keys, no whitespace) listing every input and every claim
  with its proof; `manifestHash` is the keccak-256 of its bytes. Shipped serves it at
  `https://api.shipped.bond/v1/refunds/<deedId>/manifest`. To check a root, compute each claim's
  leaf with the formula above, verify its proof against the root, and check that the amounts add
  up to `total`.

## Fee splits

`DeedFeeSplitFactory.create(deedId, deedBps) returns (address split)`: by the creator of an `Open`
deed, once per deed, with `deedBps` from 1 to 10,000. The split is an EIP-1167 clone of
`DeedFeeSplit` at `predict(deedId)`, salted with the deed id. The factory refuses a split whose
address the deed named as verifier, backup, panel or `refundTo` (`SplitIsARole`), since the
creator would hold that role through it.

The creator points an external fee stream, such as a launchpad's creator fee, at the split.

- `settle(token)`, by anyone: if `token` is WETH, native ETH held is wrapped first (best effort).
  While the deed is `Open` and `block.timestamp <= deadline` and `token` is the deed's asset,
  `deedBps` of the balance goes into the deed with `fund`, rounded in the deed's favor, and the
  rest to the creator. Otherwise everything goes to the creator. The creator's part in WETH is
  sent as native ETH with a 30,000 gas stipend; a wallet that refuses it is paid in WETH.
- `handOver(to)`: the creator names a new recipient for its part.
- `execute(target, value, data)`: the creator may make calls as the split, but only once the deed
  is no longer `Open`, and never to the split itself, the zero address or the registry. This is
  how a creator repoints the fee stream after the deed is decided.

Only fees settled before the deadline are pledged. A fee that the source still owes, or that sits
in the split unsettled when the deadline passes, goes to the creator in full.

## Agent council

`AgentCouncil` is a judge with three members, fixed at deployment with a label each
(`members()`), and a threshold of two. A deed names the council's address as its verifier, backup
or panel; the registry applies its usual rules to it.

`vote(deedId, action, remainderBps, opinionHash, opinionURI) returns (bool executed)`, by a
member:

| `Action` | Value | Registry call | Deed must be |
| --- | --- | --- | --- |
| `Rule` | 1 | `rule(deedId, remainderBps, reason)` | `Open` |
| `Invalid` | 2 | `ruleInvalid(deedId, reason)` | `Open` |
| `Uphold` | 3 | `decideAppeal(deedId, false, 0, reason)` | `Appealed` |
| `Overturn` | 4 | `decideAppeal(deedId, true, remainderBps, reason)` | `Appealed` |

- `opinionHash` is nonzero and `opinionURI` is 1 to 256 bytes. `Invalid` and `Uphold` votes are
  counted with a split of zero.
- A vote counts only in the round it was cast in (`currentRound(deedId)`). An open deed has two
  rounds, before and after its deadline; an appealed deed has one.
- A member's later vote in a round replaces its earlier one. The second member to vote the same
  action and split in the same round makes the registry call in that transaction, with the reason
  `Shipped AI council, 2 of 3. <label>: <uri> <label>: <uri>`. If the registry refuses the call,
  its error comes back and the vote reverts.
- `ballots(deedId)` returns each member's vote in the current round.
- `withdraw(asset)`, by anyone, sends what the registry owes the council (verifier fees and kept
  appeal bonds) and anything it holds in `asset` to `BENEFICIARY()`. On mainnet both councils' beneficiary is the
  owner multisig.

There is no owner. A new set of members is a new deployment that only deeds opened afterwards can
name. If two members never agree within a window, the deed proceeds as if that judge were silent.

## Records and deed tokens

Deed tokens: ERC-721 "Shipped Deeds" (`DEED`), id `2 * deedId` for the remainder and
`2 * deedId + 1` for the reversion (`remainderTokenId`, `reversionTokenId`). Minted at `create`,
burned at settlement, never transferred (`Soulbound`).

Records: ERC-721 "Shipped Records" (`SHIPPED`) at the records contract, id `deedId`, minted to the
creator at settlement whatever the outcome. Records can't be transferred or burned.

Both read `tokenURI` from the registry's current renderer and return an empty string when none is
set. `DeedRenderer` returns a base64 JSON data URI with an SVG image. It numbers bonds from
`FIRST_BOND`: on mainnet that is deed 2, shown as bond No. 000001, and earlier deeds are shown as
tests.

## Treasury

`LedgerTreasury` is the registry's treasury on mainnet. It has no owner; its parameters are
immutable: `PAGE_SHARE_BPS` 5,000, `FIRST_BOND` 2, and `HOUSE` and `UNCLAIMED` both the owner
multisig. `LEDGER` is an ERC-721 whose piece `k` stands for bond No. `k`. On mainnet it is the
Shipped Ledger collection, `0x88eFCEeF7e35F5A318a62e9B383705811Db34667`, which Shipped owns and
which is outside this repository. Its `END_TIME` is 0, so its minting never closes.

- `activate()` records the moment the registry first names it treasury; `retire()` the moment the
  registry names another one. Anyone may call either.
- `pay(deedId)`, by anyone, once per deed settled strictly between those two moments: recomputes
  the protocol fee from the registry's record with the registry's own arithmetic, then pays
  `PAGE_SHARE_BPS` of it to the current holder of the bond's piece and the rest to `HOUSE`. A bond
  with no piece (before `FIRST_BOND`, past the collection's supply, or never minted once minting
  has ended) sends the page share to `UNCLAIMED`. A piece still to be minted makes `pay` wait
  (`PageNotMinted`). Nothing calls `pay` automatically; until someone does, the fee stays in the
  treasury.
- `feeOf`, `pageOf` and `canPay` are the matching views.

## Owner settings

| Function | Effect |
| --- | --- |
| `setFeeBps(uint16)` | Protocol fee for deeds opened afterwards, at most `MAX_FEE_BPS` (500). |
| `setTreasury(address)` | Where every later settlement credits the protocol fee. Nonzero. |
| `setAssetAllowed(address, bool)` | The asset list `create` checks. The asset must have code. |
| `setCreationPaused(bool)` | Stops `create`; nothing else. |
| `setRenderer(address)` | The renderer `tokenURI` reads. |

Each emits its own event: `FeeSet`, `TreasurySet`, `AssetSet`, `CreationPausedSet`,
`RendererSet`. Ownership follows OpenZeppelin `Ownable2Step`.

## Views

| Function | Returns |
| --- | --- |
| `getDeed(deedId)` | The whole `Deed`, terms included. Reverts `UnknownDeed`. |
| `core(deedId)` | `(creator, status, asset, deadline)`. Zeros for an unknown deed. |
| `timeline(deedId)` | See [Timing](#timing). |
| `checkMet(deedId)` | Whether the check holds now. |
| `owed(account, asset)`, `liabilities(asset)` | The pull ledger and its total. |
| `assetAllowed(asset)`, `feeBps()`, `treasury()`, `renderer()`, `creationPaused()` | Current settings. |
| `VAULT()`, `RECORDS()` | The vault and records addresses. |

## Events

`ShippedDeeds`:

```solidity
event DeedCreated(uint256 indexed deedId, address indexed creator, address indexed project, Terms terms, uint256 deposit, uint16 feeBps);
event Funded(uint256 indexed deedId, address indexed from, uint256 amount, uint256 balance);
event EvidencePosted(uint256 indexed deedId, address indexed by, string uri, bytes32 contentHash);
event CheckMarked(uint256 indexed deedId, address indexed by);
event CheckLapsed(uint256 indexed deedId);
event Ruled(uint256 indexed deedId, address indexed by, Ruling ruling, uint16 remainderBps, string reason);
event Appealed(uint256 indexed deedId, address indexed appellant, uint256 bond, string reason);
event AppealDecided(uint256 indexed deedId, address indexed panel, bool overturned, uint16 remainderBps, string reason);
event AppealLapsed(uint256 indexed deedId);
event Settled(uint256 indexed deedId, Ruling ruling, uint16 remainderBps, uint256 toRemainder, uint256 toReversion, uint256 verifierFee, uint256 protocolFee);
event Credited(address indexed account, address indexed asset, uint256 amount);
event Withdrawn(address indexed account, address indexed asset, uint256 amount);
event TreasurySet(address treasury);
event FeeSet(uint16 feeBps);
event AssetSet(address indexed asset, bool allowed);
event CreationPausedSet(bool paused);
event RendererSet(address renderer);
```

`Ruled` is emitted with `by` zero for a default. ERC-721 `Transfer` events mark mints and burns.

`RefundVault`: `Credited(deedId, asset, amount, windowStart, windowEnd)`, `Proposed(deedId, root,
total, manifestHash, manifestURI)`, `Vetoed(deedId, root, reason)`, `Claimed(deedId, account,
amount)`, `PublisherSet(publisher)`, `Reassigned(deedId, publisher)`.

`DeedFeeSplitFactory`: `SplitCreated(deedId, split, creator, deedBps)`. `DeedFeeSplit`:
`Split(token, toDeed, toCreator)`, `CreatorHandedOver(from, to)`, `Executed(target, value, data)`.

`AgentCouncil`: `Voted(deedId, member, action, remainderBps, opinionHash, opinionURI)`,
`Executed(deedId, action, remainderBps)`, `Withdrawn(asset, to, amount)`.

`LedgerTreasury`: `Activated(at)`, `Retired(at)`, `Paid(deedId, page, asset, toPage, toHouse)`.

## Errors

`ShippedDeeds`:

| Error | Raised when |
| --- | --- |
| `AssetNotAllowed` | `create` with an unlisted asset; `setAssetAllowed` for an address without code. |
| `CreationIsPaused` | `create` while paused. |
| `InvalidTitle`, `InvalidMilestone`, `InvalidDeadline`, `InvalidVerifier`, `InvalidProject`, `InvalidRefund`, `InvalidCheck`, `InvalidWindow`, `InvalidAppeal` | A term fails the rules under [Opening a deed](#opening-a-deed). |
| `InvalidSplit` | A split or share above 10,000 bps. |
| `InvalidEvidence` | An evidence link that is empty or longer than 2,048 bytes. |
| `InvalidFee` | A protocol fee above 500 bps. |
| `ZeroAddress` | A zero treasury. |
| `UnknownDeed` | No deed with that id. |
| `NotOpen`, `NotRuled`, `NotAppealed` | The deed isn't in the state the call needs. |
| `NotCreator`, `NotVerifier`, `NotPanel`, `NotPoster` | The caller doesn't hold the role the call needs. |
| `PanelCannotAppeal` | The panel tried to appeal. |
| `TooEarly`, `WindowClosed` | The call is outside its window. |
| `PartialNotAllowed` | A partial split on a deed that doesn't allow one. |
| `NoCheck`, `CheckNotMet`, `NotMarked` | `markCheck` or `confirmCheck` without a check, a met check or a mark. |
| `NothingOwed` | A withdrawal of nothing. |
| `TransferMismatch` | A funding of zero, a transfer where nothing arrived, or an appeal bond that didn't arrive in full. |
| `Soulbound` | A transfer of a deed token. |
| `InsufficientGas` | Less gas than the check's budget needs. |

`RefundVault`: `NotRegistry`, `NotPublisher`, `ZeroAddress`, `AlreadyFunded`, `NotFunded`,
`AlreadyProposed`, `NotProposed`, `InvalidTotal`, `ReviewOver`, `NotActive`, `InvalidAccount`,
`InvalidProof`, `AlreadyClaimed`, `OverBudget`, `Underfunded`, `ActiveRoot`, `TooEarly`,
`OwnerCannotPublish`, `UnderReview`, `CannotRenounce`.

`DeedFeeSplitFactory`: `NotCreator`, `NotOpen`, `InvalidBps`, `SplitExists`, `SplitIsARole`.
`DeedFeeSplit`: `AlreadyInitialized`, `NotCreator`, `ZeroAddress`, `NothingToSplit`, `StillOpen`,
`InvalidTarget`, `CallFailed(bytes reason)`.

`AgentCouncil`: `NotMember`, `InvalidRegistry`, `InvalidMembers`, `InvalidLabel`, `ZeroAddress`,
`InvalidAction`, `InvalidSplit`, `InvalidOpinion`, `UnknownDeed`, `NotOpen`, `NotAppealed`,
`NothingToWithdraw`.

`ShippedRecords`: `NotRegistry`, `Soulbound`.

`LedgerTreasury`: `ZeroAddress`, `FirstBondZero`, `ShareTooHigh`, `NotTreasury`, `StillTreasury`,
`NotActive`, `AlreadyActive`, `AlreadyRetired`, `AlreadyPaid`, `NotSettled`, `NotThisTreasury`,
`PageNotMinted`.
