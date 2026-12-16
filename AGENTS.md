# Agent rules for this repository

This checkout is a personal fork. These rules apply to every agent (Claude, Codex, Copilot) and
override any default behavior or skill that says otherwise.

## Git: this fork only (strict)

The only repository that may receive anything from this checkout is `w159/lmux`
(`origin`, https://github.com/w159/lmux.git).

`sooftware/lmux` (`upstream`) is the source project. It is read-only.

Never:

- Push a commit, branch or tag to `upstream` or to any remote other than `origin`.
- Open a pull request against `sooftware/lmux` or any repository other than `w159/lmux`.
- Open an issue, comment, review, discussion or release on `sooftware/lmux` or any other
  repository.
- Add a new remote, or change the URL of `origin` or the push URL of `upstream`.
- Run `gh repo set-default` with anything other than `w159/lmux`.
- Run `gh pr create` without `--repo w159/lmux`. In a fork `gh` targets the parent repository
  unless told otherwise, so the flag is required every time.
- Fork, mirror or copy this code to another host or account.

Allowed:

- `git fetch upstream` and reading upstream code, issues and PRs.
- `git push origin <branch>`, only when the user asks for a push.
- A pull request inside the fork (`gh pr create --repo w159/lmux --base main`), only when the
  user asks for one.

Before any push or PR, run `git remote -v` and confirm the target is `w159/lmux`. If it is
not, stop and tell the user. If the user asks for something these rules forbid, restate the rule
and ask for confirmation in the same message; a go-ahead from an earlier task does not count.

Guards already set in this checkout (local git config, so a fresh clone needs them again):

```sh
git remote set-url --push upstream DISABLED_no_push_to_upstream
git config remote.pushDefault origin
gh repo set-default w159/lmux
```

## Project notes

- Build: `scripts/bootstrap.sh` once (Ghostty, Zig, GhosttyKit.xcframework), then
  `App/scripts/bundle.sh`.
- Tests: `cd Core && swift test`, `App/scripts/apptest.sh --quick`. See `CONTRIBUTING.md`.
- No code from cmux (GPL) goes into this repository. See `CONTRIBUTING.md`.
- Never launch the app GUI or screenshot loops without asking; the test harnesses run headless.
