#!/usr/bin/env bash
# Run one command on the committed HEAD of a trusted repository, in a fresh container on a box you own.
# Usage: submit.sh --image IMAGE [--base REF] [--timeout MINUTES] [--run-arg DOCKER_ARG]... -- COMMAND [ARG...]
# Exit 0: the command passed. 1: it failed or timed out. 2: no verdict, so report nothing.
set -euo pipefail
umask 077
die() { echo "box: $*" >&2; exit 2; }
# Only the box's own result line changes this, so an error here can never look like a pass or a failed check.
verdict=2 tmp=''
# The push below runs the repository's pre-push hook. A hook that calls this launcher must not start a second run.
[[ -z ${WORKFLOW_KIT_BOX_PUSH:-} ]] || die 'called from the pre-push hook of its own push to the box; make the hook skip that push'
trap 'rm -rf "$tmp" || true; exit "$verdict"' EXIT
tmp=$(mktemp -d)
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

image='' base=origin/main timeout=30 run=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --) shift; break ;;
    --run-arg)
      # One whole --name=value each: a bare word could take the place of the image or the command, and an
      # option with no value could swallow the next one. The launcher's own options cannot be replaced.
      [[ $# -ge 2 && $2 =~ ^--[a-z][a-z0-9-]*=. ]] ||
        die '--run-arg takes one Docker option, written as --name=value (a switch as --name=true)'
      [[ ! $2 =~ ^--(name|entrypoint|workdir|cpus|init|rm|detach|cidfile|pull)= ]] || die "the launcher does not pass ${2%%=*} on"
      run+=("$2"); shift 2 ;;
    --image|--base|--timeout)
      [[ $# -ge 2 ]] || die "$1 needs a value"
      printf -v "${1#--}" '%s' "$2"; shift 2 ;;
    *) die "unknown option: $1" ;;
  esac
done
[[ $# -gt 0 && -n $1 ]] || die 'put the command after --'
[[ $image != -* && $image != *[[:space:]]* ]] && [[ $image == *@sha256:* || $image =~ ^sha256:[0-9a-f]{64}$ ]] ||
  die '--image must be pinned: NAME@sha256:DIGEST, or the sha256:ID of an image built on the box'
[[ $timeout =~ ^[1-9][0-9]{0,2}$ ]] || die '--timeout is whole minutes, 1 to 999'

config=${WORKFLOW_KIT_BOX:-$HOME/.config/workflow-kit/box.json}
[[ -f $config ]] || die "missing $config (see box/README.md)"
setting() { python3 -I -c 'import json,sys; v = json.load(open(sys.argv[1])).get(sys.argv[2], sys.argv[3]); print(v if type(v) in (str, int) else "")' "$config" "$@"; }
host=$(setting host '')
slots=$(setting slots 1)
[[ $host =~ ^[A-Za-z0-9][A-Za-z0-9@._-]*$ ]] || die "\"host\" in $config must be an SSH host name or alias"
[[ $slots =~ ^[1-9][0-9]?$ ]] || die "\"slots\" in $config is a whole number, 1 to 99"

# A hook, alias or rebase exports GIT_DIR, which would point Git at another repository.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)
cd "$(git rev-parse --show-toplevel)"
changes=$(git status --porcelain --untracked-files=normal)
[[ -z $changes ]] || die 'commit all changes first'
head=$(git rev-parse HEAD)
base_sha=$(git rev-parse --verify --end-of-options "$base^{commit}") || die "unknown base: $base"
merge_base=$(git merge-base "$base_sha" "$head") || die "no shared history with $base"
depth=$((1 + $(git rev-list --count "$head" "$base_sha" "^$merge_base")))
# Worktrees of one repository share a copy on the box. It keeps the last commit it ran, so a push sends only
# what is new since then.
name=$(basename "$(git remote get-url origin 2>/dev/null || pwd)" .git)
name=${name//[^A-Za-z0-9._-]/-}
id=$(python3 -I -c 'import secrets; print(secrets.token_hex(8))')
# The job never sees this value, so it cannot print a result line of its own. The id is in the checkout's path.
key=$(python3 -I -c 'import secrets; print(secrets.token_hex(16))')

# Never wait for a password, and notice within a minute when the box stops answering. No agent or port
# is forwarded, whatever ~/.ssh/config says: a job could use them for as long as it runs.
ssh=(ssh -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=15 -o ServerAliveCountMax=4
  -o ForwardAgent=no -o ClearAllForwardings=yes -o RequestTTY=no -o ControlPath=none)
# The name is expanded on this machine on purpose; it holds only safe characters.
repo=workflow-kit/repos/$name.git
# Created once, under a lock: two submissions that start together must not both initialise the same copy.
# The box's clock stamps the refs, so its sweep of day-old refs does not depend on this machine's clock.
stamp=$("${ssh[@]}" "$host" "umask 077 && mkdir -p workflow-kit/repos && flock workflow-kit/repos sh -c 'test -d $repo || git init -q --bare $repo' &&
  git -C $repo rev-parse --git-dir > /dev/null && date +%s") && [[ $stamp =~ ^[0-9]+$ ]] ||
  die "could not reach $host, or its copy at ~/$repo is damaged (delete that directory on the box)"
refs=refs/kit/run/$stamp-$id
WORKFLOW_KIT_BOX_PUSH=1 GIT_SSH_COMMAND="${ssh[*]}" git push -q --no-recurse-submodules --no-follow-tags "$host:$repo" "+$head:$refs-head" "+$base_sha:$refs-base" ||
  die "could not send the commits to $host (the repository's pre-push hook runs on this push too)"
echo "Running on $host"
# The arguments travel inside the script, quoted by Python (Bash 3.2's %q leaves "~" bare), so no other shell
# on the box reads them. The job is written to a file first: a line cut short by an argument Python could
# not print would otherwise run as a shorter command.
python3 -I -c 'import os, shlex, sys
sys.stdout.buffer.write(os.fsencode(" ".join(["set --", *map(shlex.quote, sys.argv[1:])]) + "\n"))' \
  "$name" "$id" "$key" "$refs" "$head" "$base_sha" "$depth" "$timeout" "$slots" "$image" \
  "${#run[@]}" ${run[@]+"${run[@]}"} "$@" > "$tmp/job" || die 'could not quote the command'
cat "$here/remote.sh" >> "$tmp/job"
"${ssh[@]}" "$host" bash -s < "$tmp/job" | tee "$tmp/log" || true
# The log is bytes: a job may print text that is not UTF-8.
result=$(LC_ALL=C sed -n "s/^kit-box $key \([a-z0-9]\{1,9\}\)\$/\1/p" "$tmp/log" | tail -n 1)
case "$result" in
  0) echo "PASS $head"; verdict=0 ;;
  timeout) echo "TIMEOUT $head" >&2; verdict=1 ;;
  noslot) die "no free slot on $host before the timeout" ;;
  late) die "the timeout passed on $host before the command could start" ;;
  nostart) die 'Docker on the box could not start the container (check the image and each --run-arg)' ;;
  lost) die "$host lost track of the container (Docker restarted, or its client stopped); the job did not finish" ;;
  '' | *[!0-9]*) die "no result from $host: it stopped answering or could not prepare the job, which may still be running" ;;
  *) echo "FAILURE $head (exit $result)" >&2; verdict=1 ;;
esac
