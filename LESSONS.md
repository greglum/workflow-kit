# Lessons learned

Each rollout adds what it taught and what changed in the kit as a result.

## Building the kit (2026-12-08)

- **GitHub Models is gone.** It was retired on 2026-07-30. `actions/ai-inference`
  now runs Copilot CLI and bills Copilot credits. The old free `models: read`
  recipe fails quietly: `models.github.ai` answers HTTP 200 with the body `OK`.
  The kit uses Claude (subscription token) and Gemini (free AI Studio key) instead.
- **`pull_request_target` is blocked by default** in public repositories since
  2026-12-02. The kit uses `pull_request` only and accepts that labels skip fork PRs.
- **Scorecard cannot be a reusable workflow.** Its publishing rules forbid top-level
  env and write permissions in the containing workflow, so it ships as a copied file.
- **Scorecard's `cache-mode: none` is newer than actionlint 1.7.12**, which reports
  `unexpected key "cache-mode"`. Lint with `-ignore 'unexpected key "cache-mode"'`.
- **zizmor flags `issue_comment` as dangerous.** Mentions need it, so the stub
  suppresses it inline and both jobs check who commented before acting.
- **zizmor suggests the `$/` self-repository syntax**, but actionlint 1.7.12 rejects
  it. Keep `./` with an inline zizmor ignore until actionlint supports `$/`.
- **Prompt files live in each repo.** A reusable workflow checks out the caller's
  repo, not the kit, so the installer copies the Gemini and Claude prompts.

## Pilot: quality-dashboard (2026-12-08)

- **Name the repo from its remote, not its folder.** The first run used the
  worktree folder name for the cron minute. The installer now reads `origin`.
- **The kit's own lint must tolerate what it installs.** Scorecard's `cache-mode`
  broke the actionlint job in the target repo. The security workflow now runs a
  checksum-verified actionlint binary with the same `-ignore` the fixtures use.
- **claude-code-action hides auth errors.** A bad token showed only "error after
  2s" with no model usage. Testing the token locally in a clean `env -i` shell
  showed "Not logged in". The reusable workflow now has a `debug` input.
- **CodeQL flags tag-pinned reusable workflows.** `@v1` raised unpinned-tag
  alerts. Stubs now pin the kit SHA with a `# vX.Y.Z` comment, and zizmor
  requires hash pins everywhere.
- **Skipped jobs are noise.** Every comment (bots included) produced skipped
  checks for both AI jobs. Caller-level `if:` filters on the mention text cut
  them to one skipped entry per job.
- **Mentions only work after merge.** `issue_comment` runs the default branch's
  workflow, so test with the label before merging and with mentions after.

## Free only (2026-12-08)

- **Claude was removed from the kit.** `claude-code-action` runs on a `claude
  setup-token` token, which spends Pro/Max usage limits, or on a billed API key.
  Neither is free, and the kit's rule is no paid services and no subscription
  quota. Gemini stays because a key from a project with no billing account
  cannot be charged.
- **Pin a free-tier model.** Left empty, the Gemini CLI picks its own default,
  which may be paid-only. The kit defaults to `gemini-3.8-flash`.
- **run-gemini-cli overwrites same-named commands.** The action copies its own
  `gemini-*.toml` files into `.gemini/commands/` at runtime. Upstream's versions
  read context with `!{echo $VAR}`, which the kit's no-shell policy blocks, so the
  first live mention failed. The kit's commands are now `kit-invoke.toml` and
  `kit-triage.toml`, which the action leaves alone.
- **Check the key's tier before you set it.** The first key came from a project
  on a Prepay billing account. Gemini answered `402 Your prepayment credits are
  depleted`, so nothing was spent, but a top-up would have made the kit bill.
  Use a key from a project with no billing account; AI Studio's API keys page
  shows the project's tier, and it must say Free. A 402 in the run log means
  the key is a paid one.
- **Free daily quotas are small for Flash.** Reported free limits (2026-12-01)
  were about 20 requests a day for Gemini 3.8 Flash and about 500 for 3.5
  Flash-Lite. One agentic reply takes several model calls, so the kit defaults
  to `gemini-3.5-flash-lite`. 3.8 Flash also returned 503 (high demand) on test.
- **Billing is per Cloud project, not per Google account.** A Google AI Pro or
  Ultra subscription does not bill API keys. A key from a new AI Studio project
  that shows "Free tier" works even on a subscribed account.
