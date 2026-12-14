#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
export LEAN_PATH="$build"

toolchain=$(<lean-toolchain)
version=$(lean --version)
echo "$version"
if [[ $version != *"version ${toolchain##*:v},"* ]]; then
  echo "Expected $toolchain" >&2
  exit 1
fi
for name in CoreLac Model CoreBridge Exact Exist Product Profile Weighted Elimination DeepTable Examples; do
  echo "Checking $name"
  lean -DwarningAsError=true -t0 -o "$build/$name.olean" "$name.lean"
done
lean -DwarningAsError=true -t0 Audit.lean > "$build/axioms.txt"
test "$(wc -l < "$build/axioms.txt")" -eq 31
if grep -Ev 'depends on axioms: \[(propext|Quot\.sound|Classical\.choice)(, (propext|Quot\.sound|Classical\.choice))*\]$|does not depend on any axioms$' "$build/axioms.txt"; then
  echo 'Unexpected dependencies' >&2
  exit 1
fi
echo 'OK: audited 31 theorem dependencies.'
