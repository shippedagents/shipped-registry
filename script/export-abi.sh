#!/usr/bin/env bash
# Writes the ABI of every deployed contract to abi/, one JSON array per contract. Run after
# `forge build`.
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p abi
for fq in $(jq -r '[.contracts[].contract] | unique[]' deployments/robinhood-mainnet.json); do
  name="${fq##*:}"
  jq '.abi' "out/$(basename "${fq%%:*}")/$name.json" >"abi/$name.json"
done
