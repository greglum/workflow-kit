# workflow-kit agent notes

- Reusable workflows live in `.github/workflows/` (`on: workflow_call`); stubs the
  installer copies live in `templates/`. Keep both in step.
- Pin every third-party action to a full commit SHA resolved from the GitHub API,
  with the version in a trailing comment. Never write a SHA from memory.
- Before committing: `shellcheck install.sh scripts/*.sh cloud-build/*.sh box/*.sh`, `actionlint .github/workflows/*.yml`,
  `zizmor --offline .github/workflows`, `scripts/test-install.sh`, `scripts/test-cloud-build.sh` and
  `scripts/test-box.sh`.
- Add what each repository rollout teaches to `LESSONS.md`.
- Workflows the kit installs use only free services: no Claude token, no billed Gemini key, no
  subscription quota. `cloud-build/` and `box/` are separate and can cost money.
