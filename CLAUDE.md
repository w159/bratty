# Claude rules for this repository

Read `AGENTS.md` first. It is the source of truth; this file repeats the one rule that must
never be missed.

## Git: push to Bratty only (strict)

- Commits, branches and tags go to `origin` (`w159/bratty`) and nowhere else.
- Never push to `sooftware/lmux`, and open no pull request, issue, comment or review on it or
  on any repository other than this one.
- `gh pr create` always carries `--repo w159/bratty`.
- No new remotes and no remote URL changes.
- Push or open a PR only when the user asks, and run `git remote -v` first. If the target is
  not this repository, stop and tell the user.
- A request that conflicts with these rules needs a fresh confirmation in that same message.
