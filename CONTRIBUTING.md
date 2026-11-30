# Contributing

Thanks for taking the time to improve the registry. Read this before opening a pull request.

## The deployed source doesn't change

Every file in `src/` is the exact source of a contract on Robinhood Chain mainnet. Changing a single
byte, a comment included, would make the repository disagree with the chain, so pull requests that
edit `src/`, `lib/` or the compiler settings in `foundry.toml` won't be merged. A fix to deployed
behavior means new contracts; open an issue to discuss it first, or follow
[SECURITY.md](SECURITY.md) if it is a vulnerability. A few comments in `src/` refer to files
outside this repository; they stay as deployed.

Contributions are welcome everywhere else: tests, documentation, the scripts, CI and examples.

## Before you open a pull request

You need [Foundry](https://getfoundry.sh) v1.8.1 and `jq`.

```sh
forge fmt --check
forge build
forge test
script/verify-deployment.sh --rpc https://rpc.mainnet.chain.robinhood.com
script/check-vendored.sh
script/export-abi.sh && git diff --exit-code abi
```

CI runs the same checks. `forge fmt` skips `src/` on purpose.

- Keep each pull request to one change, with a test when it changes behavior a test can see.
- Write commit messages in the imperative, lowercase, and short: `test: cover a lapsed check mark`.
- Documentation states what the code does. Check every statement against the source.

## Reporting bugs

Open an issue with the contract, the function, what you expected and what happened, and a
transaction hash or a failing test if you have one. Report vulnerabilities privately, as described
in [SECURITY.md](SECURITY.md).

## License

By contributing you agree that your contributions are licensed under the [MIT License](LICENSE).
