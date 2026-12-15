#!/bin/sh
# Tests for tools/spec-index.sh. Run from the repository root:
#   nice -n 10 sh tools/test/spec_index_test.sh
# The generator runs on a copy of tools, specs, models and docs in a temporary directory
# (SPEC_INDEX_TEST_TMP, default $TMPDIR or /tmp); the real specs and docs are never edited.
set -eu
repo="$(cd "$(dirname "$0")/../.." && pwd)"
base="${SPEC_INDEX_TEST_TMP:-${TMPDIR:-/tmp}}"
work="$(mktemp -d "$base/spec-index-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT
copy="$work/tree"
mkdir -p "$copy/docs"
cp -R "$repo/tools" "$repo/specs" "$repo/models" "$copy/"
cd "$copy"
fails=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1" >&2; fails=$((fails + 1)); }

# 1. Generation is deterministic.
sh tools/spec-index.sh >/dev/null
cp docs/spec-index.md "$work/first.md"
sh tools/spec-index.sh >/dev/null
if cmp -s "$work/first.md" docs/spec-index.md; then pass "deterministic"; else fail "deterministic: two runs differ"; fi

# 2. --check passes right after generation.
if sh tools/spec-index.sh --check >/dev/null 2>&1; then pass "check after generation"; else fail "check after generation"; fi

# 3. The count line equals the number of specs.
n="$(ls specs/*/*.allium | wc -l | tr -d ' ')"
got="$(grep '^Specs: ' docs/spec-index.md | sed 's/^Specs: //')"
if [ "$got" = "$n" ]; then pass "count line $got"; else fail "count line '$got' != $n"; fi

# 4. Negative control: one character changed in the index makes --check fail, and --check does not write.
sed '1s/#/%/' docs/spec-index.md > "$work/edited.md" && mv "$work/edited.md" docs/spec-index.md
before="$(cksum < docs/spec-index.md)"
if sh tools/spec-index.sh --check >/dev/null 2>&1; then fail "check accepted a one-character edit"; else pass "check rejects a one-character edit"; fi
after="$(cksum < docs/spec-index.md)"
if [ "$before" = "$after" ]; then pass "check leaves the file unchanged"; else fail "check modified the file"; fi
sh tools/spec-index.sh >/dev/null

# 5. Negative control: a changed Scope line in a spec makes --check fail.
spec=specs/access/04-identity-access-audit.allium
sed 's/^-- Scope: Who may do what/-- Scope: Whom may do what/' "$spec" > "$work/spec.allium"
if cmp -s "$spec" "$work/spec.allium"; then fail "scope control: substitution did not apply"; fi
mv "$work/spec.allium" "$spec"
if sh tools/spec-index.sh --check >/dev/null 2>&1; then fail "check accepted a changed Scope line"; else pass "check rejects a changed Scope line"; fi
sh tools/spec-index.sh >/dev/null
if sh tools/spec-index.sh --check >/dev/null 2>&1; then pass "check passes after regeneration"; else fail "check after regeneration"; fi

if [ "$fails" -ne 0 ]; then echo "spec_index_test: $fails failure(s)" >&2; exit 1; fi
echo "spec_index_test: all checks pass"
