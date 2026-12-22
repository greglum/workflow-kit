#!/usr/bin/env bash
# Run one command on the committed HEAD of a trusted repository in Google Cloud Build.
# Usage: submit.sh --image IMAGE [--base REF] [--timeout MINUTES] [--machine TYPE] -- COMMAND [ARG...]
# Exit 0: the command passed. 1: it failed or timed out. 2: no verdict, so report nothing.
set -euo pipefail
umask 077
die() { echo "cloud-build: $*" >&2; exit 2; }
# Only a verified build changes this, so an error here can never look like a pass or a failed check.
verdict=2 tmp=''
trap 'rm -rf "$tmp" || true; exit "$verdict"' EXIT
tmp=$(mktemp -d)
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

image='' base=origin/main timeout=30 machine=E2_STANDARD_2
while [[ $# -gt 0 ]]; do
  case "$1" in
    --) shift; break ;;
    --image|--base|--timeout|--machine)
      [[ $# -ge 2 ]] || die "$1 needs a value"
      printf -v "${1#--}" '%s' "$2"; shift 2 ;;
    *) die "unknown option: $1" ;;
  esac
done
[[ $# -gt 0 ]] || die 'put the command after --'
[[ $image == *@sha256:* ]] || die '--image must be pinned by digest'
[[ $timeout =~ ^[1-9][0-9]{0,2}$ ]] || die '--timeout is whole minutes, 1 to 999'

config=${WORKFLOW_KIT_CLOUD_BUILD:-$HOME/.config/workflow-kit/cloud-build.json}
[[ -f $config ]] || die "missing $config (see cloud-build/README.md)"
setting() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$config" "$1"; }
project=$(setting project)
region=$(setting region)
bucket=$(setting bucket)

# A hook, alias or rebase exports GIT_DIR, which would send the copy below into the caller's repository.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)
cd "$(git rev-parse --show-toplevel)"
changes=$(git status --porcelain)
[[ -z $changes ]] || die 'commit all changes first'
head=$(git rev-parse HEAD)
base_sha=$(git rev-parse --verify --end-of-options "$base^{commit}") || die "unknown base: $base"
merge_base=$(git merge-base "$base_sha" "$head") || die "no shared history with $base"

export CLOUDSDK_CORE_DISABLE_PROMPTS=1
gcloud storage buckets describe "gs://$bucket" --raw --format=json > "$tmp/bucket.json"
gcloud builds list --project="$project" --region="$region" \
  --filter="createTime>=$(date -u +%Y-%m-01T00:00:00Z)" --limit=unlimited --format=json > "$tmp/builds.json"
mkdir "$tmp/source"
python3 -I "$here/plan.py" "$config" "$tmp" "$image" "$timeout" "$machine" "$head" "$@"

# Copy only the needed commits into a new repository: no ignored files, hooks or Git settings.
GIT_DEFAULT_REF_FORMAT=files git init --quiet --template= "$tmp/repo"
depth=$((1 + $(git rev-list --count "$head" "$base_sha" "^$merge_base")))
git -C "$tmp/repo" fetch -q --depth="$depth" --no-tags "$PWD" \
  "$head:refs/heads/candidate" "$base_sha:refs/remotes/origin/main"
[[ $(git -C "$tmp/repo" merge-base "$base_sha" "$head") == "$merge_base" ]] || die 'incomplete history'
files=(.git/objects .git/refs .git/HEAD)
[[ ! -f $tmp/repo/.git/shallow ]] || files+=(.git/shallow)
COPYFILE_DISABLE=1 tar -cf "$tmp/source/checkout.tar" -C "$tmp/repo" "${files[@]}"

# Detach, so closing this terminal does not cancel the build.
id=$(gcloud builds submit "$tmp/source" --project="$project" --region="$region" --async \
  --config="$tmp/build.json" --timeout="$((timeout * 60))s" --gcs-source-staging-dir="gs://$bucket/source" --format='value(id)')
[[ -n $id ]] || die 'no build id returned'
echo "Build $id: https://console.cloud.google.com/cloud-build/builds;region=$region/$id?project=$project"
misses=0
while :; do
  if gcloud builds describe "$id" --project="$project" --region="$region" --format=json > "$tmp/record.json" \
    && status=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["status"])' "$tmp/record.json"); then
    misses=0
  else
    misses=$((misses + 1)); status=UNKNOWN
    [[ $misses -lt 5 ]] || die "lost contact with build $id; it may still be running"
  fi
  case "$status" in
    QUEUED|PENDING|WORKING|UNKNOWN) sleep "${CLOUD_BUILD_POLL_SECONDS:-10}" ;;
    *) break ;;
  esac
done
result=$(python3 -I "$here/verify.py" "$tmp/build.json" "$tmp/record.json") || result=unverified
if [[ $result == passed ]]; then
  echo "PASS $head"
  verdict=0
  exit
fi
echo "$status $head ($result)" >&2
gcloud logging read "log_id(\"cloudbuild\") AND resource.labels.build_id=\"$id\"" \
  --project="$project" --limit=80 --format='value(textPayload)' \
  | awk '{ line[NR] = $0 } END { for (i = NR; i; i--) print line[i] }' >&2 || true
[[ $result != failed ]] || verdict=1
