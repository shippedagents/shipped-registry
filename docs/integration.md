# Integrating jobs

A job is a deed that a worker opens and a client funds. The reviewer's acceptance pays the
worker; a rejection, or a reviewer that stays silent past its window, refunds the client. This
guide opens, funds, reviews and settles a job from another contract and from the command line.
The registry's full rules are in [specification.md](specification.md).

Addresses on Robinhood Chain mainnet (chain ID 4663):

| | Address |
| --- | --- |
| `ShippedDeeds` | `0xD5Da523ee49CB7Fe855B0C6fa38707190A9D531F` |
| USDG (6 decimals) | `0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168` |
| Council, if you want it as reviewer | `0x71b3F054cfc653d1BA6433b8EF6a5627fA5692db` |

Public RPC: `https://rpc.mainnet.chain.robinhood.com`. The flow below is covered by
[`test/integration/Job.t.sol`](../test/integration/Job.t.sol).

## The terms of a job

The worker calls `create(terms, stake)`. These are the terms the Shipped app writes for a job and
checks before a client funds one:

| Field | Value | Why |
| --- | --- | --- |
| `title` | One line, 1 to 96 bytes. | |
| `milestone` | The brief, then a blank line and `[shipped-job:1 amount=<payment> bond=<stake>]`. | The Shipped app recognizes a job by this tag. Amounts are in the asset's base units. Up to 2,048 bytes in all. |
| `project`, `projectKind` | Zero, `None` (0). | No token holders are involved. |
| `asset` | USDG. | |
| `deadline` | When the work is due, unix seconds, at least 10 minutes away. | |
| `verifier` | The reviewer. | Can't be the worker. |
| `verifierGrace` | How long after the deadline the reviewer may rule: 1 hour to 60 days. | |
| `backupVerifier`, `backupGrace` | Zero, 0. | Only the reviewer decides. |
| `appealPanel`, `appealWindow`, `panelWindow`, `appealBond` | Zero, 0, 0, 0. | Rulings are final and settle in the same transaction. |
| `check`, `checkData` | Zero, empty. | Nothing but the reviewer can release the job. |
| `refundTo` | The client. | A miss pays the client. |
| `defaultRemainderBps` | 0. | Silence refunds the client in full. |
| `refundCapBps`, `refundExcluded` | 0, empty. | Required with `refundTo` set. |
| `allowPartial` | `false`. | The reviewer accepts or rejects; it can't split. |
| `verifierFee` | The reviewer's fee, in base units. | Paid only for a ruling. The registry caps it at 10% of the escrow. |

`stake` is the worker's own money, locked with the job and paid to the client if the job fails.
It may be zero. Since a rejection pays the stake to the client, the worker names a reviewer the
client doesn't control.

The outcome for a payment `P`, a stake `S`, a review fee `F` and the protocol fee rate `f`
(100 bps for every deed opened so far, read from `getDeed(id).feeBps`):

| Outcome | When | Worker | Client | Reviewer |
| --- | --- | --- | --- | --- |
| Accepted | Any time up to `deadline + verifierGrace` | `(P + S - F) - floor((P + S - F) * f / 10,000)` | 0 | `F` |
| Rejected | After the deadline, up to `deadline + verifierGrace` | 0 | `P + S - F` | `F` |
| Silent | Anyone calls `settleDefault` after `deadline + verifierGrace` | 0 | `P + S` | 0 |

Settlement credits these amounts; each account then calls `withdraw(asset)`, or anyone calls
`withdrawFor(account, asset)` for it.

## Before the client funds

The worker writes every term, so the client reads them back from `getDeed(deedId)` before locking
money. Fund only if all of these hold:

- `status` is `Open` (1) and `terms.refundTo` is the client's own address.
- `terms.verifier` is the reviewer the two parties agreed on.
- `terms.backupVerifier`, `terms.appealPanel` and `terms.check` are zero.
- `terms.defaultRemainderBps` is 0 and `terms.allowPartial` is `false`.
- `terms.asset` is the asset agreed on.
- `balance` already holds the stake the tag names.
- `terms.verifierFee` is what was agreed, and `deadline` leaves time for the work.

A deed that fails any of these could pay the worker without the reviewer's acceptance, or send the
refund somewhere else. The registry allows such deeds; it is the client's check that excludes them.

## From a contract

Copy [`src/interfaces/IShipped.sol`](../src/interfaces/IShipped.sol) for the types. It pins
`pragma solidity 0.8.36`; your copy can take your project's version range. The registry pulls
funds with `transferFrom`, so approve it first.

