#!/usr/bin/env bash
# Install the kit into throwaway fixture repositories and lint what it writes.
# Needs: git, actionlint (or $ACTIONLINT), zizmor.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ACTIONLINT=${ACTIONLINT:-actionlint}
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

fixture() { # fixture NAME FILE...
  dir="$WORK/$1"; shift
  mkdir -p "$dir"
  git -C "$dir" init -q -b main
  for f in "$@"; do mkdir -p "$(dirname "$dir/$f")"; echo "x" > "$dir/$f"; done
  git -C "$dir" add -A
  git -C "$dir" -c user.email=t@t -c user.name=t commit -qm init
  echo "$dir"
}

lint() { # lint DIR: actionlint the kit's stubs (scorecard's cache-mode is newer than actionlint 1.7.12)
  "$ACTIONLINT" -ignore 'unexpected key "cache-mode"' "$1"/.github/workflows/*.yml
  zizmor --offline --config "$1/.github/zizmor.yml" "$1"/.github/workflows "$1/.github/dependabot.yml" >/dev/null
}

expect() { grep -q -- "$2" "$1" || fail "$1 lacks: $2"; }

rust=$(fixture rust Cargo.toml src/main.rs)
"$ROOT/install.sh" --ref v1 "$rust" >/dev/null
expect "$rust/.github/workflows/kit-checks.yml" '"rust"'
expect "$rust/.github/dependabot.yml" 'package-ecosystem: cargo'
expect "$rust/.github/workflows/scorecard.yml" "branches: \['main'\]"
grep -Eq 'workflow-kit/.github/workflows/gemini.yml@[0-9a-f]{40} # v[0-9]+\.[0-9]+\.[0-9]+' "$rust/.github/workflows/kit-ai.yml" \
  || fail "kit-ai.yml is not pinned to a SHA with a version comment"
expect "$rust/.github/workflows/kit-ai.yml" 'auto_review: true'
expect "$rust/.github/workflows/kit-ai.yml" 'ready_for_review'
expect "$rust/.coderabbit.yaml" 'enabled: false'
lint "$rust"

node=$(fixture node package.json index.ts)
"$ROOT/install.sh" --with context-budget "$node" >/dev/null
expect "$node/.github/workflows/kit-checks.yml" '"javascript-typescript"'
expect "$node/.github/dependabot.yml" 'package-ecosystem: npm'
[ "$(grep -c 'default-days: 7' "$node/.github/dependabot.yml")" -ge 2 ] || fail "node dependabot.yml lacks cooldown on all ecosystems"
[ -f "$node/.github/workflows/kit-context-budget.yml" ] || fail "context-budget not installed"
lint "$node"

# A repo with its own CodeQL and Scorecard keeps them; the kit adds neither.
own=$(fixture own pyproject.toml uv.lock app.py)
mkdir -p "$own/.github/workflows"
printf 'on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: github/codeql-action/init@v4\n      - uses: ossf/scorecard-action@v2\n' \
  > "$own/.github/workflows/existing.yml"
git -C "$own" add -A && git -C "$own" -c user.email=t@t -c user.name=t commit -qm wf
"$ROOT/install.sh" "$own" >/dev/null
grep -q 'codeql' "$own/.github/workflows/kit-checks.yml" && fail "codeql job not stripped"
[ -f "$own/.github/workflows/scorecard.yml" ] && fail "scorecard installed over the repo's own"
expect "$own/.github/dependabot.yml" 'package-ecosystem: uv'

# A second run keeps files unless --force.
out=$("$ROOT/install.sh" "$rust")
echo "$out" | grep -q 'keep   .github/workflows/kit-ai.yml' || fail "rerun overwrote without --force"

echo "installer fixtures passed"
