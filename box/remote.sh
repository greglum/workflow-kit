#!/usr/bin/env bash
# Runs on the box, fed by submit.sh, which puts its arguments on the line above this script.
# Prints "kit-box KEY RESULT" last. RESULT is the command's exit code, or timeout, nostart, noslot, late or lost.
set -euo pipefail
umask 077
# One function, so Bash has read the whole script before any command can read from the same input.
# Its variables are global: the exit trap needs them after it returns.
main() {
  name=$1 id=$2 key=$3 ref=$4 head=$5 base=$6 depth=$7 minutes=$8 slots=$9 image=${10} count=${11}
  shift 11
  command -v docker flock git timeout > /dev/null || { echo 'box: this host lacks docker, flock, git or timeout' >&2; exit 1; }
  run=("${@:1:count}")
  shift "$count"
  root=$HOME/workflow-kit
  bare=$root/repos/$name.git work=$root/work/$id refs=refs/kit/run
  mkdir -p "$root/work" "$root/locks"
  # Held until this script ends, so another job's sweep can tell this checkout is in use.
  exec 8> "$root/locks/run-$id"
  flock 8
  now() { date +%s; }
  # One deadline covers the wait for a slot, the checkout and the command.
  deadline=$(($(now) + minutes * 60))
  result() { printf '\nkit-box %s %s\n' "$key" "$1"; }
  # A job that runs as root leaves files this user cannot delete, so a root container deletes them.
  wipe() {
    rm -rf "$1" 2> /dev/null ||
      timeout 60s docker run --rm --pull=never --user 0 -v "$root/work:/w" --entrypoint rm "$image" -rf "/w/${1##*/}" > /dev/null 2>&1 ||
      echo "box: could not remove $1" >&2
  }
  # True once no container of that name is left. A container can outlive the launcher that held its
  # lock, so a free lock alone does not prove a checkout is unused. No answer from Docker counts as in use.
  gone() {
    local state
    if state=$(docker inspect -f '{{.State.Running}}' "kit-$1" 2>&1); then
      [[ $state == false ]] && docker rm -f "kit-$1" > /dev/null 2>&1
    else
      grep -qi 'no such object' <<< "$state"
    fi
  }
  cleanup() {
    if docker rm -f "kit-$id" > /dev/null 2>&1 || gone "$id"; then
      wipe "$work"
    else
      echo "box: could not remove the container kit-$id, so its checkout stays for a later run to clear" >&2
    fi
    local old stamp
    # A job cut off by a reboot leaves its checkout and refs behind. By change time: a job can set the
    # modification time of its own checkout, and must not make a live one look old.
    # Age alone is not proof, since the clock can jump: a checkout whose job still holds its lock stays.
    find "$root/work" -mindepth 1 -maxdepth 1 -cmin +1440 | while read -r old; do
      flock -n "$root/locks/run-${old##*/}" true || continue
      gone "${old##*/}" || continue
      wipe "$old"
      rm -f "$root/locks/run-${old##*/}"
    done || :
    rm -f "$root/locks/run-$id"
    # One ref stays, so the next push sends only new commits.
    git -C "$bare" update-ref refs/kit/keep "$head" || :
    git -C "$bare" for-each-ref --format='%(refname)' "$refs" | while read -r old; do
      stamp=${old#"$refs/"} stamp=${stamp%%-*}
      if [[ $old == "$ref"-* ]] || { [[ $stamp =~ ^[0-9]+$ ]] && ((stamp < $(now) - 86400)); }; then
        git -C "$bare" update-ref -d "$old"
      fi
    done || :
  }
  trap cleanup EXIT
  # A closed connection ends the script through the trap above.
  trap 'exit 129' HUP INT TERM PIPE

  # Each job holds one slot, so overlapping jobs queue rather than share the CPUs.
  waiting=''
  until for slot in $(seq "$slots"); do exec 9> "$root/locks/$slot"; flock -n 9 && break; done; do
    (($(now) < deadline)) || { result noslot; return; }
    [[ -n $waiting ]] || echo 'Waiting for a free slot'
    waiting=1
    sleep 2
  done
  cpus=$(($(nproc) / slots))

  # A new repository with only the needed commits: no hooks, settings or other branches.
  GIT_DEFAULT_REF_FORMAT=files git init --quiet --template= "$work"
  left=$((deadline - $(now)))
  ((left > 0)) || { result late; return; }
  timeout "${left}s" git -C "$work" fetch -q --depth="$depth" --no-tags "file://$bare" \
    "$ref-head:refs/heads/candidate" "$ref-base:refs/remotes/origin/main"
  left=$((deadline - $(now)))
  ((left > 0)) || { result late; return; }
  timeout "${left}s" git -C "$work" checkout --quiet --detach "$head"
  [[ $(git -C "$work" rev-parse HEAD) == "$head" && $(git -C "$work" rev-parse origin/main) == "$base" ]]
  # The image may run as another user.
  chmod -R a+rwX "$work"

  # Created first, then started, so Docker's own failures and the command's exit code cannot be confused.
  # A pull of the image counts against the deadline too.
  left=$((deadline - $(now)))
  ((left > 0)) || { result late; return; }
  timeout "${left}s" docker create --init --name "kit-$id" --cpus "$((cpus > 0 ? cpus : 1))" \
    -v "$work:/workspace" -w /workspace \
    -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e 'GIT_CONFIG_VALUE_0=*' \
    ${run[@]+"${run[@]}"} --entrypoint "$1" "$image" "${@:2}" > /dev/null || { result nostart; return; }
  # The option values could have displaced the image or the command; run only what was asked for.
  [[ $(docker inspect -f '{{.Config.Image}} {{.Config.WorkingDir}} {{len .Config.Entrypoint}} {{index .Config.Entrypoint 0}}' "kit-$id") == "$image /workspace 1 $1" ]] ||
    { result nostart; return; }
  left=$((deadline - $(now))) rc=0
  ((left > 0)) || { result late; return; }
  timeout --signal=TERM --kill-after=30 "${left}s" docker start -a "kit-$id" || rc=$?
  # A result needs two witnesses that agree: the exit code the Docker client passed on, and Docker's record
  # of a container that started and then exited with that code. Either alone can come from a failure of
  # timeout, of the client or of Docker itself, before or during the command.
  read -r status code started error < <(docker inspect \
    -f '{{.State.Status}} {{.State.ExitCode}} {{.State.StartedAt}} {{.State.Error}}' "kit-$id") || :
  if [[ -n ${error:-} || -z ${started:-} || ${started:-} == 0001-* || ${status:-} == created ]]; then
    result nostart
  elif (($(now) >= deadline)) && [[ ${status:-} == running || $rc == 124 || $rc == 137 ]]; then
    result timeout
  elif [[ ${status:-} == exited && ${code:-} == "$rc" ]]; then
    result "$rc"
  else
    result lost
  fi
}
main "$@" < /dev/null
