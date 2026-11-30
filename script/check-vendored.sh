#!/usr/bin/env bash
# Checks that every file in lib/ is byte-identical to the same file in its upstream release.
#
# lib/ keeps part of each release (OpenZeppelin's mocks are left out), so an upstream file that is
# missing here is fine. A file that differs from upstream, or that upstream does not have, fails.
#
# Usage: script/check-vendored.sh
# Needs git and access to github.com.
set -euo pipefail

cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

failed=0
while read -r name repo commit; do
  git init -q "$work/$name"
  git -C "$work/$name" fetch -q --depth 1 "$repo" "$commit"
  git -C "$work/$name" checkout -q FETCH_HEAD
  count=0
  while IFS= read -r -d '' file; do
    count=$((count + 1))
    if ! cmp -s "$file" "$work/$name/${file#lib/"$name"/}"; then
      echo "differs from upstream: $file" >&2
      failed=1
    fi
  done < <(find "lib/$name" -type f -print0)
  printf '%-24s %4d files checked against %s\n' "$name" "$count" "$commit"
done <<'EOF'
openzeppelin-contracts https://github.com/OpenZeppelin/openzeppelin-contracts.git c64a1edb67b6e3f4a15cca8909c9482ad33a02b0
forge-std https://github.com/foundry-rs/forge-std.git bf647bd6046f2f7da30d0c2bf435e5c76a780c1b
EOF

if [ "$failed" -ne 0 ]; then
  echo "lib/ does not match its upstream releases" >&2
  exit 1
fi
echo "every file in lib/ matches its upstream release"
