# workflow-kit

Reusable GitHub Actions for public repositories: a Gemini assistant, workflow
and secret scanning, CodeQL, OpenSSF Scorecard, Dependabot, CodeRabbit config,
PR size labels and stale sweeps. All of this is free: standard GitHub-hosted
runners cost nothing on public repositories, CodeRabbit is free for open
source, and Gemini runs on a free-tier AI Studio key. The workflows use no paid
service and no subscription quota. The separate [Cloud Build launcher](#private-repositories)
for private repositories can cost money.

Each repository gets a few short stub workflows that call the reusable
workflows here, pinned to a kit commit SHA with a version comment
(`@<sha> # v1.1.0`). Dependabot opens a PR in each repository when a new kit
release comes out, so updates are reviewed rather than silent.

## Install

From the repository you want to set up:

```sh
bash <(curl -fsSL https://raw.githubusercontent.com/greglum/workflow-kit/v1/install.sh) .
```

Or from a clone: `~/repos/workflow-kit/install.sh ~/repos/my-repo`.

The installer detects languages and the default branch, writes the files below,
and never overwrites a file that already exists unless you pass `--force`.
Repositories that already run CodeQL or Scorecard keep their own workflow.

| Option | Effect |
| --- | --- |
| `--ref REF` | Kit tag or commit to pin the stubs to (default `v1`, resolved to its SHA) |
| `--with context-budget` | Add the agent context budget check |
| `--without MODULE` | Skip `ai`, `checks`, `codeql`, `scorecard`, `coderabbit`, `dependabot` or `zizmor` |
| `--force` | Replace files the kit wrote before |
| `--dry-run` | Show what would change |

Then:

1. `gh secret set GEMINI_API_KEY` with a key from a Google Cloud project that
   has no billing account linked. Such a key stays on the free tier and cannot
   be charged. On AI Studio's API keys page the project's tier must read Free;
   a `402` error in a run log means the key is billed and should be replaced.
2. Optional: install the [CodeRabbit app](https://github.com/apps/coderabbitai) on **selected public repositories only** (never All repositories or private repos; private repos only get a 14-day trial then drop to summaries, and CodeRabbit Verify is controlled in the CodeRabbit web app).
3. Commit on a branch and open a PR. After merge, new non-draft PRs are auto-reviewed by Gemini, and `@gemini-cli` works in comments.

## What gets installed

| File | Calls | Does |
| --- | --- | --- |
| `.github/workflows/kit-ai.yml` | `gemini.yml` | Automatic review on new non-draft PRs; `@gemini-cli` on issues and PRs; optional triage |
| `.github/workflows/kit-checks.yml` | `security.yml`, `codeql.yml`, `hygiene.yml` | actionlint, zizmor, gitleaks, CodeQL, PR size labels, weekly stale sweep |
| `.github/workflows/scorecard.yml` | copied, not called | OpenSSF Scorecard; its publishing rules forbid calling it as a reusable workflow |
| `.github/workflows/kit-context-budget.yml` | `context-budget.yml` | Optional: byte caps for `AGENTS.md`, `CLAUDE.md`, `SKILL.md` |
| `.github/dependabot.yml` | | Weekly grouped updates for actions and each detected ecosystem |
| `.github/zizmor.yml` | | Requires SHA pins for every action and reusable workflow |
| `.coderabbit.yaml` | | Manual-only review profile (`@coderabbitai review`) that follows the repo's `AGENTS.md` |
| `.gemini/commands/*.toml` | | Gemini assistant and triage prompts; edit per repo |
| `.github/workflow-kit.env` | | Records the kit ref and detected settings |

## AI assistant

| Trigger | Gemini |
| --- | --- |
| Comment mention | `@gemini-cli <request>` answers or plans; never pushes |
| PR review | Automatic on new non-draft same-repo PRs (`auto_review: true`), or `@gemini-cli /review` |
| Issue triage | `@gemini-cli /triage`, or `auto_triage: true` |
| Who can trigger | OWNER, MEMBER, COLLABORATOR comments |

The job skips with a notice when `GEMINI_API_KEY` is missing, skips Dependabot
PRs (which get no secrets), and reviews only same-repo PRs automatically.
Triage reads untrusted issue text, so its model step gets no GitHub token, and
a separate job applies only labels that already exist.

The default model, `gemini-3.5-flash-lite`, is on the API free tier and has the largest free daily quota of the capable models (about 500 requests a day; check aistudio.google.com/rate-limit). Free-tier
prompts may be used by Google to improve its products, which is acceptable for
public code. Paid-only models fail on a free key rather than bill.

Comment triggers run the workflow file on the default branch, so mentions only
work after the stub is merged.

Gemini automatic review is enabled by default for non-draft same-repo PRs (`auto_review: true` on `opened` and `ready_for_review`), while CodeRabbit `auto_review` is disabled so the two do not double-comment and repos with under 10 stars are unaffected after trial. Comment `@coderabbitai review` on larger PRs for an on-demand second pass, and scope the CodeRabbit GitHub App to selected public repositories only.

Claude is left out on purpose: `claude-code-action` needs either a subscription
token, which spends Pro/Max usage limits, or a billed API key.

## Private repositories

[cloud-build](cloud-build/README.md) runs a private repository's checks in your own Google Cloud
project, with a monthly spending limit. It is separate from the installer and can cost money.

[box](box/README.md) runs the same kind of check on a Linux machine you own or rent, over SSH, with no
CI service and no GitHub credential on the machine. Its cost is the machine.

## Security choices

- Every third-party action is pinned to a full commit SHA; zizmor enforces it.
- No `pull_request_target`. GitHub blocks it by default in public repos since
  2026-12-02. Size labels therefore apply to same-repo branches only.
- On a private repository without code scanning, pass `advanced_security: false` to
  `security.yml`; zizmor then reports through annotations instead of a SARIF upload.
- A private repository out of hosted minutes can run `security.yml` on self-hosted runners
  with `runs_on: '["self-hosted","linux","fleet"]'` and `harden: false`.
- Every job declares least-privilege `permissions`, checkouts drop credentials,
  and `harden-runner` audits network egress (`harden: false` turns it off).

## Versioning

Tags follow semver (`v1.2.0`), and `v1` moves to the newest `v1.x`. Breaking
input changes get `v2`. The installer resolves `--ref` to a commit and writes
the most specific semver tag at that commit as the pin comment, which is what
Dependabot reads to propose bumps. Dependabot in this repository bumps the
kit's own action pins.

See [LESSONS.md](LESSONS.md) for what each rollout taught and changed.
