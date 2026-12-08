# workflow-kit agent notes

- Reusable workflows live in `.github/workflows/` (`on: workflow_call`); stubs the
  installer copies live in `templates/`. Keep both in step.
- Pin every third-party action to a full commit SHA resolved from the GitHub API,
  with the version in a trailing comment. Never write a SHA from memory.
- Before committing: `shellcheck install.sh scripts/*.sh`, `actionlint .github/workflows/*.yml`,
  `zizmor --offline .github/workflows`, and `scripts/test-install.sh`.
- Add what each repository rollout teaches to `LESSONS.md`.
