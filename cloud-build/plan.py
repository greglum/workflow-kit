"""Refuse an unsafe bucket or an over-budget month, then write the build definition."""

import json
import sys
from datetime import datetime
from pathlib import Path

# USD per minute in the default pool, https://cloud.google.com/build/pricing (2026-12-22).
# Free minutes are ignored, so the estimate errs high.
PRICES = {"E2_MEDIUM": 0.003, "E2_STANDARD_2": 0.006, "E2_HIGHCPU_8": 0.0156, "E2_HIGHCPU_32": 0.0624}
GIT_IMAGE = "gcr.io/cloud-builders/git@sha256:24a9f05817570866930e7dc32a13c90e497d947396459683cbdf118b06cd2118"
CHECKOUT = """\
tar -xf checkout.tar
rm checkout.tar
git checkout --quiet --detach "$1"
test "$(git rev-parse HEAD)" = "$1"
chmod -R a+rwX .
git update-index -q --refresh
"""


def check_bucket(bucket, project_number):
    iam = bucket.get("iamConfiguration", {})
    rules = bucket.get("lifecycle", {}).get("rule", [])
    problems = {
        "is in another project": str(bucket.get("projectNumber")) != str(project_number),
        "allows public access": iam.get("publicAccessPrevention") != "enforced",
        "lacks uniform access": not iam.get("uniformBucketLevelAccess", {}).get("enabled"),
        "keeps deleted objects": str(bucket.get("softDeletePolicy", {}).get("retentionDurationSeconds")) != "0",
        "does not delete after one day": not any(
            r.get("action", {}).get("type") == "Delete" and r.get("condition") == {"age": 1} for r in rules
        ),
    }
    found = [text for text, bad in problems.items() if bad]
    if found:
        sys.exit("cloud-build: refusing to upload: the staging bucket " + ", ".join(found))


def when(text):
    return datetime.fromisoformat(text[:19])


def cost(build):
    machine = build.get("options", {}).get("machineType", "E2_STANDARD_2")
    price = PRICES.get(machine, max(PRICES.values()))
    if build.get("finishTime"):
        if not build.get("startTime"):
            return 0.0
        seconds = (when(build["finishTime"]) - when(build["startTime"])).total_seconds()
    else:  # Still running: reserve its whole timeout.
        seconds = float(build.get("timeout", "3600s").rstrip("s"))
    return seconds / 60 * price


def escape(text):  # Cloud Build reads a single $ as its own substitution.
    return text.replace("$", "$$")


def main():
    config_path, tmp, image, minutes, machine, head, *command = sys.argv[1:]
    config = json.loads(Path(config_path).read_text())
    tmp = Path(tmp)
    if machine not in PRICES:
        sys.exit("cloud-build: --machine must be one of " + ", ".join(PRICES))
    # An empty name would run the image's own entrypoint instead.
    if not command[0] or "$" in command[0] or len(command) > 101 or max(map(len, map(escape, command))) > 10_000:
        sys.exit("cloud-build: the command needs a name without $, at most 100 arguments and 10,000 characters in each")
    check_bucket(json.loads((tmp / "bucket.json").read_text()), config["project_number"])
    spent = sum(cost(b) for b in json.loads((tmp / "builds.json").read_text()))
    worst = int(minutes) * PRICES[machine]
    limit = float(config["monthly_usd"])
    summary = f"${spent:.2f} used this month before free minutes, up to ${worst:.2f} for this build, limit ${limit:.2f}"
    if spent + worst > limit:
        sys.exit("cloud-build: over the monthly limit: " + summary)
    print(summary)
    build = {
        "steps": [
            {"name": GIT_IMAGE, "entrypoint": "bash",
             "args": ["-euc", escape(CHECKOUT), "checkout", head]},
            {"name": image, "entrypoint": command[0], "args": [escape(a) for a in command[1:]],
             # The checkout belongs to root; the image may run as another user.
             "env": ["GIT_CONFIG_COUNT=1", "GIT_CONFIG_KEY_0=safe.directory", "GIT_CONFIG_VALUE_0=*"]},
        ],
        "timeout": f"{int(minutes) * 60}s",
        "serviceAccount": f"projects/{config['project']}/serviceAccounts/{config['service_account']}",
        "options": {"logging": "CLOUD_LOGGING_ONLY"},
        "tags": ["workflow-kit", head],
    }
    if machine != "E2_STANDARD_2":  # The default; naming it can lose the quick start.
        build["options"]["machineType"] = machine
    (tmp / "build.json").write_text(json.dumps(build))


if __name__ == "__main__":
    main()