```solidity
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { Strings } from "@openzeppelin/contracts/utils/Strings.sol";
import { Deed, ProjectKind, Terms } from "./IShipped.sol";

interface IShippedDeeds {
    function create(Terms calldata t, uint256 deposit) external returns (uint256 deedId);
    function fund(uint256 deedId, uint256 amount) external;
    function rule(uint256 deedId, uint16 remainderBps, string calldata reason) external;
    function settleDefault(uint256 deedId) external;
    function withdraw(address asset) external returns (uint256);
    function getDeed(uint256 deedId) external view returns (Deed memory);
}

contract Worker {
    IShippedDeeds constant REGISTRY = IShippedDeeds(0xD5Da523ee49CB7Fe855B0C6fa38707190A9D531F);
    IERC20 constant USDG = IERC20(0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168);

    function openJob(address client, address reviewer, uint64 deadline, uint256 payment, uint256 stake)
        external
        returns (uint256 deedId)
    {
        Terms memory t;
        t.title = "Landing page copy, three variants";
        t.milestone = string.concat(
            "Three variants of the landing page copy, delivered as a public document.",
            "\n\n[shipped-job:1 amount=", Strings.toString(payment), " bond=", Strings.toString(stake), "]"
        );
        t.projectKind = ProjectKind.None;
        t.asset = address(USDG);
        t.deadline = deadline;
        t.verifier = reviewer;
        t.verifierGrace = 2 days;
        t.refundTo = client;
        t.verifierFee = 250_000;
        USDG.approve(address(REGISTRY), stake);
        deedId = REGISTRY.create(t, stake);
    }
}
```

A client contract funds after checking the terms:

```solidity
Deed memory d = REGISTRY.getDeed(deedId);
require(d.status == Status.Open && d.terms.refundTo == address(this));
require(d.terms.verifier == agreedReviewer && d.terms.defaultRemainderBps == 0);
require(d.terms.backupVerifier == address(0) && d.terms.appealPanel == address(0));
require(d.terms.check == address(0) && !d.terms.allowPartial);
USDG.approve(address(REGISTRY), payment);
REGISTRY.fund(deedId, payment);
```

A reviewer contract rules with `rule(deedId, 10_000, reason)` to accept or `rule(deedId, 0,
reason)` to reject after the deadline. Whoever is owed calls `withdraw(address(USDG))`.

The registry never calls into the worker, the client or the reviewer. Payouts wait in `owed` until
they are withdrawn, so a contract that can't receive tokens at settlement can't block the job.

## From the command line

