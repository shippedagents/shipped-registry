#!/usr/bin/env bash
# Checks that this repository builds the exact runtime bytecode deployed on Robinhood Chain.
#
# For every contract in the deployment record, the compiled runtime code (metadata included) has
# the recorded immutable values written in and is hashed; the hash must equal the recorded code
# hash. With an RPC URL, the code is also read from the chain and must hash the same.
#
# Usage: script/verify-deployment.sh [--rpc <url>] [deployment record]
# Needs forge, cast and jq.
set -euo pipefail

cd "$(dirname "$0")/.."
rpc=""
record="deployments/robinhood-mainnet.json"
while [ $# -gt 0 ]; do
  case "$1" in
    --rpc) rpc="${2:?--rpc needs a URL}"; shift 2 ;;
    *) record="$1"; shift ;;
  esac
done

forge build --ast --skip test --skip script >/dev/null

failed=0
for key in $(jq -r '.contracts | keys_unsorted[]' "$record"); do
  entry=$(jq -c --arg k "$key" '.contracts[$k]' "$record")
  address=$(jq -r .address <<<"$entry")
  fq=$(jq -r .contract <<<"$entry")
  file=$(basename "${fq%%:*}")
  artifact="out/$file/${fq##*:}.json"

  # Write each recorded immutable into the compiled code at every place the compiler reserved
  # for it. An immutable the record does not name stays zero, and the hash will not match.
  code=$(jq -r --argjson entry "$entry" '
    ([.ast | .. | objects
      | select(.nodeType? == "VariableDeclaration" and .mutability? == "immutable")
      | {key: (.id | tostring), value: .name}] | from_entries) as $names
    | reduce ((.deployedBytecode.immutableReferences // {}) | to_entries[]
        | . as $ref | .value[] | {name: $names[$ref.key], start, length}) as $slot
      (.deployedBytecode.object | ltrimstr("0x");
        ($entry.immutables[$slot.name] // ("0x" + ("0" * ($slot.length * 2))) | ltrimstr("0x")) as $word
        | .[:($slot.start * 2)] + $word + .[(($slot.start + $slot.length) * 2):])
    | "0x" + .' "$artifact")
  built=$(cast keccak "$code")
  expected=$(jq -r .codeHash <<<"$entry")

  status="match"
  [ "$built" = "$expected" ] || status="BUILD DIFFERS"
  if [ -n "$rpc" ] && [ "$status" = "match" ]; then
    onchain=$(cast keccak "$(cast code "$address" --rpc-url "$rpc")")
    [ "$onchain" = "$expected" ] || status="CHAIN DIFFERS"
  fi
  [ "$status" = "match" ] || failed=1
  printf '%-20s %s  %-45s %s\n' "$key" "$address" "$fq" "$status"
done

if [ "$failed" -ne 0 ]; then
  echo "the build does not reproduce the deployment" >&2
  exit 1
fi
if [ -n "$rpc" ]; then
  echo "every contract matches the code on chain"
else
  echo "every contract matches its recorded code hash; pass --rpc <url> to compare with the chain"
fi
