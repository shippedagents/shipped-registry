# Changelog

Deployments of the registry on Robinhood Chain mainnet, chain ID 4663, and the publication of their
source. Deployed contracts never change: each entry adds contracts, and settings changes are made by the owner on chain. Blocks are
the rollup's own block numbers.

## 2026-11-29

- Published the source of every deployed contract, with its tests and a script that reproduces the
  deployed bytecode.

## 2026-11-10

- Deployed `JobBoardCheck` at `0x1aC4BF964266c7AA8a27026E41adaF413fB26C16` (block 110732462).

## 2026-11-03

- Deployed `LedgerTreasury` at `0xEB0212F3d09F7304e8E1eF140F654b11E0c37B3c` (block 105127457) and
  `DeedRenderer` at `0x8eA90Ae6685754604d46cD9Ec14116e2D11dc775` (block 105127586). Both count
  public bonds from deed 2; deed 1 was a test bond.
- In block 105129089 the owner named both on the registry, retiring the previous treasury and
  renderer, and allowed SHIPPED (`0xCdF2aD9e12D599640321372499768eCA4C4C0000`) as an escrow asset.
  No bond had settled before this block, so neither earlier treasury received a fee.

## 2026-10-20

- Deployed the appeal council, `AgentCouncil` at `0xC0519205a4B96e33D92caFa63d8FEfe99d939B49`
  (block 93583630).
- Deployed the first `LedgerTreasury` at `0xc6433Ac2EFCeDac422a9e96168cD6898893a36aa` (block
  93605994), named treasury in block 93606718 in place of the owner multisig. Its `LEDGER` is an
  earlier Shipped Ledger collection, `0x7E1c57052e7AB234Afe0DE400BF894F32388689C`.

## 2026-10-18

- Deployed `RefundVault` (`0x4c4a3A1e86897aC79A5f93B687adD2E65485a782`), `ShippedRecords`
  (`0x132E00ff4989A35F704fbE480331FcFeBf8e072C`), `ShippedDeeds`
  (`0xD5Da523ee49CB7Fe855B0C6fa38707190A9D531F`), the first `DeedRenderer`
  (`0x96ea539D97665E30DBE0997C16445C940F599117`), `DeedFeeSplitFactory`
  (`0xB42dea9810e4B57697eD6df1eE7e21C3642f9AF7`) with its `DeedFeeSplit` implementation
  (`0x8C24cbbe72c1405D368027483D0737596D2ebfC3`), `StaticCallCheck`
  (`0x2e7C4F0F2e6079C3B5F7Cd2440308234CBDc537D`) and the council, `AgentCouncil`
  (`0x71b3F054cfc653d1BA6433b8EF6a5627fA5692db`), in blocks 92149028 to 92149253.
- Protocol fee 100 bps. WETH and USDG allowed as escrow assets. The owner multisig was the treasury
  from deployment.
- Ownership of the registry and the vault passed to the multisig
  `0x9C13c067129881c2F7502C95C47D59C43c24D582` (blocks 92149468 and 92149532).
