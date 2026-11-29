# Security

These contracts hold other people's money and can't be changed once deployed, so we want to hear
about a vulnerability as early as possible.

## Reporting a vulnerability

Report privately, in either of two ways:

- through GitHub: open the repository's **Security** tab and choose **Report a vulnerability**;
- by email to **contact@shippedagents.com**, with "Security" in the subject.

Don't open a public issue, pull request or discussion about a vulnerability.

Please include:

- the contract and function affected, and the addresses or transaction hashes involved;
- what an attacker could do with it, and what it would cost them;
- how to reproduce it. A Foundry test, against a fork of mainnet or the contracts in this
  repository, is the most useful proof.

Test on a local fork or against your own deployment. If you test on mainnet, use only bonds and
funds that belong to you.

## Scope

In scope: the contracts in [`src/`](src) as deployed on Robinhood Chain mainnet (chain ID 4663),
at the addresses in [deployments/robinhood-mainnet.json](deployments/robinhood-mainnet.json).
That includes the retired renderer and treasury listed there.

Out of scope: the vendored libraries in `lib/` (report those upstream), the test helpers in
`test/`, and issues that need the owner's multisig, a judge a bond names, or the refund publisher
to act against the rules described in [docs/trust-and-limitations.md](docs/trust-and-limitations.md).
Those are trust assumptions, which that page states.

## What a report leads to

We acknowledge every report within five working days and keep you updated at least every two
weeks until it is resolved.

The deployed contracts have no upgrade path, so a vulnerability can't be fixed in place. When we
confirm a report we will:

- protect users through what we control: the Shipped app, API and keeper, the owner's settings
  (for example pausing the opening of new bonds or removing an asset for new bonds), and guidance
  to anyone holding affected bonds;
- deploy fixed contracts where needed. Bonds already open stay under the rules they were opened
  with;
- publish the issue as a GitHub security advisory once users are protected, with credit to you
  unless you ask otherwise.

There is no bug bounty at this time.
