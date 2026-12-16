# Claude rules for this repository

Read `AGENTS.md` first. It is the source of truth; this file repeats the one rule that must
never be missed.

## Git: this fork only (strict)

- Commits, branches and tags go to `origin` (`w159/lmux`) and nowhere else.
- `upstream` (`sooftware/lmux`) is read-only: fetch from it, never push to it.
- No pull request, issue, comment or review on `sooftware/lmux` or on any repository other
  than `w159/lmux`.
- `gh pr create` always carries `--repo w159/lmux`. Without it `gh` targets the parent
  repository of a fork.
- No new remotes and no remote URL changes.
- Push or open a PR only when the user asks, and run `git remote -v` first. If the target is
  not `w159/lmux`, stop and tell the user.
- A request that conflicts with these rules needs a fresh confirmation in that same message.
