#!/usr/bin/env bash
# Exercise cloud-build/submit.sh on a synthetic repository with a fake gcloud. No network or credentials.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck disable=SC2046 # run from a Git hook, these would point at the caller's repository
unset $(git rev-parse --local-env-vars)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
mkdir -p "$WORK/bin" "$WORK/repo"
cat > "$WORK/bin/gcloud" <<'MOCK'
#!/usr/bin/env bash
set -eu
echo "$*" >> "$WORK/calls"
case "$1 $2" in
  'storage buckets') cat "$WORK/bucket.json" ;;
  'builds list') echo "${BUILDS:-[]}" ;;
  'builds submit') rm -rf "$WORK/out" || :; cp -R "$3" "$WORK/out"
    for a in "$@"; do [[ $a != --config=* ]] || cp "${a#--config=}" "$WORK/build.json"; done; echo fake-id ;;
  'builds describe') [[ ${RESULT:-} != unreachable ]] || exit 1
    # The first answer is always "still running", so the launcher must keep asking.
    if [[ -e $WORK/polled ]]; then status=${RESULT:-SUCCESS}; rm "$WORK/polled" || :; else status=WORKING; touch "$WORK/polled"; fi
    python3 -I "$WORK/record.py" "$WORK/build.json" "$status" "${CHANGE:-}" ;;
  'logging read') echo 'log line' ;;
  *) exit 9 ;;
esac
MOCK
chmod +x "$WORK/bin/gcloud"
cat > "$WORK/record.py" <<'PY'
# Print a build as Google records it (real builds, December 22, 2026). CHANGE alters it.
import json, sys
path, status, change = sys.argv[1:]
r = json.load(open(path))
first, second = {"FAILURE": ("SUCCESS", "FAILURE"), "TIMEOUT": ("SUCCESS", "CANCELLED")}.get(status, (status, status))
for s, step_status in zip(r["steps"], (first, second)):
    s |= {"args": [a.replace("$$", "$") for a in s["args"]], "status": step_status, "timing": {}, "pullTiming": {}}
    if not s["args"]:
        del s["args"]
    if step_status in ("FAILURE", "CANCELLED"):
        s["exitCode"] = 1
r["options"]["pool"] = {}
r["results"] = {"buildStepImages": ["sha256:1", "sha256:0"]}
r |= {"status": status, "id": "fake-id", "projectId": "p", "queueTtl": "3600s"}
exec(change)
print(json.dumps(r))
PY
mkdir "$WORK/broken" "$WORK/norm"
printf '#!/bin/sh\nexit 1\n' > "$WORK/broken/mktemp"
printf '#!/bin/sh\n/bin/rm "$@"\nexit 1\n' > "$WORK/norm/rm"
chmod +x "$WORK/broken/mktemp" "$WORK/norm/rm"
export WORK PATH="$WORK/bin:$PATH" WORKFLOW_KIT_CLOUD_BUILD="$WORK/config.json" CLOUD_BUILD_POLL_SECONDS=0
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 # no hooks or settings from this machine
echo '{"project":"p","project_number":1,"region":"r","bucket":"b","service_account":"s@p","monthly_usd":1}' > "$WORK/config.json"
good='{"projectNumber":"1","softDeletePolicy":{"retentionDurationSeconds":"0"},"iamConfiguration":{"publicAccessPrevention":"enforced","uniformBucketLevelAccess":{"enabled":true}},"lifecycle":{"rule":[{"action":{"type":"Delete"},"condition":{"age":1}}]}}'
echo "$good" > "$WORK/bucket.json"

