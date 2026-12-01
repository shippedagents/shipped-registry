# Shipped bond registry

[![ci](https://github.com/shippedagents/shipped-registry/actions/workflows/ci.yml/badge.svg)](https://github.com/shippedagents/shipped-registry/actions/workflows/ci.yml)

The contracts behind Shipped's delivery bonds and jobs on Robinhood Chain.

A bond locks money in escrow behind a dated, public promise. The creator writes the milestone, sets the deadline and names who judges delivery. If the work ships, the money goes back to the creator. If it misses, the money goes to the other side: a project's holders, or one named address. A job is a bond that a worker opens and a client funds: the reviewer's acceptance pays the worker, and a rejection, the worker giving the job up or a reviewer silent past its window refunds the client. Every settled bond mints a record to its creator that can't be transferred, so a wallet carries the history of the promises it made.

Creators post bonds through the Shipped app at [app.shipped.bond](https://app.shipped.bond). [Shipped Agents](https://github.com/shippedagents/shipped-agents), in pre-release, is built to pay for agent work through jobs on this registry. Any contract or off-chain client can open, fund, judge and settle bonds directly; [docs/integration.md](docs/integration.md) shows how.

In the code a bond is called a **deed**, and a holders' payout a **refund**.

## Status

- **Live on Robinhood Chain mainnet** (chain ID 4663) since 18 October 2026. The addresses are below and in [deployments/robinhood-mainnet.json](deployments/robinhood-mainnet.json).
- **Not upgradeable.** There are no proxies and no `delegatecall`. What the owner can still change is listed under [Privileged roles](#privileged-roles). None of it can move a posted bond's escrow or change its terms. The settings that reach bonds already open are where the protocol fee is paid and how bond tokens render. For bonds that refund holders, the vault owner also chooses who publishes the payout and can veto it.
- **Not audited.** The contracts have not been audited.
- **Reproducible.** This repository builds the exact runtime bytecode deployed on mainnet, metadata included. See [Verify the deployment](#verify-the-deployment).

## A bond's life

```mermaid
stateDiagram-v2
    [*] --> Open: create
    Open --> Ruled: rule, ruleInvalid or confirmCheck, on a bond with an appeal panel
    Open --> Settled: rule, ruleInvalid or confirmCheck, on a bond without a panel
    Open --> Settled: concede
    Open --> Settled: settleDefault, once every window has closed unruled
    Ruled --> Appealed: appeal, with the appeal bond
    Ruled --> Settled: finalize, once the appeal window has closed
    Appealed --> Settled: decideAppeal, upholding or overturning
    Appealed --> Settled: finalize, once the panel's window has closed
    Settled --> [*]
    note right of Settled
        Accepted or CheckMet: all to the creator
        Partial: split as ruled
        Rejected or Conceded: all to the refund side
        Invalid or Default: the split fixed at creation
    end note
```

The creator's share is called the remainder and the refund side the reversion. Both are fixed in basis points at settlement and paid into a withdrawable balance. Before the deadline a verifier can only accept; rejections, partial rulings and void rulings wait for the deadline. The full rules, with every window, are in [docs/specification.md](docs/specification.md).

## A job

```mermaid
sequenceDiagram
    autonumber
    participant W as Worker
    participant R as ShippedDeeds
    participant C as Client
    participant V as Reviewer
    W->>R: create(terms, stake)
    Note over W,R: refundTo is the client, verifier is the reviewer, default split 0%
    C->>R: fund(deedId, payment)
    W->>R: postEvidence(deedId, uri, contentHash)
    alt Reviewer accepts, at any time up to the end of its window
        V->>R: rule(deedId, 10000, reason)
        R-->>W: credits payment + stake, less the review fee and the protocol fee
        R-->>V: credits the review fee
    else Reviewer rejects, after the deadline
        V->>R: rule(deedId, 0, reason)
        R-->>C: credits payment + stake, less the review fee
        R-->>V: credits the review fee
    else Reviewer stays silent past its window
        C->>R: settleDefault(deedId), which anyone may call
        R-->>C: credits payment + stake in full
    end
    W->>R: withdraw(asset)
```

A job names no appeal panel, so a ruling settles in the same transaction. Before funding, the client reads the terms back; [docs/integration.md](docs/integration.md) lists what to check.

## Contracts

All on Robinhood Chain mainnet. Every file under [`src/`](src) is byte for byte the source these contracts were compiled from.

| Contract | Purpose | Address | Source |
| --- | --- | --- | --- |
| `ShippedDeeds` | The registry. Holds every bond's escrow and terms, takes rulings and appeals, settles and pays out. ERC-721 "Shipped Deeds" for the two sides of each bond. | [`0xD5Da523ee49CB7Fe855B0C6fa38707190A9D531F`](https://robinhoodchain.blockscout.com/address/0xD5Da523ee49CB7Fe855B0C6fa38707190A9D531F) | [Sourcify](https://repo.sourcify.dev/4663/0xD5Da523ee49CB7Fe855B0C6fa38707190A9D531F) |
| `ShippedRecords` | ERC-721 "Shipped Records": one record per settled bond, minted to its creator, never transferable. | [`0x132E00ff4989A35F704fbE480331FcFeBf8e072C`](https://robinhoodchain.blockscout.com/address/0x132E00ff4989A35F704fbE480331FcFeBf8e072C) | [Sourcify](https://repo.sourcify.dev/4663/0x132E00ff4989A35F704fbE480331FcFeBf8e072C) |
| `RefundVault` | Holds a bond's refund side for a project's holders and pays each claim against a published Merkle root. | [`0x4c4a3A1e86897aC79A5f93B687adD2E65485a782`](https://robinhoodchain.blockscout.com/address/0x4c4a3A1e86897aC79A5f93B687adD2E65485a782) | [Sourcify](https://repo.sourcify.dev/4663/0x4c4a3A1e86897aC79A5f93B687adD2E65485a782) |
| `DeedRenderer` | Draws bond tokens and records as on-chain SVG with JSON metadata. | [`0x8eA90Ae6685754604d46cD9Ec14116e2D11dc775`](https://robinhoodchain.blockscout.com/address/0x8eA90Ae6685754604d46cD9Ec14116e2D11dc775) | [Sourcify](https://repo.sourcify.dev/4663/0x8eA90Ae6685754604d46cD9Ec14116e2D11dc775) |
| `DeedFeeSplitFactory` | Creates the one fee split a bond may have, at an address predictable from the bond's id. | [`0xB42dea9810e4B57697eD6df1eE7e21C3642f9AF7`](https://robinhoodchain.blockscout.com/address/0xB42dea9810e4B57697eD6df1eE7e21C3642f9AF7) | [Sourcify](https://repo.sourcify.dev/4663/0xB42dea9810e4B57697eD6df1eE7e21C3642f9AF7) |
| `DeedFeeSplit` | The implementation every fee split clones. A split pledges a share of an incoming fee stream to its bond until the deadline. | [`0x8C24cbbe72c1405D368027483D0737596D2ebfC3`](https://robinhoodchain.blockscout.com/address/0x8C24cbbe72c1405D368027483D0737596D2ebfC3) | [Sourcify](https://repo.sourcify.dev/4663/0x8C24cbbe72c1405D368027483D0737596D2ebfC3) |
| `StaticCallCheck` | An on-chain check: one view call compared with a threshold, or whether code exists at an address. | [`0x2e7C4F0F2e6079C3B5F7Cd2440308234CBDc537D`](https://robinhoodchain.blockscout.com/address/0x2e7C4F0F2e6079C3B5F7Cd2440308234CBDc537D) | [Sourcify](https://repo.sourcify.dev/4663/0x2e7C4F0F2e6079C3B5F7Cd2440308234CBDc537D) |
| `JobBoardCheck` | An on-chain check met once an external job board, fixed at deployment, has paid the bond's creator for a job delivered after the bond opened. | [`0x1aC4BF964266c7AA8a27026E41adaF413fB26C16`](https://robinhoodchain.blockscout.com/address/0x1aC4BF964266c7AA8a27026E41adaF413fB26C16) | [Sourcify](https://repo.sourcify.dev/4663/0x1aC4BF964266c7AA8a27026E41adaF413fB26C16) |
| `AgentCouncil` (council) | A judge of three agent keys that rules when two agree. A bond can name it as verifier, backup verifier or appeal panel. | [`0x71b3F054cfc653d1BA6433b8EF6a5627fA5692db`](https://robinhoodchain.blockscout.com/address/0x71b3F054cfc653d1BA6433b8EF6a5627fA5692db) | [Sourcify](https://repo.sourcify.dev/4663/0x71b3F054cfc653d1BA6433b8EF6a5627fA5692db) |
| `AgentCouncil` (appeal council) | A second council with its own three keys, for bonds that name it as their appeal panel. | [`0xC0519205a4B96e33D92caFa63d8FEfe99d939B49`](https://robinhoodchain.blockscout.com/address/0xC0519205a4B96e33D92caFa63d8FEfe99d939B49) | [Sourcify](https://repo.sourcify.dev/4663/0xC0519205a4B96e33D92caFa63d8FEfe99d939B49) |
| `LedgerTreasury` | The registry's treasury. Pays out a settled bond's protocol fee when anyone calls `pay`: half to the holder of that bond's page in the Shipped Ledger collection, the rest to the owner. | [`0xEB0212F3d09F7304e8E1eF140F654b11E0c37B3c`](https://robinhoodchain.blockscout.com/address/0xEB0212F3d09F7304e8E1eF140F654b11E0c37B3c) | [Sourcify](https://repo.sourcify.dev/4663/0xEB0212F3d09F7304e8E1eF140F654b11E0c37B3c) |

Earlier versions of the renderer (`0x96ea539D97665E30DBE0997C16445C940F599117`) and of the treasury (`0xc6433Ac2EFCeDac422a9e96168cD6898893a36aa`) were replaced on 3 November 2026. Their sources are verified on Sourcify, and the deployment record keeps their code hashes, which the verification script compares with the chain. Before that treasury, from 18 to 20 October 2026, the owner multisig was the treasury. The first bond settled on 4 November 2026, so neither earlier treasury ever received a fee. Creation blocks, transactions and code hashes for every contract are in the [deployment record](deployments/robinhood-mainnet.json).

Bond assets allowed today: WETH `0x0Bd7D308f8E1639FAb988df18A8011f41EAcAD73`, USDG `0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168` and SHIPPED `0xCdF2aD9e12D599640321372499768eCA4C4C0000`. Read the list live with `assetAllowed(address)`.

## Privileged roles

`ShippedDeeds` and `RefundVault` have one owner, `0x9C13c067129881c2F7502C95C47D59C43c24D582`, a 2-of-2 multisig controlled by Shipped. Ownership moves in two steps: the new owner must call `acceptOwnership`. No other contract here has an owner.

**Registry owner** ([`src/ShippedDeeds.sol`](src/ShippedDeeds.sol)) can:

| Power | Function | Reach |
| --- | --- | --- |
| Set the protocol fee | `setFeeBps`, line 427 | Bonds opened afterwards. At most 500 bps (`MAX_FEE_BPS`). Each bond stores its rate at `create` (line 213). |
| Set where the protocol fee is paid | `setTreasury`, line 420 | Every settlement from then on, including bonds already open. The fee is credited to the treasury's withdrawable balance (line 681), so a treasury can never block a settlement. |
| Allow or remove an escrow asset | `setAssetAllowed`, line 437 | Checked only by `create` (line 525). Open bonds in a removed asset keep running and can still be funded. |
| Pause the opening of bonds | `setCreationPaused`, line 443 | Checked only by `create` (line 207). Funding, rulings, appeals, settlement and withdrawals continue. |
| Replace the renderer | `setRenderer`, line 448 | The images and metadata of bond tokens and records. Read only by `tokenURI`; no payout depends on it. |
| Hand over or renounce ownership | `transferOwnership`, `renounceOwnership` (OpenZeppelin `Ownable2Step`) | Renouncing would freeze the five settings above as they stand. |

**Vault owner** ([`src/RefundVault.sol`](src/RefundVault.sol)) can:

| Power | Function | Reach |
| --- | --- | --- |
| Veto a proposed payout root | `veto`, line 160 | During each root's two-day review (`REVIEW_WINDOW`), with no limit on how many roots it vetoes. The pool keeps its publisher, which can propose again. |
| Choose the publisher of future pools | `setPublisher`, line 186 | Pools funded afterwards, which includes the pools of bonds already open that settle later. A pool keeps the publisher it was funded under (line 127). |
| Move a pool to a new publisher | `reassign`, line 196 | When the pool has no root under review or active and its publisher hasn't proposed for 14 days (`REASSIGN_AFTER`), counted from funding if it never proposed. The new publisher's root becomes final after the same two-day review. |
| Hand over ownership | `transferOwnership` | The vault can't be renounced (line 211), so a root can always be vetoed during its review. |

`OwnerCannotPublish` (lines 109, 188 and 204) refuses the owner's own address as publisher. Any other address can be named. A root whose review has ended is final: the owner can't veto it, and the pool can't be reassigned. [Holders' refunds](docs/trust-and-limitations.md#holders-refunds) sets out what this means for holders.

**What nobody can do.** No function moves a bond's escrow except settlement by that bond's own rules (`_settle`, line 660) and withdrawals to the account the escrow was credited to (`_withdraw`, line 763). Once settlement sends a holders' refund to the vault, who receives it is decided by the publisher and the vault owner, as set out above. No function writes a bond's terms after `create` (`_store`, line 593). Only the judges a bond names can rule on it (`rule`, line 254; `ruleInvalid`, line 277; `decideAppeal`, line 370); anyone else can only trigger an outcome its terms already fix, a met check (`confirmCheck`, line 325) or the default split once every window has closed (`settleDefault`, line 340). Bond tokens and records never move once minted (`_update`, line 773 in the registry and line 32 in the records). The councils, the checks, the fee splits, the factory, the renderer and the treasury have no owner and no setters.

**Roles a bond names.** A bond's verifier, backup verifier and appeal panel decide its outcome within the windows its terms set. The two councils are operated by Shipped: Shipped runs all three member keys of each. The publisher, `0x0ab603c8dB97E3D9fc5A66f85485ef6144037452`, proposes the payout root for each holders' refund. [docs/trust-and-limitations.md](docs/trust-and-limitations.md) covers what each of these can and can't do.

## Fees

- **Protocol fee:** 1% (100 bps) for every bond opened so far, taken only from the creator's share at settlement, never from a refund. Each bond keeps the rate it was opened at. Read the current rate with `feeBps()`.
- **Verifier fee:** set in the bond's terms and paid from the escrow before the split, only for a ruling by the verifier or backup verifier that stands. It is capped at 10% of the escrow (`MAX_VERIFIER_SHARE_BPS`), whatever the terms say.
- **Appeal bond:** set in the terms and paid in the bond's asset by whoever appeals. It is returned if the panel overturns the ruling or doesn't answer in time, and paid to the panel if the panel upholds it.

The treasury today is `LedgerTreasury`. Once a bond has settled, anyone can call `pay(deedId)` on it; until someone does, the fee stays in the treasury. It pays half of the bond's protocol fee to whoever holds the bond's page in the Shipped Ledger collection at that moment and the other half to the owner multisig, which also receives the page's half when a bond has no page. A page that hasn't been minted yet holds up the whole fee until it is. The collection (`0x88eFCEeF7e35F5A318a62e9B383705811Db34667`) is an ERC-721 owned by Shipped and kept outside this repository, and its minting has no end date.

## Build and test

You need [Foundry](https://getfoundry.sh) v1.8.1, the version CI runs (`foundryup --install v1.8.1`), and `jq`. Older Foundry releases fail two tests.

```sh
git clone https://github.com/shippedagents/shipped-registry.git
cd shipped-registry
forge build
forge test
```

The build prints three compiler warnings: two for an identifier named `at` in the deployed treasury, which can't change, and one for the `selfdestruct` in a test of code that exists for a single transaction.

Dependencies are vendored in `lib/`, so the build needs no network once the compiler is installed. Every file there is byte-identical to its upstream release: OpenZeppelin Contracts v5.4.0 (`c64a1edb67b6e3f4a15cca8909c9482ad33a02b0`) and forge-std v1.16.2 (`bf647bd6046f2f7da30d0c2bf435e5c76a780c1b`), each with its license. `script/check-vendored.sh` compares each file with those commits, and CI runs it on every commit.

The fork tests in `test/fork/` run the `JobBoardCheck` source against the job board and the registry as they stood at a past mainnet block. The public RPC keeps only recent state, so they need an archive node and CI doesn't run them. They are skipped unless `ROBINHOOD_RPC` points at one:

```sh
ROBINHOOD_RPC=<archive RPC URL> forge test --match-path 'test/fork/*'
```

Against a node without archive state, such as the public RPC, their setup fails with `historical state … is not available`.

## Verify the deployment

The compiler settings in [`foundry.toml`](foundry.toml) (solc 0.8.36, EVM version cancun, optimizer on with 200 runs) are the ones every mainnet contract was built with. The deployment record holds each contract's runtime code hash and the immutable values the chain stores in it.

```sh
script/verify-deployment.sh --rpc https://rpc.mainnet.chain.robinhood.com
```

For each contract the script builds the runtime bytecode, writes in the recorded immutables, and checks that its keccak-256 hash equals the hash of the code read from the chain. The comparison covers the CBOR metadata at the end of the bytecode, which commits to the hash of every source file, so a single changed byte in any source, comments included, fails it. With `--rpc` it first checks that the endpoint serves chain 4663, and it also compares the code of the retired contracts with their recorded hashes. Without `--rpc` it checks the build against the recorded hashes only. CI runs it both ways on every commit, and against the chain once a week as well.

You can compare one contract by hand with the same tools:

```sh
forge build
cast keccak "$(cast code 0x2e7C4F0F2e6079C3B5F7Cd2440308234CBDc537D --rpc-url https://rpc.mainnet.chain.robinhood.com)"
cast keccak "$(jq -r .deployedBytecode.object out/StaticCallCheck.sol/StaticCallCheck.json)"
```

`StaticCallCheck` has no immutables, so the two hashes are equal. Sourcify holds an exact match for every contract in the table, under the links above.

## Documentation

- [docs/specification.md](docs/specification.md): terms, lifecycle, every state and outcome, timing windows, appeals, checks, records, events and errors.
- [docs/integration.md](docs/integration.md): opening, funding, reviewing and settling a job from a contract or an off-chain client.
- [docs/trust-and-limitations.md](docs/trust-and-limitations.md): what each role can do, what happens when nobody rules, rounding, and the chain's own properties.
- [abi/](abi): the ABI of every deployed contract, generated from this build by `script/export-abi.sh`.

## Repository layout

```
src/            deployed contracts, unchanged from the deployment
test/           Foundry tests; mocks/ holds the test tokens, fork/ the mainnet fork tests
abi/            ABI JSON per deployed contract
deployments/    addresses, creation transactions, code hashes and immutables
docs/           specification, integration guide, trust assumptions
script/         verify-deployment.sh, check-vendored.sh and export-abi.sh
lib/            vendored OpenZeppelin Contracts and forge-std
```

## Security

Report vulnerabilities privately, as described in [SECURITY.md](SECURITY.md). The contracts can't be changed, so a confirmed issue leads to disclosure, mitigations in the clients and, where needed, a new deployment.

## License

[MIT](LICENSE). The vendored libraries in `lib/` keep their own licenses.
