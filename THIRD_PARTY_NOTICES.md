# Third-party notices

`.github/workflows/gemini.yml` and `templates/gemini/commands/*.toml` are adapted
from the examples in [google-github-actions/run-gemini-cli](https://github.com/google-github-actions/run-gemini-cli)
(`examples/workflows/`, release v0.1.22), Copyright Google LLC, licensed under the
[Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0). Changes: the
dispatch, review, invoke and triage workflows were merged into one reusable
workflow; automatic review and triage became opt-in; the GitHub App token and
Vertex AI options were removed.

`templates/workflows/scorecard.yml` is the example workflow from
[ossf/scorecard-action](https://github.com/ossf/scorecard-action) (Apache License 2.0),
with the push branch filled in by the installer.

`.github/workflows/claude.yml` follows the examples in
[anthropics/claude-code-action](https://github.com/anthropics/claude-code-action) (MIT).
