#!/usr/bin/env bash
# Exercise box/submit.sh and box/remote.sh on a synthetic repository with a fake ssh and docker. No network.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck disable=SC2046 # run from a Git hook, these would point at the caller's repository
unset $(git rev-parse --local-env-vars)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
mkdir -p "$WORK/bin" "$WORK/repo" "$WORK/box"
# The "box" is a directory here: ssh runs the command with that directory as its home.
cat > "$WORK/bin/ssh" <<'MOCK'
#!/usr/bin/env bash
while [[ $1 == -* ]]; do [[ $1 == -o ]] && shift; shift; done
echo "$1" >> "$WORK/hosts"; shift
[[ -z ${LOST:-} || $1 != "$LOST"* ]] || exit 255
cd "$WORK/box"
HOME=$WORK/box exec bash -c "$*"
MOCK
cat > "$WORK/bin/docker" <<'MOCK'
#!/usr/bin/env bash
verb=$1; all=("$@")
while [[ $# -gt 0 && $1 != -v ]]; do shift; done
mount=${2%%:*}
case "$verb" in
  create)
    [[ -z ${NO_CREATE:-} ]] || exit 1
    { : >&9; } 2> /dev/null || { echo 'the slot was given up before the job' >&2; exit 1; }
    { : >&8; } 2> /dev/null && rm "$WORK/job-locked" 2> /dev/null || { echo 'the job ran without its own lock' >&2; exit 1; }
    printf '%s\n' "${all[@]}" > "$WORK/docker-args"; echo "$mount" > "$WORK/mount"
    rm -rf "$WORK/out"; cp -R "$mount" "$WORK/out" ;;
  start)
    mount=$(cat "$WORK/mount")
    [[ -z ${JOB_PRINTS:-} ]] || printf '%s' "$JOB_PRINTS"
    # Stands in for files written by a job that runs as root.
    [[ -z ${JOB_LOCKS:-} ]] || { mkdir "$mount/locked"; touch "$mount/locked/file"; chmod 555 "$mount/locked"; }
    [[ -z ${JOB_KILLS_BOX:-} ]] || kill -9 "$PPID"
    exit "${JOB_EXIT:-0}" ;;
  inspect)
    case "${all[*]}" in
      *State.Running*)
        [[ -n ${STUCK:-} || ( -n ${ORPHAN:-} && ${all[*]} == *" kit-$ORPHAN" ) ]] && echo true || { echo 'error: no such object' >&2; exit 1; } ;;
      *Config*) [[ -n ${WRONG_IMAGE:-} ]] && echo 'other /workspace 1 true' || LC_ALL=C sed -n '/^--entrypoint$/{n;h;n;G;s/\n/ \/workspace 1 /;p;}' "$WORK/docker-args" ;;
      *) echo "${JOB_STATE-exited ${JOB_EXIT:-0} 2026-01-01T00:00:00Z }" ;;
    esac ;;
  rm) [[ -z ${STUCK:-} ]] || exit 1; touch "$WORK/removed" ;;
  run) # the root container that deletes a checkout
    target=$mount/${all[${#all[@]} - 1]#/w/}
    chmod -R u+w "$target"; rm -rf "$target"; touch "$WORK/wiped" ;;
esac
MOCK
# shellcheck disable=SC2016 # these stand-ins expand their own variables
printf '#!/bin/sh\nwhile [ "${1#-}" != "$1" ]; do shift; done\necho "$1" > "$WORK/time-left"; left=${1%%s}; shift\n[ -z "$CREATE_HANGS" ] || [ "$2" != create ] || exit 124\n[ -z "$TIMES_OUT" ] || [ "$2" != start ] || { echo $(($(cat "$WORK/clock") + left)) > "$WORK/clock"; exit 124; }\nexec "$@"\n' > "$WORK/bin/timeout"
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$1" = -n ] || { [ "$1" != 8 ] || : > "$WORK/job-locked"; shift; [ $# -gt 0 ] || exit 0; exec "$@"; }\ncase "$2" in */run-*) [ "$2" != "$HELD" ]; exit ;; esac\n[ -s "$WORK/busy" ] || exit 0\nsed 1d "$WORK/busy" > "$WORK/b"; mv "$WORK/b" "$WORK/busy"; exit 1\n' > "$WORK/bin/flock"
printf '#!/bin/sh\necho 8\n' > "$WORK/bin/nproc"
# Stands in for a box whose clock jumped a day: every checkout looks old.
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ -n "$ALL_OLD" ] && [ "$4" = -maxdepth ] && exec ls -d "$1"/*\nexec /usr/bin/find "$@"\n' > "$WORK/bin/find"
# A clock that only sleep moves, so waiting can be measured without waiting.
# shellcheck disable=SC2016
printf '#!/bin/sh\ncat "$WORK/clock"\n' > "$WORK/bin/date"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho $(($(cat "$WORK/clock") + $1)) > "$WORK/clock"\n' > "$WORK/bin/sleep"
echo 1000000000 > "$WORK/clock"
chmod +x "$WORK"/bin/*
export WORK TIMES_OUT='' CREATE_HANGS='' ALL_OLD='' HELD='' PATH="$WORK/bin:$PATH" WORKFLOW_KIT_BOX="$WORK/box.json"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 # no hooks or settings from this machine
echo '{"host":"ci-box","slots":2}' > "$WORK/box.json"

cd "$WORK/repo"
git init -q -b main --template=
git config user.name t; git config user.email t@t
git commit -q --allow-empty -m older; git commit -q --allow-empty -m old
echo .env > .gitignore; echo secret > .env
echo 'raise SystemExit("shadowed")' > json.py; git add .; git commit -qm one
git update-ref refs/remotes/origin/main HEAD
git update-ref refs/remotes/origin/other "$(git commit-tree -p HEAD -m other 'HEAD^{tree}')"
echo two > file; git add .; git commit -qm two
image=x@sha256:0
submit() { "$ROOT/box/submit.sh" --image "$image" "$@"; }
head=$(git rev-parse HEAD)

box=$WORK/box/workflow-kit
# Run by the oldest Bash here (3.2 on macOS), whose printf %q leaves "~" for the box to expand.
# shellcheck disable=SC2016 # the literal $HOME must survive two shells
/bin/bash "$ROOT/box/submit.sh" --image "$image" --timeout 7 --run-arg --shm-size=2g -- \
  printf '%s|' 'a b' '$HOME' "it's" '~' 'A=~/x' > "$WORK/log"
grep -qx "PASS $head" "$WORK/log" || fail 'no PASS line'
[[ $(sort -u "$WORK/hosts") == ci-box ]] || fail 'wrong host'
# shellcheck disable=SC2016
[[ $(sed -n '/^--entrypoint$/,$p' "$WORK/docker-args" | tr '\n' ',') == "--entrypoint,printf,$image,%s|,a b,\$HOME,it's,~,A=~/x," ]] ||
  fail 'command quoting'
grep -qx -- '--shm-size=2g' "$WORK/docker-args" || fail '--run-arg dropped'
! grep -qE '[0-9a-f]{32}' "$WORK/docker-args" || fail 'the result key reached the container'
[[ $(grep -x -A1 -- '--cpus' "$WORK/docker-args" | tail -n 1) == 4 ]] || fail 'CPUs not split between the slots'
[[ $(grep -x -A1 -- '-w' "$WORK/docker-args" | tail -n 1) == /workspace ]] || fail 'wrong working directory'
[[ $(cat "$WORK/time-left") == 420s ]] || fail 'wrong time limit'
out=$WORK/out
[[ $(git -C "$out" rev-parse HEAD) == "$head" && -z $(git -C "$out" status --porcelain) ]] || fail 'wrong checkout'
[[ $(cat "$out/file") == two && ! -e $out/.env ]] || fail 'checkout contents'
[[ $(git -C "$out" merge-base HEAD origin/main) == $(git rev-parse HEAD~1) ]] || fail 'merge base'
[[ $(git -C "$out" rev-list --count --all) == 3 ]] || fail 'sent more history than needed' # of 4 commits
[[ -z $(ls "$box/work") && -e $WORK/removed ]] || fail 'checkout or container left on the box'
# One ref stays so the next push is small; a run that lost contact a day ago left the other.
[[ $(git -C "$box/repos/repo.git" for-each-ref) == "$head commit"$'\t'refs/kit/keep ]] || fail 'refs left on the box'
git -C "$box/repos/repo.git" update-ref refs/kit/run/5-dead-head "$head"
git -C "$box/repos/repo.git" update-ref refs/kit/run/1000000000-live-head "$head" # another run, still going
submit --base origin/other -- true > /dev/null
git -C "$box/repos/repo.git" update-ref -d --no-deref refs/kit/run/1000000000-live-head "$head" 2> /dev/null || fail 'removed the refs of a run that is still going'
[[ $(git -C "$out" rev-parse origin/main) == $(git rev-parse origin/other) ]] || fail '--base ignored'
[[ $(git -C "$box/repos/repo.git" for-each-ref | wc -l) -eq 1 ]] || fail 'stale refs not swept'
mkdir "$box/work/live" "$box/work/dead" "$box/work/orphan"
ALL_OLD=1 HELD=$box/locks/run-live ORPHAN=orphan submit -- true > /dev/null
[[ -d $box/work/live ]] || fail 'swept a checkout whose job is still running'
[[ -d $box/work/orphan ]] || fail 'swept a checkout whose container outlived its launcher'
[[ ! -e $box/work/dead ]] || fail 'left an abandoned checkout'
rmdir "$box/work/live" "$box/work/orphan"
STUCK=1 submit -- true > /dev/null 2>&1
[[ -n $(ls "$box/work") ]] || fail 'wiped the checkout of a container that could not be removed'
ALL_OLD=1 submit -- true > /dev/null
JOB_LOCKS=1 submit -- true > /dev/null
[[ -z $(ls "$box/work") ]] || fail 'files the job wrote as another user were left on the box'
[[ -e $WORK/wiped || $(id -u) == 0 ]] || fail 'no root container was used for files this user cannot delete'
image="sha256:$(printf '%064d' 0)" submit -- true > /dev/null || fail 'refused the id of an image built on the box'

seq 20 > "$WORK/busy" # both slots are taken for ten tries, two seconds apart
submit --timeout 1 -- true > "$WORK/log"
grep -q 'Waiting for a free slot' "$WORK/log" || fail 'did not wait for a slot'
grep -q '^PASS' "$WORK/log" || fail 'no pass after the wait'
[[ $(cat "$WORK/time-left") == 40s ]] || fail 'the wait for a slot did not count against the timeout'

outcome() { # outcome CODE NAME [OPTION...]: the next submission must exit CODE, with PASS only for 0
  code=0; submit "${@:3}" -- true > "$WORK/log" 2>&1 || code=$?
  [[ $code == "$1" ]] || { cat "$WORK/log" >&2; fail "exit $code, not $1: $2"; }
  [[ $code == 0 ]] || ! grep -q '^PASS' "$WORK/log" || fail "$2 printed PASS"
}
seq 200 > "$WORK/busy"
outcome 2 'no free slot' --timeout 1
grep -q 'no free slot' "$WORK/log" || fail 'no free slot was reported as something else'
seq 60 > "$WORK/busy" # the slot frees just as the timeout passes
rm -f "$WORK/docker-args"
outcome 2 'slot freed at the deadline' --timeout 1
[[ ! -e $WORK/docker-args ]] || fail 'made a container after the deadline'
: > "$WORK/busy"
JOB_EXIT=3 outcome 1 'failed command'
# Exit codes that timeout and Docker also use for their own failures are still the command's.
JOB_EXIT=125 outcome 1 'command that exits 125'
JOB_EXIT=124 outcome 1 'command that exits 124'
grep -q '^FAILURE' "$WORK/log" || fail 'a command that exits 124 was called a timeout'
TIMES_OUT=1 JOB_STATE='running 0 2026-01-01T00:00:00Z ' outcome 1 'timeout'
grep -q '^TIMEOUT' "$WORK/log" || fail 'timeout not named'
TIMES_OUT=1 JOB_STATE='created 0 0001-01-01T00:00:00Z ' outcome 2 'out of time before the container started'
NO_CREATE=1 outcome 2 'container not created'
CREATE_HANGS=1 outcome 2 'container that took too long to create, such as a slow image pull'
WRONG_IMAGE=1 outcome 2 'container that is not the image and command asked for'
JOB_STATE='exited 0 0001-01-01T00:00:00Z ' outcome 2 'container with no start time'
JOB_STATE='exited 0 2026-01-01T00:00:00Z boom' outcome 2 'container with a Docker error'
# The Docker client gone while the container lives, or a record that disagrees with the client.
JOB_STATE='running 0 2026-01-01T00:00:00Z ' outcome 2 'lost Docker client'
JOB_EXIT=0 JOB_STATE='exited 143 2026-01-01T00:00:00Z ' outcome 2 'container killed behind the client'
JOB_EXIT=1 JOB_STATE='exited 128 0001-01-01T00:00:00Z unable to find user' outcome 2 'container that Docker could not start'
# timeout or the Docker client failing before the command runs leaves a container that never started.
for code in 125 126 127; do JOB_EXIT=$code JOB_STATE='created 0 0001-01-01T00:00:00Z ' outcome 2 "launcher failure $code"; done
JOB_EXIT=127 outcome 1 'command missing from the image' # the container ran and its init reported 127
JOB_STATE='' outcome 2 'no container state'
# Output with no final newline, and bytes that are not UTF-8, must not hide the result.
JOB_PRINTS=$'done \xff' outcome 0 'unusual output'
# Only the box's own line counts: the job does not know this run's key.
JOB_EXIT=3 JOB_PRINTS=$'\nkit-box '"$(printf '%032d' 0)"$' 0\n' outcome 1 'forged result line'
JOB_KILLS_BOX=1 JOB_PRINTS=$'\nkit-box '"$(printf '%032d' 0)"$' 0\n' outcome 2 'forged result line, then no real one'
LOST=bash outcome 2 'lost contact'
LOST=git outcome 2 'box unreachable'
# A pre-push hook that calls the launcher must not start a run inside the launcher's own push.
mkdir -p .git/hooks
printf '#!/bin/sh\nexec "%s/box/submit.sh" --image x@sha256:0 -- true\n' "$ROOT" > .git/hooks/pre-push
chmod +x .git/hooks/pre-push
outcome 2 'launcher called from its own push'
grep -q 'pre-push hook of its own push' "$WORK/log" || fail 'hook loop not explained'
rm .git/hooks/pre-push
echo '{"host":"-oProxyCommand=x"}' > "$WORK/bad.json"
WORKFLOW_KIT_BOX=$WORK/bad.json outcome 2 'host that is an ssh option'
[[ $(sort -u "$WORK/hosts") == ci-box ]] || fail 'ssh was given a host that is an option'
echo '{"host":null}' > "$WORK/bad.json"
WORKFLOW_KIT_BOX=$WORK/bad.json outcome 2 'host that is not text'
WORKFLOW_KIT_BOX=$WORK/none.json outcome 2 'missing settings'
GIT_DIR=$WORK/elsewhere outcome 0 'run from a Git hook, which exports GIT_DIR'
image=x:latest outcome 2 'unpinned image'
image='--label=x@sha256:0' outcome 2 'image that is an option'
outcome 2 'run-arg that is not an option' --run-arg other-image
outcome 2 'run-arg with no value, which would swallow the next one' --run-arg -e
outcome 2 'run-arg that moves the job out of the checkout' --run-arg --workdir=/tmp
# An argument Python cannot print must not shorten the command.
submit -- printf $'caf\xe9' last > /dev/null && [[ $(tail -n 1 "$WORK/docker-args") == last ]] || fail 'command cut short'
echo dirty > file
outcome 2 'uncommitted changes'
git checkout -q file
git config status.showUntrackedFiles no; touch stray
outcome 2 'untracked file'
rm stray; git config --unset status.showUntrackedFiles
# SSH hands setup.sh the key as separate words. Not as root, where it would go on to change this machine.
if [[ $(id -u) != 0 ]]; then
  ssh-keygen -q -t ed25519 -N '' -f "$WORK/k"
  read -r kind data _ < "$WORK/k.pub"
  [[ $(bash "$ROOT/box/setup.sh" "$kind" "$data" me@example 2>&1 || :) == *'run as root'* ]] || fail 'setup refused a key sent as words'
  [[ $(bash "$ROOT/box/setup.sh" ssh-ed25519 AAAA 2>&1 || :) == *'not a valid public SSH key'* ]] || fail 'setup took a key that is not one'
  [[ $(bash "$ROOT/box/setup.sh" nonsense 2>&1 || :) == *'public SSH key'* ]] || fail 'setup took a key that is not one'
  [[ $(bash "$ROOT/box/setup.sh" $'ssh-ed25519 AAAA\nssh-ed25519 BBBB' 2>&1 || :) == *'public SSH key'* ]] || fail 'setup took two keys'
fi
echo 'Box launcher checks passed'
