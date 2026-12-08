# workflow-kit

Reusable GitHub Actions for public repositories: AI assistants (Claude and
Gemini), workflow and secret scanning, CodeQL, OpenSSF Scorecard, Dependabot,
CodeRabbit config, PR size labels and stale sweeps. Standard GitHub-hosted
runners are free on public repositories, so all of it costs nothing to run
except the AI calls, which use your own subscription or free key.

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

1. `gh secret set CLAUDE_CODE_OAUTH_TOKEN` (value from `claude setup-token`) and
   `gh secret set GEMINI_API_KEY` (from [Google AI Studio](https://aistudio.google.com/apikey)).
   Personal accounts have no account-wide secrets, so set them per repository.
2. Install [CodeRabbit](https://github.com/apps/coderabbitai) on the repository.
3. `gh label create claude-review --color 7057ff`.
4. Commit on a branch, open a PR, and try `@claude` and `@gemini-cli` in a comment.

## What gets installed

| File | Calls | Does |
| --- | --- | --- |
| `.github/workflows/kit-ai.yml` | `claude.yml`, `gemini.yml` | `@claude` and `@gemini-cli` on issues and PRs; optional automatic review and triage |
| `.github/workflows/kit-checks.yml` | `security.yml`, `codeql.yml`, `hygiene.yml` | actionlint, zizmor, gitleaks, CodeQL, PR size labels, weekly stale sweep |
| `.github/workflows/scorecard.yml` | copied, not called | OpenSSF Scorecard; its publishing rules forbid calling it as a reusable workflow |
| `.github/workflows/kit-context-budget.yml` | `context-budget.yml` | Optional: byte caps for `AGENTS.md`, `CLAUDE.md`, `SKILL.md` |
| `.github/dependabot.yml` | | Weekly grouped updates for actions and each detected ecosystem |
| `.github/zizmor.yml` | | Requires SHA pins for every action and reusable workflow |
| `.coderabbit.yaml` | | Quiet review profile that follows the repo's `AGENTS.md` |
| `.github/prompts/claude-review.md` | | Instructions for Claude PR reviews; edit per repo |
| `.gemini/commands/*.toml` | | Gemini assistant and triage prompts; edit per repo |
| `.github/workflow-kit.env` | | Records the kit ref and detected settings |

## AI assistants

| Trigger | Claude | Gemini |
| --- | --- | --- |
| Comment mention | `@claude <request>`; can push a branch when asked | `@gemini-cli <request>` answers or plans; never pushes |
| PR review | label `claude-review`, or `auto_review: true` | `@gemini-cli /review`, or `auto_review: true` |
| Issue triage | | `@gemini-cli /triage`, or `auto_triage: true` |
| Who can trigger | users with write access (checked by the action) | OWNER, MEMBER, COLLABORATOR comments |

Both skip with a notice when their secret is missing, skip Dependabot PRs
(which get no secrets), and act only on same-repo PRs for automatic review.
Gemini triage reads untrusted issue text, so its model step gets no GitHub
token, and a separate job applies only labels that already exist.

Set `debug: true` under the `claude` job's `with:` to print Claude's full
output in the log. Without it the action hides auth and model errors.

Comment triggers run the workflow file on the default branch, so `@claude`
and `@gemini-cli` mentions only work after the stub is merged. Before that,
test Claude with the `claude-review` label on the PR.

Automatic review is off by default so three reviewers (CodeRabbit, Claude,
Gemini) do not all comment on every PR. Turn on the one you want in `kit-ai.yml`.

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