- **Have the workflow post the reply, not the model.** Upstream's invoke prompt
  plans and waits for an `/approve` flow the kit does not have. With Flash-Lite
  the run passed but posted nothing. The kit prompt now asks for a direct
  answer, the model gets only read tools, and a workflow step posts its final
  text, so every request gets a visible reply.
- **Free-tier Flash models get 503s under load; Flash-Lite stays up.** On test
  day every free Flash model returned "high demand" while Flash-Lite and Gemma 4
  answered. Flash-Lite still produced a `MALFORMED_FUNCTION_CALL` with eleven
  GitHub tools loaded, so the kit now loads four and puts the README and file
  list in the prompt context. When the answer is empty, the action's `summary`
  output is the CLI's raw JSON; the reply step parses it and never posts JSON.
- **Review the same way.** `/review` through the code-review extension also
  passed while posting nothing. The kit now puts the PR diff (capped at 60 KB)
  in the prompt, gives the model only `get_file_contents`, and posts its text
  as one PR comment. This also drops an unvetted third-party extension.

## Rollout: kuro-speak, kuro-keep, design-lint, vibe_setup_claude, skills (2026-12-08)

- **Existing workflows meet zizmor on day one.** kuro-keep's release workflow
  expanded `github.actor` and the token inside a `run:` script (template
  injection); the kit PR moved both to step env. A digest-pinned service image
  read from a job output was a false positive, suppressed inline with the reason.
- **GitHub can 500 on label creation.** The size-label job failed a PR on one
  API hiccup. It now creates only the label it applies, treats 422 as "already
  created", and warns instead of failing on any other error.
- **Trim the kit for solo docs repos.** skills got `--with context-budget
  --without ai --without coderabbit`; the installer's closing message now
  matches the modules chosen. Scan full history with gitleaks before the first
  push to main, since the kit's push runs scan everything.
- **Check the default branch first.** skills defaulted to a stale feature
  branch; the installer and Scorecard follow the default, so it was switched to
  `main` before installing.
- **`pipefail` plus `head` breaks on large repos and diffs.** `git ls-files | head -300`
  and `gh pr diff | head -c 60000` closed the pipe early, causing SIGPIPE (exit 141).
  Write PR diffs to disk before `head -c` and drain `git ls-files` with `sed -n`.
- **Dependabot cooldown applies to every ecosystem.** `zizmor` checks
  `dependabot-cooldown` (`default-days: 7`) on npm, cargo, pip, and other ecosystems,
  not just `github-actions`, so the installer now writes it for all of them.

## Review defaults after CodeRabbit check (2026-12-10)

- **Scope CodeRabbit to selected public repos.** Giving the GitHub App access to
  All repositories exposed private repos to a 14-day Advanced trial (plus
  auto-running CodeRabbit Verify), after which private repos drop to summaries
  and public repos under 10 stars can lose automatic reviews.
- **Gemini auto-reviews non-draft PRs; CodeRabbit runs on demand.** `kit-ai.yml`
  now enables `auto_review: true` for `opened` and `ready_for_review` non-draft
  same-repo PRs, while `gemini.yml` skips acknowledge and failure comment spam
  on automatic PR runs. `.coderabbit.yaml` sets `auto_review.enabled: false` so
  both bots do not comment on every PR; use `@coderabbitai review` on larger PRs.
- **Keep custom `dependabot.yml` files intact.** Repos with multi-directory or
  custom schedules (such as `kuro-keep`) should re-install with
  `--force --without dependabot`.

## Private repository rollout (2026-12-10)

- **zizmor needs a non-SARIF mode on private repos.** Code scanning is off on a
  private repository without paid Code Security, so the SARIF upload fails every
  run. `security.yml` now takes `advanced_security: false`, which switches
  zizmor to annotations and a failing job.
- **Install only what pays on a private repo.** Skip `ai` (private code would go
  to a free-tier key that may train on it), `codeql` and `scorecard` (need code
  scanning or a public repo), `coderabbit`, `dependabot` when the repo already
  has its graph updates, and the `hygiene` job (size labels and stale sweeps are
  noise on a one-maintainer repo).

## Cloud Build launcher (2026-12-22)

- **A paid option stays outside the installer.** `cloud-build/` is for private repositories only and
  runs from the owner's machine. The free-only rule still covers every workflow the kit installs.
- **`gcloud builds list` returns 50 builds by default.** A spending check that omits
  `--limit=unlimited` stops counting after that.
