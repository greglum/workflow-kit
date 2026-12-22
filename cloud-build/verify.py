"""Exit 0 only when Google's record of a passed build matches the definition that was sent."""

import json
import sys
from pathlib import Path

ADDED = {"status", "timing", "pullTiming"}  # What Google adds to a step that passed.


def differences(sent, record):
    """Name every part of the record that is not what was sent, or did not pass."""
    unescaped = [{**s, "args": [a.replace("$$", "$") for a in s["args"]]} for s in sent["steps"]]
    ran = [{k: v for k, v in s.items() if k not in ADDED} for s in record.get("steps", [])]
    options = {k: v for k, v in record.get("options", {}).items() if (k, v) != ("pool", {})}
    checks = {
        "status": record.get("status") == "SUCCESS",
        "step status": all(s.get("status") == "SUCCESS" for s in record.get("steps", [])),
        "steps": ran == unescaped,
        "options": options == sent["options"],
        "service account": record.get("serviceAccount") == sent["serviceAccount"],
        "timeout": record.get("timeout") == sent["timeout"],
        "tags": record.get("tags") == sent["tags"],
        "substitutions": not record.get("substitutions"),
    }
    return [name for name, same in checks.items() if not same]


if __name__ == "__main__":
    found = differences(*(json.loads(Path(p).read_text()) for p in sys.argv[1:]))
    if found:
        sys.exit("cloud-build: the build record does not match what was sent: " + ", ".join(found))