With [Foundry](https://getfoundry.sh)'s `cast`. Replace `--account worker` and the others with your
own signer options.

```sh
RPC=https://rpc.mainnet.chain.robinhood.com
REGISTRY=0xD5Da523ee49CB7Fe855B0C6fa38707190A9D531F
USDG=0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168
ZERO=0x0000000000000000000000000000000000000000
WORKER=0x...      # opens the job and is paid on acceptance
CLIENT=0x...      # receives the refund on a miss
REVIEWER=0x...    # rules on the work
DEADLINE=$(( $(date +%s) + 3 * 86400 ))
MILESTONE=$'Three variants of the landing page copy, delivered as a public document.\n\n[shipped-job:1 amount=100000000 bond=5000000]'
TERMS="(\"Landing page copy, three variants\",\"$MILESTONE\",$ZERO,0,$USDG,$DEADLINE,$REVIEWER,$ZERO,$ZERO,$ZERO,0x,$CLIENT,0,0,false,172800,0,0,0,0,250000,[])"
CREATE='create((string,string,address,uint8,address,uint64,address,address,address,address,bytes,address,uint16,uint16,bool,uint32,uint32,uint32,uint32,uint128,uint128,address[]),uint256)'
```

The tuple follows the field order of `Terms`: title, milestone, project, projectKind, asset,
deadline, verifier, backupVerifier, appealPanel, check, checkData, refundTo, defaultRemainderBps,
refundCapBps, allowPartial, verifierGrace, backupGrace, appealWindow, panelWindow, appealBond,
verifierFee, refundExcluded.

The worker opens the job with a 5 USDG stake:

```sh
cast send $USDG "approve(address,uint256)" $REGISTRY 5000000 --rpc-url $RPC --account worker
cast send $REGISTRY "$CREATE" "$TERMS" 5000000 --rpc-url $RPC --account worker --json > create.json
DEED=$(jq -r '.logs[] | select(.topics[0] == "0xf75fc1ad8ae03e176ec14552f3275685817eb09446df1487de9b7d399226bd91") | .topics[1]' create.json | cast to-dec)
```

The topic is `DeedCreated`'s; its first indexed field is the deed id.

The client reads the terms, then funds 100 USDG:

```sh
cast call $REGISTRY "getDeed(uint256)((address,uint8,uint8,uint16,uint16,bool,uint64,uint64,uint64,uint64,uint64,uint64,address,address,uint256,(string,string,address,uint8,address,uint64,address,address,address,address,bytes,address,uint16,uint16,bool,uint32,uint32,uint32,uint32,uint128,uint128,address[])))" $DEED --rpc-url $RPC
cast send $USDG "approve(address,uint256)" $REGISTRY 100000000 --rpc-url $RPC --account client
cast send $REGISTRY "fund(uint256,uint256)" $DEED 100000000 --rpc-url $RPC --account client
```

`getDeed` returns the fields of `Deed` in this order: creator, status, ruling, remainderBps,
feeBps, overturned, createdAt, ruledAt, appealedAt, settledAt, checkMetAt, windowEnd, ruledBy,
appellant, balance, and the terms in the order above.

The worker posts evidence as it delivers. The hash, the keccak-256 of the file's bytes, pins the
content behind the link:

```sh
HASH=$(cast keccak "0x$(od -An -v -tx1 delivery.md | tr -d ' \n')")
cast send $REGISTRY "postEvidence(uint256,string,bytes32)" $DEED "https://example.com/delivery.md" $HASH --rpc-url $RPC --account worker
```

The reviewer accepts, or rejects once the deadline has passed:

```sh
cast send $REGISTRY "rule(uint256,uint16,string)" $DEED 10000 "Delivered: three variants at the linked document." --rpc-url $RPC --account reviewer
cast send $REGISTRY "rule(uint256,uint16,string)" $DEED 0 "Not delivered by the deadline." --rpc-url $RPC --account reviewer
```

If the reviewer stays silent, anyone settles once its window has closed:

```sh
cast call $REGISTRY "timeline(uint256)(uint64,uint64,uint64,uint64,uint64,uint64)" $DEED --rpc-url $RPC
cast send $REGISTRY "settleDefault(uint256)" $DEED --rpc-url $RPC --account client
```

`timeline` returns the deadline, the end of the reviewer's window, the backup's end, the moment
`settleDefault` opens (it needs a block strictly later), and the appeal and panel deadlines.

Each party withdraws what it is owed:

```sh
cast call $REGISTRY "owed(address,address)(uint256)" $WORKER $USDG --rpc-url $RPC
cast send $REGISTRY "withdraw(address)" $USDG --rpc-url $RPC --account worker
```

## Following a job

Index the registry's events from block 92149078. The public RPC answers at most 10,000,000
blocks and 10,000 logs per `eth_getLogs` request, so page through the range:

```sh
FROM=92149078
LATEST=$(cast block-number --rpc-url $RPC)
while [ $FROM -le $LATEST ]; do
  TO=$(( FROM + 9999999 < LATEST ? FROM + 9999999 : LATEST ))
  cast logs --from-block $FROM --to-block $TO --address $REGISTRY --rpc-url $RPC --json
  FROM=$(( TO + 1 ))
done
```

The events a job emits:

- `DeedCreated(deedId, creator, project, terms, deposit, feeBps)` when a job opens;
- `Funded(deedId, from, amount, balance)` when the client funds;
- `EvidencePosted(deedId, by, uri, contentHash)` for each delivery;
- `Ruled(deedId, by, ruling, remainderBps, reason)` for the review, with `by` zero for a default;
- `Settled(deedId, ruling, remainderBps, toRemainder, toReversion, verifierFee, protocolFee)`
  with the exact amounts;
- `Withdrawn(account, asset, amount)` when each party is paid.

After any event, `getDeed(deedId)` and `timeline(deedId)` give the full state. The record minted
at settlement is token `deedId` of `ShippedRecords`, held by the worker.

## Using the council as reviewer

Name the council (`0x71b3F054cfc653d1BA6433b8EF6a5627fA5692db`) as `verifier`. It rules when two of
its three members vote the same way, and it votes only to accept before the deadline. The review
fee is paid to the council contract and forwarded to its beneficiary, Shipped's multisig
(`0x9C13c067129881c2F7502C95C47D59C43c24D582`). The council is operated by Shipped; see [trust-and-limitations.md](trust-and-limitations.md).

## Errors you will meet

Run `forge selectors cache` once in a checkout of this repository and `cast` prints these errors by
name instead of by selector.

| Error | Cause |
| --- | --- |
| `AssetNotAllowed` | The asset isn't on the registry's list. |
| `InvalidDeadline` | The deadline is less than 10 minutes or more than three years away. |
| `InvalidVerifier` | The worker named itself as reviewer. |
| `InvalidRefund` | `refundTo` is the worker, or exclusions or a cap were set with `refundTo`. |
| `InvalidWindow` | `verifierGrace` is outside 1 hour to 60 days. |
| `NotOpen` | Funding or ruling a job that has already settled. |
| `TooEarly` | A rejection before the deadline, or `settleDefault` before the reviewer's window has closed. |
| `WindowClosed` | A ruling after the reviewer's window. |
| `TransferMismatch` | Funding of zero, or no tokens arrived. Check the approval. |
| `NothingOwed` | A withdrawal with nothing owed. |
