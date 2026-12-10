#!/usr/bin/env bash
# Install greglum/workflow-kit into a repository.
#
#   install.sh [options] [TARGET_DIR]
#
# Options:
#   --ref REF         kit version the stubs call (default: v1)
#   --force           overwrite files the kit installed before
#   --with MODULE     add an optional module: context-budget
#   --without MODULE  skip a module: ai, checks, codeql, scorecard, coderabbit, dependabot, zizmor
#   --dry-run         print what would change, write nothing
#
# Run it from a clone of the kit, or straight from GitHub:
#   bash <(curl -fsSL https://raw.githubusercontent.com/greglum/workflow-kit/v1/install.sh) .
set -euo pipefail

REF=v1
FORCE=0
DRY=0
WITH=" "
WITHOUT=" "
TARGET=.

die() { echo "workflow-kit: $*" >&2; exit 1; }
has() { case "$1" in *" $2 "*) return 0 ;; *) return 1 ;; esac; }

while [ $# -gt 0 ]; do
  case "$1" in
    --ref) REF=${2:?--ref needs a value}; shift 2 ;;
    --force) FORCE=1; shift ;;
    --with) WITH="$WITH${2:?--with needs a module} "; shift 2 ;;
    --without) WITHOUT="$WITHOUT${2:?--without needs a module} "; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    -*) die "unknown option: $1" ;;
    *) TARGET=$1; shift ;;
  esac
done

[ -d "$TARGET" ] || die "no such directory: $TARGET"
TARGET=$(cd "$TARGET" && pwd)
git -C "$TARGET" rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "$TARGET is not a git repository"

# Find the templates: beside this script, or a fresh clone of the requested ref.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)
if [ ! -d "$SRC/templates" ]; then
  SRC=$(mktemp -d)
  trap 'rm -rf "$SRC"' EXIT
  git clone -q --depth 1 --branch "$REF" https://github.com/greglum/workflow-kit "$SRC" \
    || die "could not fetch workflow-kit at $REF"
fi
T="$SRC/templates"

