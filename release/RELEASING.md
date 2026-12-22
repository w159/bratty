# Releasing Bratty

Releases are published on `w159/bratty`, and only when the user asks for one.

1. Set the version in `App/scripts/bundle.sh` and `.claude-plugin/plugin.json`, and date the
   section in `docs/CHANGELOG.md`.
2. Build and test: `scripts/test-local.sh`, then `App/scripts/bundle.sh`.
3. Package: `release/package.sh --version X.Y.Z`, with `BRATTY_SIGN_IDENTITY` (a Developer ID
   Application identity) and `BRATTY_NOTARY_PROFILE` (the name of your `notarytool`
   keychain profile).
4. Check: `release/check.sh release/out/bratty-X.Y.Z-arm64.zip`, and the same for the dmg.
5. Attach the zip, the dmg, `bratty-arm64.dmg` and the sha256 file to the GitHub release
   `vX.Y.Z`. `.github/workflows/release.yml` does steps 3 to 5 in CI.

The app's **Check for Updates…** needs the zip and sha256 names above, `Bratty.app` inside the
zip, and the same Team ID as the running copy. An ad-hoc build cannot update itself.
