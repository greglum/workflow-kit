# workflow-kit

Reusable GitHub Actions for public repositories: a Gemini assistant, workflow
and secret scanning, CodeQL, OpenSSF Scorecard, Dependabot, CodeRabbit config,
PR size labels and stale sweeps. Everything is free: standard GitHub-hosted
runners cost nothing on public repositories, CodeRabbit is free for open
source, and Gemini runs on a free-tier AI Studio key. The kit uses no paid
service and no subscription quota.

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
2. Install the [CodeRabbit app](https://github.com/apps/coderabbitai) (free for public repos).
3. Commit on a branch and open a PR. After merge, try `@gemini-cli` in a comment.

## What gets installed

| File | Calls | Does |
| --- | --- | --- |
| `.github/workflows/kit-ai.yml` | `gemini.yml` | `@gemini-cli` on issues and PRs; optional automatic review and triage |
| `.github/workflows/kit-checks.yml` | `security.yml`, `codeql.yml`, `hygiene.yml` | actionlint, zizmor, gitleaks, CodeQL, PR size labels, weekly stale sweep |
| `.github/workflows/scorecard.yml` | copied, not called | OpenSSF Scorecard; its publishing rules forbid calling it as a reusable workflow |
| `.github/workflows/kit-context-budget.yml` | `context-budget.yml` | Optional: byte caps for `AGENTS.md`, `CLAUDE.md`, `SKILL.md` |
| `.github/dependabot.yml` | | Weekly grouped updates for actions and each detected ecosystem |
| `.github/zizmor.yml` | | Requires SHA pins for every action and reusable workflow |
| `.coderabbit.yaml` | | Quiet review profile that follows the repo's `AGENTS.md` |
| `.gemini/commands/*.toml` | | Gemini assistant and triage prompts; edit per repo |
| `.github/workflow-kit.env` | | Records the kit ref and detected settings |

## AI assistant

| Trigger | Gemini |
| --- | --- |
| Comment mention | `@gemini-cli <request>` answers or plans; never pushes |
| PR review | `@gemini-cli /review`, or `auto_review: true` |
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

Automatic review is off by default so CodeRabbit and Gemini do not both comment
on every PR. Turn it on in `kit-ai.yml` if you want Gemini instead.

Claude is left out on purpose: `claude-code-action` needs either a subscription
token, which spends Pro/Max usage limits, or a billed API key.

## Security choices

- Every third-party action is pinned to a full commit SHA; zizmor enforces it.
- No `pull_request_target`. GitHub blocks it by default in public repos since
  2026-12-02. Size labels therefore apply to same-repo branches only.
- Every job declares least-privilege `permissions`, checkouts drop credentials,
  and `harden-runner` audits network egress (`harden: false` turns it off).

## Versioning

Tags follow semver (`v1.2.0`), and `v1` moves to the newest `v1.x`. Breaking
input changes get `v2`. The installer resolves `--ref` to a commit and writes
the most specific semver tag at that commit as the pin comment, which is what
Dependabot reads to propose bumps. Dependabot in this repository bumps the
kit's own action pins.

See [LESSONS.md](LESSONS.md) for what each rollout taught and changed.