# Pin the stubs to a commit SHA, not a moving tag: CodeQL and zizmor flag tag
# pins, and Dependabot bumps SHA pins that carry a version comment.
KIT_URL=${KIT_URL:-https://github.com/greglum/workflow-kit}
if printf '%s' "$REF" | grep -Eq '^[0-9a-f]{40}$'; then
  PIN="$REF"
else
  TAGS=$(git ls-remote --tags "$KIT_URL" 2>/dev/null) || die "could not list tags at $KIT_URL"
  peeled() { printf '%s\n' "$TAGS" | awk -v r="refs/tags/$1" '$2==r"^{}"{p=$1} $2==r{l=$1} END{print (p?p:l)}'; }
  SHA=$(peeled "$REF")
  [ -n "$SHA" ] || die "no tag $REF at $KIT_URL"
  # Name the pin after the most specific semver tag on that commit (v1 -> v1.2.0).
  VER=$(printf '%s\n' "$TAGS" | awk '{print $2}' | sed -n 's#^refs/tags/\(v[0-9]*\.[0-9]*\.[0-9]*\)$#\1#p' \
    | while read -r t; do [ "$(peeled "$t")" = "$SHA" ] && echo "$t"; done | sort -V | tail -1)
  PIN="$SHA # ${VER:-$REF}"
fi

# Default branch: origin's HEAD, then the current branch, then main.
BRANCH=$(git -C "$TARGET" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || true)
[ -n "$BRANCH" ] || BRANCH=$(git -C "$TARGET" branch --show-current 2>/dev/null || true)
[ -n "$BRANCH" ] || BRANCH=main

# Spread scheduled runs across the hour so repos do not all start at once.
# Name from the origin remote, so a worktree folder name does not leak in.
NAME=$(git -C "$TARGET" remote get-url origin 2>/dev/null | sed -e 's#\.git$##' -e 's#.*[/:]##' || true)
[ -n "$NAME" ] || NAME=$(basename "$(git -C "$TARGET" rev-parse --show-toplevel)")
CRON_MIN=$(( $(printf '%s' "$NAME" | cksum | cut -d' ' -f1) % 60 ))

exists() { [ -n "$(git -C "$TARGET" ls-files -- "$1" 2>/dev/null)" ] || [ -e "$TARGET/$1" ]; }
any() { # any GLOB...: true if a tracked file matches
  [ -n "$(git -C "$TARGET" ls-files -- "$@" 2>/dev/null | sed -n '1p')" ]
}

# Languages for CodeQL (build-mode none) and Dependabot ecosystems.
LANGS='"actions"'
ECOS="github-actions"
if any 'Cargo.toml' '*/Cargo.toml'; then LANGS="$LANGS,\"rust\""; ECOS="$ECOS cargo"; fi
if any 'package.json'; then LANGS="$LANGS,\"javascript-typescript\""; ECOS="$ECOS npm"
elif any '*.ts' '*.js' '*.tsx' '*.mjs'; then LANGS="$LANGS,\"javascript-typescript\""; fi
if any 'pyproject.toml' 'requirements*.txt' 'setup.py'; then
  LANGS="$LANGS,\"python\""
  if any 'uv.lock'; then ECOS="$ECOS uv"; else ECOS="$ECOS pip"; fi
elif any '*.py'; then LANGS="$LANGS,\"python\""; fi
if any 'go.mod'; then LANGS="$LANGS,\"go\""; ECOS="$ECOS gomod"; fi
if any 'Package.swift'; then ECOS="$ECOS swift"; fi
if any 'pom.xml' 'build.gradle' 'build.gradle.kts' '*.java' '*.kt'; then LANGS="$LANGS,\"java-kotlin\""; fi
if any 'Gemfile'; then LANGS="$LANGS,\"ruby\""; ECOS="$ECOS bundler"; fi
LANGS="[$LANGS]"

# Repos that already run CodeQL or Scorecard keep their own workflow.
OWN_CODEQL=0 OWN_SCORECARD=0
for f in "$TARGET"/.github/workflows/*.y*ml; do
  [ -f "$f" ] || continue
  case "$(basename "$f")" in kit-*.yml) continue ;; esac
  grep -q 'github/codeql-action/init' "$f" && OWN_CODEQL=1
  grep -q 'ossf/scorecard-action' "$f" && OWN_SCORECARD=1
done
[ "$OWN_CODEQL" = 1 ] && WITHOUT="${WITHOUT}codeql "

CHANGED=0
put() { # put DEST CONTENT_FILE
  dest="$TARGET/$1"
  if exists "$1" && [ "$FORCE" = 0 ]; then
    echo "  keep   $1 (exists; --force to replace)"; return
  fi
  if [ -f "$dest" ] && cmp -s "$2" "$dest"; then echo "  same   $1"; return; fi
  echo "  write  $1"
  CHANGED=1
  [ "$DRY" = 1 ] && return
  mkdir -p "$(dirname "$dest")"
  cp "$2" "$dest"
}
render() { # render TEMPLATE -> temp file with placeholders filled
  out=$(mktemp)
  sed -e "s|__KIT_REF__|$PIN|g" -e "s#__DEFAULT_BRANCH__#$BRANCH#g" \
      -e "s#__CRON_MIN__#$CRON_MIN#g" -e "s#__CODEQL_LANGUAGES__#$LANGS#g" "$1" > "$out"
  if has "$WITHOUT" codeql; then
    sed -i.bak '/# >>> codeql/,/# <<< codeql/d' "$out"
  else
    sed -i.bak '/# >>> codeql/d;/# <<< codeql/d' "$out"
  fi
  rm -f "$out.bak"
  echo "$out"
}

echo "workflow-kit $REF ($PIN) -> $TARGET (branch $BRANCH)"
echo "  CodeQL languages: $LANGS$(has "$WITHOUT" codeql && echo ' (skipped)')"
echo "  Dependabot ecosystems: $ECOS"

if ! has "$WITHOUT" ai; then
  put .github/workflows/kit-ai.yml "$(render "$T/workflows/kit-ai.yml")"
  put .gemini/commands/kit-invoke.toml "$T/gemini/commands/kit-invoke.toml"
  put .gemini/commands/kit-review.toml "$T/gemini/commands/kit-review.toml"
  put .gemini/commands/kit-triage.toml "$T/gemini/commands/kit-triage.toml"
fi
has "$WITHOUT" checks || put .github/workflows/kit-checks.yml "$(render "$T/workflows/kit-checks.yml")"
if ! has "$WITHOUT" scorecard; then
  if [ "$OWN_SCORECARD" = 1 ]; then echo "  skip   scorecard (repo already runs it)"
  else put .github/workflows/scorecard.yml "$(render "$T/workflows/scorecard.yml")"; fi
fi
has "$WITH" context-budget && put .github/workflows/kit-context-budget.yml "$(render "$T/workflows/kit-context-budget.yml")"
has "$WITHOUT" zizmor || put .github/zizmor.yml "$T/zizmor.yml"
has "$WITHOUT" coderabbit || put .coderabbit.yaml "$T/coderabbit.yaml"

if ! has "$WITHOUT" dependabot; then
  dep=$(mktemp)
  {
    echo "# Installed by greglum/workflow-kit."
    echo "version: 2"
    echo "updates:"
    for eco in $ECOS; do
      echo "  - package-ecosystem: $eco"
      echo "    directory: /"
      echo "    schedule:"
      echo "      interval: weekly"
      echo "    groups:"
      echo "      $eco:"
      echo "        patterns: [\"*\"]"
      echo "    cooldown:"
      echo "      default-days: 7"
    done
  } > "$dep"
  put .github/dependabot.yml "$dep"
fi

if [ "$DRY" = 0 ]; then
  {
    echo "# Written by greglum/workflow-kit install.sh. Rerun the installer to update."
    echo "ref=$REF"
    echo "pin=$PIN"
    echo "branch=$BRANCH"
    echo "codeql=$LANGS"
    echo "ecosystems=$ECOS"
  } > "$TARGET/.github/workflow-kit.env"
fi

echo
echo "Next steps for $NAME:"
if ! has "$WITHOUT" ai; then
  echo "  - Secret (the AI job skips quietly until it exists). Use a key from a Google"
  echo "    Cloud project with no billing account, so it stays on the free tier:"
  echo "      gh secret set GEMINI_API_KEY   # value from: https://aistudio.google.com/apikey"
fi
has "$WITHOUT" coderabbit || echo "  - CodeRabbit (optional, free for public repos): install https://github.com/apps/coderabbitai on selected public repos only, then comment \"@coderabbitai review\" on larger PRs"
echo "  - Commit the files above on a branch and open a PR."
has "$WITHOUT" ai || echo "    After merge, non-draft PRs are auto-reviewed by Gemini; \"@gemini-cli /review\" and \"@gemini-cli <question>\" also work."
[ "$CHANGED" = 1 ] || echo "(no files changed)"