cd "$WORK/repo"
git init -q -b main --template=
git config user.name t; git config user.email t@t
# A tracked json.py must not shadow the Python module the launcher uses.
echo .env > .gitignore; echo secret > .env
echo 'raise SystemExit("shadowed")' > json.py; git add .; git commit -qm one
git update-ref refs/remotes/origin/main HEAD
git update-ref refs/remotes/origin/other "$(git commit-tree -p HEAD -m other 'HEAD^{tree}')"
echo two > file; git add .; git commit -qm two
image=x@sha256:0
submit() { "$ROOT/cloud-build/submit.sh" --image "$image" "$@"; }
refuse() { # refuse TEXT COMMAND...
  text=$1; shift; rm -rf "$WORK/out"; code=0
  "$@" > "$WORK/log" 2>&1 || code=$?
  [[ $code == 2 ]] || fail "exit $code, not 2: $text"
  grep -q -- "$text" "$WORK/log" || { cat "$WORK/log" >&2; fail "wrong refusal: $text"; }
  [[ ! -e $WORK/out ]] || fail "uploaded despite: $text"
}
run_steps() { # Run both build steps here as the worker would, printing the command's output.
  python3 -I - "$WORK/build.json" "$WORK/out" <<'PY'
import json, os, re, subprocess, sys
steps = json.load(open(sys.argv[1]))["steps"]
for step in steps:
    args = step["args"]
    # Cloud Build reads a single $ as its own substitution.
    assert not any("$" in a.replace("$$", "") for a in args), args
    env = os.environ | dict(e.split("=", 1) for e in step.get("env", []))
    subprocess.run([step["entrypoint"], *(a.replace("$$", "$") for a in args)], cwd=sys.argv[2], env=env, check=True)
PY
}

head=$(git rev-parse HEAD)
# shellcheck disable=SC2016 # the literal $HOME must survive quoting
submit --timeout 7 --machine E2_HIGHCPU_8 -- printf '%s|' 'a b' '$HOME' '$$' '~' > "$WORK/log"
grep -qx "PASS $head" "$WORK/log" || fail 'no PASS line'
# shellcheck disable=SC2016
[[ $(run_steps) == 'a b|$HOME|$$|~|' ]] || fail 'command quoting'
out=$WORK/out
[[ $(git -C "$out" rev-parse HEAD) == "$head" && -z $(git -C "$out" status --porcelain) ]] || fail 'wrong checkout'
[[ $(cat "$out/file") == two ]] || fail 'checkout contents'
[[ ! -e $out/.env && ! -e $out/.git/config && ! -e $out/checkout.tar ]] || fail 'extra files uploaded'
[[ $(git -C "$out" merge-base HEAD origin/main) == $(git rev-parse HEAD~1) ]] || fail 'merge base'
python3 -I - "$WORK/build.json" "$head" <<'PY' || fail 'build definition'
import json, sys
b = json.load(open(sys.argv[1]))
assert b["timeout"] == "420s", b["timeout"]
assert b["serviceAccount"] == "projects/p/serviceAccounts/s@p"
assert b["options"] == {"logging": "CLOUD_LOGGING_ONLY", "machineType": "E2_HIGHCPU_8"}
assert "@sha256:" in b["steps"][0]["name"] and sys.argv[2] in b["tags"]
assert b["steps"][1]["name"] == "x@sha256:0" and b["steps"][1]["entrypoint"] == "printf"
assert b["steps"][1]["args"] == ["%s|", "a b", "$$HOME", "$$$$", "~"]
PY
grep -q "^builds list --project=p --region=r --filter=createTime>=$(date -u +%Y-%m)-01T00:00:00Z --limit=unlimited " "$WORK/calls" || fail 'monthly spend query'
grep -q '^builds submit .*--project=p --region=r --async .*--timeout=420s .*--gcs-source-staging-dir=gs://b/source' "$WORK/calls" || fail 'submit arguments'
submit --base origin/other -- true > /dev/null
[[ $(tar -xOf "$out/checkout.tar" .git/refs/remotes/origin/main) == $(git rev-parse origin/other) ]] || fail '--base ignored'
submit -- -c true > /dev/null
if run_steps > /dev/null 2>&1; then fail 'a command starting with - passed'; fi

# Git exports GIT_DIR to hooks in a linked worktree. The launcher must not write to that repository.
git worktree add -q "$WORK/linked"
printf '#!/bin/sh\nexec "%s" --image %s -- true\n' "$ROOT/cloud-build/submit.sh" "$image" > .git/hooks-probe
mkdir .git/hooks; mv .git/hooks-probe .git/hooks/post-commit; chmod +x .git/hooks/post-commit
git -C "$WORK/linked" -c core.hooksPath="$PWD/.git/hooks" commit -q --allow-empty -m three > "$WORK/log" 2>&1
grep -q "^PASS $(git -C "$WORK/linked" rev-parse HEAD)" "$WORK/log" || { cat "$WORK/log" >&2; fail 'run from a hook'; }
[[ $(git rev-parse --is-shallow-repository) == false && -z $(git branch --list candidate) ]] || fail 'changed the caller'

