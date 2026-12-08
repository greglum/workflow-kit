Review this pull request for problems that would block a merge.

Report only:
- bugs and wrong behavior, with a concrete input that triggers them
- security issues (injection, secrets, unsafe permissions)
- data loss or broken contracts (APIs, file formats, CLI flags)
- missing or wrong error handling on a path users will hit

For each finding give the file and line, what goes wrong, and a suggested fix.
Use inline comments for specific lines and one short summary comment.
Follow AGENTS.md or CLAUDE.md in this repository if present.
Skip style nits and praise. If you find nothing that blocks a merge, say so in one line.
