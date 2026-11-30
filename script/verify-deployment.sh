#!/usr/bin/env bash
# Checks that this repository builds the exact runtime bytecode deployed on Robinhood Chain.
#
# For every contract in the deployment record, the compiled runtime code (metadata included) has
# the recorded immutable values written in and is hashed; the hash must equal the recorded code
# hash. With an RPC URL, the RPC must serve the record's chain, the code is also read from the
# chain and must hash the same, and so must the code of each retired contract in the record.
#
# Usage: script/verify-deployment.sh [--rpc <url>] [deployment record]
# Needs forge, cast and jq.
set -euo pipefail

usage() { sed -n 's/^# Usage: //p' "$0"; }

cd "$(dirname "$0")/.."
rpc=""
record="deployments/robinhood-mainnet.json"
while [ $# -gt 0 ]; do
  case "$1" in
    --rpc) rpc="${2:?--rpc needs a URL}"; shift 2 ;;
    -h | --help) usage; exit 0 ;;
    -*) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
    *) record="$1"; shift ;;
  esac
done

for tool in forge cast jq; do
  if ! command -v "$tool" >/dev/null; then
    echo "$tool not found: install Foundry (https://getfoundry.sh) and jq" >&2
    exit 1
  fi
done
if [ ! -f "$record" ]; then
  echo "no deployment record at $record" >&2
  exit 1
fi

keys=$(jq -r '.contracts // {} | keys_unsorted[]' "$record")
if [ -z "$keys" ]; then
  echo "$record lists no contracts" >&2
  exit 1
fi
if [ -n "$rpc" ]; then
  if ! served=$(cast chain-id --rpc-url "$rpc" 2>/dev/null); then
    echo "can't read a chain ID from $rpc" >&2
    exit 1
  fi
  recorded=$(jq -r .chainId "$record")
  if [ "$served" != "$recorded" ]; then
    echo "the RPC serves chain $served; the record is for chain $recorded" >&2
    exit 1
  fi
fi

forge build --ast --skip test --skip script >/dev/null

failed=0
for key in $keys; do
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
  printf '%-20s %s  %-48s %s\n' "$key" "$address" "$fq" "$status"
done

# The sources of retired contracts are on Sourcify, so only their code on chain is compared with
# the recorded hash.
if [ -n "$rpc" ]; then
  for key in $(jq -r '.retired // {} | keys_unsorted[]' "$record"); do
    entry=$(jq -c --arg k "$key" '.retired[$k]' "$record")
    address=$(jq -r .address <<<"$entry")
    status="match"
    onchain=$(cast keccak "$(cast code "$address" --rpc-url "$rpc")")
    [ "$onchain" = "$(jq -r .codeHash <<<"$entry")" ] || status="CHAIN DIFFERS"
    [ "$status" = "match" ] || failed=1
    printf '%-20s %s  %-48s %s\n' "retired $key" "$address" "$(jq -r .contract <<<"$entry")" "$status"
  done
fi

if [ "$failed" -ne 0 ]; then
  echo "the build, the deployment record and the chain do not all agree" >&2
  exit 1
fi
if [ -n "$rpc" ]; then
  echo "every contract matches the code on chain"
else
  echo "every contract matches its recorded code hash; pass --rpc <url> to compare with the chain"
fi
