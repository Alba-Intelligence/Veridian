#!/bin/sh
# Gate for the Quint files generated from Allium (D-055, D-127).
#
# (a) Every models/generated/*.qnt starts with the marker line.
# (b) No other .qnt (outside models/generated/) contains the marker string.
# (c) Every models/generated/*.qnt equals what its generator writes now, and
#     every file a generator writes is present there. The generators run on a
#     copy of specs/, tools/ and models/ under a temporary directory, so the
#     repository is not written.
#
# Usage: models/generated_check.sh [ROOT]
#   ROOT defaults to this repository; tools/test/generated_check_test.exs passes
#   a copy of the tree with a planted fault.
set -eu
root="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
root="$(cd "$root" && pwd)"
marker='// GENERATED FROM ALLIUM: do not edit'
gen="$root/models/generated"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
status=0
count=0

# (a) the marker is the first line of every generated file
for f in "$gen"/*.qnt; do
  if [ ! -f "$f" ]; then
    echo "generated_check: no .qnt files in $gen"; exit 1
  fi
  count=$((count + 1))
  if [ "$(head -n 1 "$f")" != "$marker" ]; then
    echo "generated_check: $f does not start with the marker line: $marker"
    status=1
  fi
done

# (b) the marker string appears only in generated files
find "$root/models" -name '*.qnt' -not -path "$gen/*" > "$tmp/hand"
while IFS= read -r f; do
  if grep -qF 'GENERATED FROM ALLIUM' "$f"; then
    echo "generated_check: $f contains the marker string but is not in models/generated/"
    status=1
  fi
done < "$tmp/hand"

# (c) regenerate into a copy of the tree and compare
tree="$tmp/tree"
mkdir "$tree"
cp -R "$root/specs" "$root/tools" "$root/models" "$tree/"
rm -rf "$tree/models/generated"
mkdir "$tree/models/generated"

# regen <label> <command...>: run in the copy; a generator failure stops the gate
regen() {
  label="$1"; shift
  if ! (cd "$tree" && "$@") > "$tmp/log" 2>&1; then
    echo "generated_check: generator failed for $label:"
    sed 's/^/  /' "$tmp/log"
    exit 1
  fi
}

regen calculation_graph_types elixir tools/entity_gen/entity_gen.exs \
  --spec specs/calculation/02-calculation-graph.allium \
  --mapping tools/entity_gen/mappings/02-calculation-graph.json \
  --out models/generated/calculation_graph_types.qnt
regen calc_graph_fixed_transitions elixir tools/contract_check/contract_check.exs \
  generate --root "$tree" --mapping tools/contract_check/mappings/calc_graph.json
regen calc_store_fence_transitions elixir tools/contract_check/contract_check.exs \
  generate --root "$tree" --mapping tools/contract_check/mappings/calc_store_fence.json
regen calc_graph_fixed_contracts_02 elixir tools/contract_check/contracts.exs \
  generate --root "$tree" --mapping tools/contract_check/mappings/calc_graph_contracts_02.json
regen calc_graph_fixed_contracts_02b elixir tools/contract_check/contracts.exs \
  generate --root "$tree" --mapping tools/contract_check/mappings/calc_graph_contracts_02b.json
regen calc_store_fence_contracts_02b elixir tools/contract_check/contracts.exs \
  generate --root "$tree" --mapping tools/contract_check/mappings/calc_store_fence_contracts_02b.json
regen calc_graph_fixed_invariants elixir tools/contract_check/invariants.exs \
  generate --root "$tree" --mapping tools/contract_check/mappings/calc_graph_invariants.json

for f in "$gen"/*.qnt; do
  name="$(basename "$f")"
  if [ ! -f "$tree/models/generated/$name" ]; then
    echo "generated_check: $name is not written by any generator"
    status=1
  elif ! cmp -s "$f" "$tree/models/generated/$name"; then
    echo "generated_check: $name is stale: it differs from its generator output (regenerate, do not edit by hand)"
    diff "$tree/models/generated/$name" "$f" | head -n 20 | sed 's/^/  /'
    status=1
  fi
done
for g in "$tree/models/generated"/*.qnt; do
  name="$(basename "$g")"
  if [ ! -f "$gen/$name" ]; then
    echo "generated_check: generator writes $name, which is missing from models/generated/"
    status=1
  fi
done

if [ "$status" -eq 0 ]; then
  echo "generated files: $count, marker ok, fresh"
fi
exit "$status"