- **Clear Git's exported variables before creating another repository.** Hooks and aliases in a linked
  worktree export `GIT_DIR`, so `git -C elsewhere fetch --depth` made the caller's own clone shallow.
- **Break the script to test the test.** The first launcher test passed 21 of 24 deliberate breakages.

## Box launcher (2026-12-26)

- **Keep one meaning for each exit code.** `box/` and `cloud-build/` both exit 0 for a pass, 1 for a
  failed check and 2 for no verdict, so a repository's wrapper can switch between them.
- **A result line needs a value the job never sees.** The job's output and the box's verdict share one
  stream, so the launcher counts only a line that carries a random key. The first version reused the
  run's id, which the job could read from its checkout path and from `.git/FETCH_HEAD`. Use a value
  that names nothing else.
- **Start the result line with a newline.** Output that does not end with one glued itself to the
  result, and a passing job was reported as lost. Read the log with `LC_ALL=C` too: BSD `sed` stops at
  a byte that is not UTF-8.
- **Create the container, then start it.** `docker run` and `timeout` use exit codes 124 to 127 for
  their own failures, which a command may also return. After `docker create` and `docker start -a`,
  `docker inspect` gives the command's own exit code.
- **One deadline, not one per step.** A timeout handed whole to the command after a wait for a slot
  let a job take nearly twice its limit.
- **SSH joins its arguments with spaces.** `ssh host script "$key"` delivers the key as three words.
  Read `"$*"`, or send values on standard input.
- **sshd keeps the first value it reads.** A `90-` file in `sshd_config.d` lost to a host image's
  `50-` or `60-` file that turned password logins on. Name the file `00-` and check `sshd -T`.
- **A firewall that denies incoming traffic also stops containers reaching the host.** On a host that
  answers DNS itself, containers could not resolve names until port 53 was allowed on `docker0`.
- **Files written by a root container outlive the job.** The box's user could not delete them, so
  checkouts piled up. Delete them from a container that runs as root.
- **Quote arguments for a remote shell with `shlex.quote`.** Bash 3.2's `printf %q` leaves `~` bare,
  and the remote shell expanded it.
- **Docker's `until` prune filter is the image's creation time**, not when it was last used. With
  `-a` it removes any idle image older than the limit, including one that was built on the host.
- **`--depth` applies to every ref fetched.** The base gets the same depth as the head, so the checkout
  holds a few commits before the merge base. A test with a three-commit history cannot see a wrong depth.
- **`cmd | grep -q` fails under `pipefail`.** `grep -q` exits at the first match and the writer dies of
  SIGPIPE. Write the output to a file, then search it.
- **Build the whole remote script before sending any of it.** A quoting step that fails halfway left a
  shortened command on the wire, and the shortened command passed. Write the job to a file, stop if any
  part failed, then send the file.
- **Compare what Docker made with what you asked for.** An extra `docker create` argument that is not
  an option takes the image's place and shifts the command. After `create`, read the container's image
  and entrypoint back and refuse a mismatch.
- **A lost Docker client is not a verdict.** `docker start -a` can end while the container runs on. Trust
  an exit code only when the container has exited and the client's own exit code agrees.
- **Sweep by a clock you control.** A checkout keeps the file times of its commit, so a sweep by
  modification time can delete a live job. Use the change time, and stamp refs with the box's clock.
- **`git push` can send more than the refs named.** With `submodule.recurse` or `push.followTags` set it
  also sends submodule commits or tags. Pass `--no-recurse-submodules --no-follow-tags`.
- **`sshd -T` without `-C` skips `Match` blocks.** Ask for the settings of each user that matters.
- **Put the existence test inside the lock.** `test -d X || flock L make X` still lets two callers both
  decide to make X, and lets a third use X half made.
- **Pass-through options need one shape.** Accept only `--name=value`: an option with no value swallows
  the next one, and a short flag hides which is which. Refuse the names the launcher sets itself.
- **Open the firewall for SSH before the default turns to deny.** A failure between the two commands
  must leave the door open, not shut.
- **Age is not proof that a directory is abandoned.** A clock that jumps makes a live checkout look a
  day old. Have each job hold a lock for its whole life, and sweep only what no one holds.
- **A lock is not proof either.** A container outlives the launcher that held its lock. Before deleting
  a checkout, ask Docker whether its container is gone, and treat no answer as still running.
- **Ask Git for untracked files by name.** `status.showUntrackedFiles=no` hides them from a plain
  `git status`, so pass `--untracked-files=normal` when the check must see them.
