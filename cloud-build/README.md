# Cloud Build checks for private repositories

Run a repository's own check command in Google Cloud Build, from the committed `HEAD`.
Public repositories should keep the free GitHub runners the rest of this kit uses.

```sh
~/repos/workflow-kit/cloud-build/submit.sh --image node:24.18.0@sha256:<digest> --timeout 10 -- \
  bash -euc 'npm ci; npm run typecheck; npm test'
```

It prints `PASS` and exits 0 only when the command passed and Google's record of the build matches what
was sent. It exits 1 when that record shows the command failed, could not start or timed out. It exits 2 when there is no
verdict, such as a refusal, a cancelled build, an image that would not download or lost contact. A build
that did not pass also prints its last 80 log lines.
Closing the terminal does not cancel the build.

| Option | Meaning |
| --- | --- |
| `--image` | Image with your tools, pinned by digest |
| `--base` | Base of the history to include (default `origin/main`) |
| `--timeout` | Minutes before the build stops (default 30) |
| `--machine` | `E2_STANDARD_2` (default), `E2_MEDIUM`, `E2_HIGHCPU_8` or `E2_HIGHCPU_32` |

The repository appears at `/workspace` with `HEAD` checked out. `origin/main` points to the base.
Workers are Linux only, so iOS and macOS checks need another runner.

## Set up once

Create `~/.config/workflow-kit/cloud-build.json`. Do not commit it.

```json
{
  "project": "my-project",
  "project_number": 123456789012,
  "region": "us-west1",
  "bucket": "my-staging-bucket",
  "service_account": "ci-check@my-project.iam.gserviceaccount.com",
  "monthly_usd": 10
}
```

- **Bucket:** uniform access, public access prevention enforced, soft delete off and a rule that
  deletes objects after one day. The launcher checks all of these before each upload.
- **Service account:** log writer on the project, object viewer on the bucket and, for private
  images, Artifact Registry reader on that repository. Give it nothing else and create no keys.

## Limits

- **Trusted code only.** A build can reach the worker's Docker socket and use its service account
  token, which can read every repository staged in the bucket that day. Never submit a pull request
  from someone else.
- **Spending.** The launcher prices this month's builds in the region at list price, ignoring free
  minutes, and reserves the full timeout of running ones. It refuses a build that could pass
  `monthly_usd`. It assumes the default pool, not a private one. Two submissions at the same moment
  can each miss the other, and storage and network are not counted. Set a Cloud Billing budget alert
  as well.
- **Committed files only.** Ignored and untracked files stay on your machine. The upload includes the
  commits since the merge base and a few before it. Git LFS objects and submodules are not included,
  and a partial clone is refused.
- **Docker version.** The worker's own engine can be old (20.10 on December 22, 2026). If a check
  needs a newer one, run a pinned `docker:dind` image inside the build.
- **Advisory.** It posts nothing to GitHub.

`scripts/test-cloud-build.sh` tests the launcher without credentials or network access.
