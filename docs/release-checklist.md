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

- [x] Approve and add the [MIT License](../LICENSE) for Dynamic Bar’s own code, with copyright held by Katsuhiro.
- [x] Pass the local automated test suite.
- [x] Add required LuaJIT and AppleScript checks and cover Python 3.10 and 3.14 on macOS.
- [x] Review the gallery and available Git history for sensitive data. The gallery copy obscures the Spotify artwork. The original artwork remains in the initial commit, and the existing commits contain author and committer email addresses outside GitHub’s no-reply format. Resolve these findings before opening the repository.
- [ ] Confirm distribution rights for the SVG banner and minimal BTT preset. The banner is self-contained SVG and the preset configures one Dynamic Bar widget. Their authorship and distribution permissions remain unverified.
- [ ] Complete physical Touch Bar validation for v0.6.0.
- [ ] Verify clean installation on a separate macOS setup.
- [ ] Approve public repository visibility.
- [ ] Enable [GitHub Private Vulnerability Reporting](https://docs.github.com/en/code-security/how-tos/report-and-fix-vulnerabilities/configure-vulnerability-reporting/configure-for-a-repository).
- [ ] Publish v0.6.0 using the [draft release notes](release-notes-v0.6.0.md).

## Repository metadata

- **Name** · `DynamicBar`
- **Description** · A context-aware Touch Bar workspace for macOS, powered by BetterTouchTool.
- **Topics** · `macos`, `touchbar`, `bettertouchtool`, `swift`, `python`, `lua`, `neovim`, `developer-tools`, `productivity`, `apple-silicon`
- **License** · MIT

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

After resolving the publication findings, completing hardware validation, verifying the workflow and obtaining explicit authorization for public release:

```sh
gh repo edit "$repo" --visibility public --accept-visibility-change-consequences
# Enable confidential reporting:
gh api --method PUT "repos/$repo/private-vulnerability-reporting"
# Once the final release commit is present on main, tag that commit:
release_commit='REPLACE_WITH_VERIFIED_COMMIT'
git tag -a v0.6.0 -m 'Dynamic Bar v0.6.0' "$release_commit"
git push origin refs/tags/v0.6.0
gh release create v0.6.0 --repo "$repo" --target main --title "v0.6.0 — Initial Public Release" --notes-file docs/release-notes-v0.6.0.md --verify-tag
```

Replace `REPLACE_WITH_VERIFIED_COMMIT` with the approved commit ID on GitHub's `main` branch. [GitHub CLI create](https://cli.github.com/manual/gh_repo_create) · [GitHub CLI edit](https://cli.github.com/manual/gh_repo_edit)
