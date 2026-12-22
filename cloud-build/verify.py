"""Print passed or failed, but only when Google's record of the build matches what was sent."""

import json
import sys
from pathlib import Path

ADDED = {"status", "timing", "pullTiming", "exitCode"}  # What Google adds to a step.


def differences(sent, record):
    options = {k: v for k, v in record.get("options", {}).items() if (k, v) != ("pool", {})}
    # Google leaves out an empty list, and stores the $$ that was sent as $.
    steps = [{"args": [], **{k: v for k, v in s.items() if k not in ADDED}} for s in record.get("steps", [])]
    recorded = {**record, "options": options, "steps": steps}
    expected = {**sent, "steps": [{**s, "args": [a.replace("$$", "$") for a in s["args"]]} for s in sent["steps"]]}
    found = [key for key, value in expected.items() if recorded.get(key) != value]
    return found + ["substitutions"] * bool(record.get("substitutions"))


def verdict(record):
    """The command passed or failed only if the checkout passed and the command's image ran."""
    statuses = (record["status"], *(s.get("status") for s in record["steps"]))
    ran = all(record.get("results", {}).get("buildStepImages", [""]))
    outcomes = {
        ("SUCCESS", "SUCCESS", "SUCCESS"): "passed",
        ("FAILURE", "SUCCESS", "FAILURE"): "failed",
        ("TIMEOUT", "SUCCESS", "CANCELLED"): "failed",
    }
    return outcomes.get(statuses) if ran else None


if __name__ == "__main__":
    sent, record = (json.loads(Path(p).read_text()) for p in sys.argv[1:])
    if found := differences(sent, record):
        sys.exit("cloud-build: the build record does not match what was sent: " + ", ".join(found))
    print(verdict(record) or sys.exit("cloud-build: the build ended before the command gave a result"))
