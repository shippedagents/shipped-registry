#!/usr/bin/env bash
# Writes the ABI of every deployed contract to abi/, one JSON array per contract.
#
# Usage: script/export-abi.sh
# Needs forge and jq.
set -euo pipefail

cd "$(dirname "$0")/.."
forge build --skip test --skip script >/dev/null
mkdir -p abi
for fq in $(jq -r '[.contracts[].contract] | unique[]' deployments/robinhood-mainnet.json); do
  name="${fq##*:}"
  abi=$(jq '.abi' "out/$(basename "${fq%%:*}")/$name.json")
  printf '%s\n' "$abi" >"abi/$name.json"
done
