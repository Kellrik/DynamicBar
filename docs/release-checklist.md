# v0.6.0 release checklist

## Manual hardware validation

Use a dedicated macOS test account or a second compatible Mac and sample data.

- Build and install from a clean home. Import the preset in BTT, check plugin discovery and full-width touch handling, quit and reopen BTT, upgrade, roll back and remove the test install.
- Check Dashboard on the desktop, Finder with a focused window and iTerm2 when switching windows and tabs. Test permission-denied states. Check sleep and wake separately from OLED idle dimming.
- Try Spotify with the app installed, absent and denied Automation. Check that playback continues when its panel closes. Verify seek and volume drags, compact System Tools controls, return to the previous workspace and the 10-second timeout. Check that sustained touches defer dismissal.
- Use sample folders, a disposable Git repository and a harmless process. Check confirmation and session changes for Git and process controls, literal insertion of `cd` and History text, job output and cancellation.
- Test real device discovery, baud selection, RX/TX loopback, switching away from the panel, unplugging and reconnecting. Use synthetic serial data.
- Run Neovim in two iTerm2 tabs. Switch both ways, then exit the active editor. Verify editor actions reach only the selected session, a modified buffer is protected, diagnostics jump correctly and the minimap commits a jump after release. Test an editor configuration without optional plugins.
- Use duplicate files to try Finder conversion, extraction, case-only names, rename conflicts, and permission changes. Use disposable resources for system controls, including volume unmount and normal app termination.
- [x] Prepare the [workspace gallery](gallery.md) from nine real captures and review the images for private information. Local paths and editor filenames are obscured in the gallery copies.

## Private repository verification

- [x] Review the local gallery and keep the original captures out of the source snapshot.
- [x] Confirmed `Kellrik/DynamicBar` is private and uses `main` as the default branch.
- [x] Matched the GitHub source tree to the initial commit and checked the rendered README and gallery. Verified that the screenshots, documentation, workflow and issue templates are present.
- [x] Verified the initial commit on `origin/main`. The initial source-check workflow completed successfully. [Initial GitHub Actions run](https://github.com/Kellrik/DynamicBar/actions/runs/46281414355)

## Publication review

- Confirm copyright ownership and the final license text. Fill the placeholders in the MIT proposal if approved, then create the final `LICENSE` and update README.
- Confirm provenance of project source, the BTT preset and banner. The source tree includes no vendored dependency packages or BTT SDK. Package metadata identifies psutil as BSD-3-Clause and pyserial as BSD. If bundling any third-party artifact later, check the distribution terms for that artifact and include applicable notices. [psutil metadata](https://pypi.org/project/psutil/) · [pyserial metadata](https://pypi.org/project/pyserial/)
- Choose a private reporting channel and update `SECURITY.md`. GitHub's native private reporting applies to public repositories and can be enabled when changing visibility. [GitHub private vulnerability reporting](https://docs.github.com/en/code-security/how-tos/report-and-fix-vulnerabilities/configure-vulnerability-reporting/configure-for-a-repository)
- Review exactly what is staged, including commit identity. Run the workflow in the private repository and inspect its results before changing visibility. Review the manual validation results before tagging or publishing.

## Repository metadata

- **Name** · `DynamicBar`
- **Description** · A context-aware Touch Bar workspace for macOS, powered by BetterTouchTool.
- **Topics** · `macos`, `touchbar`, `bettertouchtool`, `swift`, `python`, `lua`, `neovim`, `developer-tools`, `productivity`, `apple-silicon`
- **License proposal** · MIT, pending owner approval

## Owner commands

Run these from the prepared source directory only after approval. Choose an authorized GitHub account or organization. Use your approved Git identity and review the email recorded in the commit.

```sh
git init -b main
git add -- .
git status --short
git diff --cached --check
git diff --cached --stat
git var GIT_AUTHOR_IDENT
git diff --cached
git commit -m "Initial release candidate v0.6.0"

gh auth status
repo='Kellrik/DynamicBar'
gh repo create "$repo" --private --source=. --remote=origin --push \
  --description 'A context-aware Touch Bar workspace for macOS, powered by BetterTouchTool.'
gh repo edit "$repo" \
  --add-topic macos,touchbar,bettertouchtool,swift,python,lua,neovim,developer-tools,productivity,apple-silicon
gh run list --repo "$repo"
```

After license approval, hardware validation, review of the workflow runs and explicit authorization for public release:

```sh
gh repo edit "$repo" --visibility public --accept-visibility-change-consequences
# If GitHub is the chosen confidential reporting channel:
gh api --method PUT "repos/$repo/private-vulnerability-reporting"
# Once the final release commit is present on main, tag that commit:
release_commit='REPLACE_WITH_VERIFIED_COMMIT'
git tag -a v0.6.0 -m 'Dynamic Bar v0.6.0' "$release_commit"
git push origin refs/tags/v0.6.0
gh release create v0.6.0 --repo "$repo" --target main --title v0.6.0 --notes-from-tag --verify-tag
```

Replace `REPLACE_WITH_VERIFIED_COMMIT` with the approved commit ID on GitHub's `main` branch. [GitHub CLI create](https://cli.github.com/manual/gh_repo_create) · [GitHub CLI edit](https://cli.github.com/manual/gh_repo_edit)