refuse 'pinned by digest' "$ROOT/cloud-build/submit.sh" --image x:latest -- true
refuse 'the command needs a name' submit -- ''
# shellcheck disable=SC2016
refuse 'the command needs a name' submit -- '$HOME/check'
refuse 'the command needs a name' submit -- true "$(printf '%010001d' 0)"
# shellcheck disable=SC2046
refuse 'the command needs a name' submit -- true $(seq 101)
refuse 'over the monthly limit' submit --timeout 999 -- true
refuse 'over the monthly limit' submit --timeout 100 --machine E2_HIGHCPU_8 -- true
BUILDS='[{"timeout":"9000s"}]' refuse 'over the monthly limit' submit -- true
BUILDS='[{"startTime":"2026-01-01T00:00:00.1Z","finishTime":"2026-01-01T03:00:00Z"}]' refuse 'over the monthly limit' submit -- true
bad_bucket() { echo "${good/$2/$3}" > "$WORK/bucket.json"; refuse "$1" submit -- true; echo "$good" > "$WORK/bucket.json"; }
bad_bucket 'in another project' '"projectNumber":"1"' '"projectNumber":"2"'
bad_bucket 'allows public access' enforced inherited
bad_bucket 'lacks uniform access' '"enabled":true' '"enabled":false'
bad_bucket 'keeps deleted objects' 'Seconds":"0"' 'Seconds":"604800"'
bad_bucket 'delete after one day' '"age":1' '"age":30'
sed 's/"region":"r",//' "$WORK/config.json" > "$WORK/short.json"
WORKFLOW_KIT_CLOUD_BUILD=$WORK/short.json refuse region submit -- true
echo dirty > file
refuse 'commit all changes' submit -- true
git checkout -q file
outcome() { # outcome CODE NAME: the next submission must exit CODE without PASS
  code=0; submit -- true > "$WORK/log" 2>&1 || code=$?
  [[ $code == "$1" ]] || { cat "$WORK/log" >&2; fail "exit $code, not $1: $2"; }
  if grep -q '^PASS' "$WORK/log"; then fail "$2 printed PASS"; fi
}
for result in FAILURE TIMEOUT; do RESULT=$result outcome 1 "$result"; done
for result in CANCELLED EXPIRED INTERNAL_ERROR unreachable; do RESULT=$result outcome 2 "$result"; done
# A build that passed but is not the one that was sent gives no verdict.
while read -r change <&3; do
  CHANGE="if status == 'SUCCESS': $change" outcome 2 "$change"
  grep -q '(unverified)$' "$WORK/log" || fail "wrong refusal: $change"
done 3<<'EOF'
r["steps"][0]["args"][3] = "0" * 40
r["steps"][1]["args"] = ["changed"]
r["steps"][0]["args"][1] = r["steps"][0]["args"][1].replace("$", "$$")
r["steps"][1]["entrypoint"] = "echo"
r["steps"][1]["env"] = []
r["steps"][1]["allowFailure"] = True
r["steps"][1]["status"] = "QUEUED"
r["steps"].pop()
r.pop("steps")
r["options"]["machineType"] = "E2_MEDIUM"
r["serviceAccount"] = "other"
r["timeout"] = "1s"
r["tags"] = []
r["substitutions"] = {"_X": "y"}
EOF
CHANGE='r = []' outcome 2 'unreadable record'
# A failure counts only when the command itself ran and failed in the build that was sent.
while read -r change <&3; do
  RESULT=FAILURE CHANGE="if status == 'FAILURE': $change" outcome 2 "failure: $change"
done 3<<'EOF'
r["steps"][0]["status"], r["steps"][1]["status"] = "FAILURE", "QUEUED"
r["results"]["buildStepImages"][1] = ""
r.pop("results")
r["steps"][1]["args"] = ["changed"]
r["timeout"] = "1s"
EOF
# Errors on this machine give no verdict either.
env -u HOME -u WORKFLOW_KIT_CLOUD_BUILD "$ROOT/cloud-build/submit.sh" --image "$image" -- true > "$WORK/log" 2>&1 && fail 'passed without HOME'
[[ $(TMPDIR=$WORK/none PATH="$WORK/broken:$PATH" submit -- true > /dev/null 2>&1; echo $?) == 2 ]] || fail 'mktemp failure'
[[ $(PATH="$WORK/norm:$PATH" submit -- true 2> /dev/null; echo "exit $?") == *PASS*'exit 0' ]] || fail 'cleanup failure hid a pass'
echo 'Cloud Build launcher checks passed'
