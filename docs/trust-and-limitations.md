# Trust assumptions and known limitations

The registry holds each bond's money under the terms its creator fixed, and no one can take it
out of those terms. Everything else depends on people and systems the contracts can't check: the
judges a bond names, the publisher of holders' refunds, the owner's settings, the tokens held in
escrow and the chain itself. This page sets out each of those, and the limits that come with
immutable code.

## The code can't change

The contracts have no proxy, no `delegatecall` and no upgrade path. A bug can't be patched in
place. A fix means a new deployment, which only bonds opened afterwards use; bonds already open
keep the rules they were opened under. The contracts have not been audited.

## The owner

`ShippedDeeds` and `RefundVault` share one owner, a 2-of-2 multisig controlled by Shipped
(`0x9C13c067129881c2F7502C95C47D59C43c24D582`). The owner can't touch escrow or terms. What it can
change, and how far each change reaches, is in the README under
[Privileged roles](../README.md#privileged-roles). Three of those powers reach bonds that are
already open:

- **The treasury.** The protocol fee is credited to whatever address is the treasury at
  settlement, so a change applies to every bond that settles afterwards. The fee rate itself is
  fixed per bond.
- **The renderer.** It changes how bond tokens and records look in wallets. It has no effect on
  any payout.
- **Vetoes and publishers.** The owner decides, within each two-day review, whether a holders'
  refund root stands. See [Holders' refunds](#holders-refunds).

The owner may renounce the registry, which would freeze the fee rate, the treasury, the asset list
and the pause switch as they stand. It can't renounce the vault.

## Judges

The contracts check who rules and when. They don't read the evidence. A verifier that accepts
undelivered work, or rejects delivered work, inside its window decides the bond. Only an appeal
panel, if the bond names one, can reverse it. Choose judges you trust before funding a bond.

- A verifier is paid its fee for any ruling that stands, acceptance or rejection, and nothing for
  silence.
- A panel that upholds a ruling keeps the appeal bond; one that overturns returns it. A bond's
  terms fix the bond's size, so weigh that incentive when naming a panel.
- **The councils are operated by Shipped.** Shipped runs all three member keys of each council, so
  a council ruling is a ruling by Shipped's agents. The contract fixes the three keys and the
  two-of-three rule; it can't constrain how the agents behind the keys reach their votes. Each vote
  carries the hash and address of a published opinion, which anyone can check against the vote.
- If two council members never agree within a window, the council has not ruled, and the bond
  moves on as if that judge were silent.

## When nobody rules

Once every window has closed without a ruling, anyone may call `settleDefault`, and the bond pays
out at the default split its creator fixed. Nobody is obliged to call it: until someone does, the
escrow stays where it is, with no time limit. The same holds for `finalize` after an appeal window
and for `withdraw` after settlement. Shipped runs a keeper that sends these calls, and any account
can send them instead.

## On-chain checks

A check is only as reliable as the state it reads. The registry requires a check to hold for an
hour after it is first marked and lets anyone re-sample it during that hour, which defeats a check
met for a single transaction with borrowed money. It doesn't help when the state can be held for
longer than the hour, or when nobody samples. Shipped's keeper samples marked bonds during the
hold; anyone else can too.

- The creator chooses the check. A check is any contract that returns a boolean; read its code
  before funding a bond that relies on it.
- `StaticCallCheck` compares one value read from a target contract. It is as trustworthy as that
  value: a supply that only grows is a good target, a balance that can be borrowed is not.
- `JobBoardCheck` trusts the external job board it reads. Whatever that board records as paid
  releases the bond.
- `markCheck` and `confirmCheck` refuse to run with less gas than the check's budget. Send them with
  a gas limit of at least 1,200,000.

## Holders' refunds

When a bond pays its project's holders, the vault holds the money and the publisher, a Shipped
key (`0x0ab603c8dB97E3D9fc5A66f85485ef6144037452`), proposes a Merkle root saying who is owed what.
The vault checks the proofs, that each account claims once and that the root never pays more than
it was funded with. It can't check that the allocation is right.

- A root becomes final two days after it is proposed unless the owner vetoes it. Anyone can
  recompute a root from public transfer history during those two days, but only the owner can act
  on an error. The owner and the publisher are both Shipped's.
- If a root's total is less than the amount funded, the difference stays in the vault. There is no
  sweep and no second root once one is active.
- Claims never expire and pay only the account in the leaf. A holder that can't receive the asset
  can't be paid anywhere else.

## Rounding

Every division rounds down.

- The creator's share is `floor(net * remainderBps / 10,000)`, so any remainder of the division
  goes to the refund side.
- The protocol fee is rounded down, in the creator's favor.
- The verifier fee cap is `floor(escrow / 10)`.
- A fee split rounds its pledge up, in the bond's favor.
- Holders' amounts are rounded down, and the leftover stays in the vault.

The registry itself never loses or creates a unit: at settlement the escrow is divided exactly into
the verifier fee, the creator's share, the protocol fee and the refund side, and `liabilities`
tracks every unit it holds. The invariant tests in [`test/Invariant.t.sol`](../test/Invariant.t.sol)
check that it holds exactly what it owes.

## Accounts and assets

- **Nothing transfers.** Bond tokens and records can't be moved, so a bond's sides can't be sold or
  reassigned. Payouts go only to the account they were credited to: an account that has lost its
  key can't be paid anywhere else, and its balance stays in the registry.
- **No rescue.** None of the contracts can return tokens sent to it outside the normal calls. Tokens
  sent straight to the registry or the vault stay there for good. A council forwards whatever it
  holds in an asset to its beneficiary.
- **Plain ERC-20s only.** Settlement moves exact amounts, so a token that charges a fee on transfer
  or rebases would leave its bonds unable to settle. The owner lists only plain tokens.
- **Issuer controls.** If an asset's issuer can pause transfers or freeze accounts, those controls
  apply here too. A paused asset blocks withdrawals, and blocks the settlement of bonds that pay
  holders, until it is unpaused. The registry has no way around them.

## Fee splits

A split pledges only the fees that reach it and are settled before the bond's deadline. The fee
source decides who receives fees and who may redirect them; the split can't redirect them while the
bond is open, but if the source lets anyone other than the current recipient change the recipient,
the pledge holds only as long as that party leaves it in place. Fees still owed by the source, or
held in the split unsettled when the deadline passes, go to the creator in full.

## The chain

Robinhood Chain is a rollup with a single sequencer, which orders transactions and sets
`block.timestamp`.

- Every window in these contracts is measured in `block.timestamp`. A transaction delayed or left
  out by the sequencer near the end of a window can miss it. Windows are at least one hour; don't
  leave a ruling or an appeal to the last minutes.
- `block.number` on this chain returns an estimate of the parent chain's block number, not the
  rollup's own block. None of these contracts read it. Indexers should take block numbers from
  receipts and logs, which carry the rollup's own numbering.
- Transactions are confirmed by the sequencer first and settled on the parent chain later. An
  indexer should allow for that before treating an event as final.
- `tokenURI` builds the image on chain. For the longest title and milestone the registry accepts
  it costs about 9.4 million gas in an `eth_call`, which a node with a lower `eth_call` gas cap
  will refuse.
